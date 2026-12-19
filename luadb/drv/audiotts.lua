--[[
音频 / PA 电源 / TTS 驱动库
@module  audiotts
@summary Air1603 音频播放（内置 DAC）、PA 功放电源控制与 TTS 文字转语音，基于 exaudio 封装
@version 1.0
@date    2026.12.19
@board   Air8607A（主控 Air1603），PA 功放使能脚 IO73（高电平使能，见 CONF.audio）

参考官方 demo：air8607/.../demo/audio/Air1601&Air1603（play_tts.lua / play_file.lua），要点：
  - 内置 DAC 输出：exaudio.setup({ model="dac", pa_ctrl=IO, pa_on_level=1, dac_delay=6 })
  - PA 功放电源由 exaudio 通过 pa_ctrl/pa_on_level 在播放时自动开关；初始化前先把 PA 拉低防爆音
  - 播放类型 type：0=播放文件（mp3/amr/wav），1=播放 TTS
  - 播放结束回调 event == exaudio.PLAY_DONE；TTS 播完需 exaudio.play_stop({type=1}) 复位通道
  - 固件需支持 exaudio（官方 demo 要求 >= V1024）

对外接口（全局表 audrv，调用风格与 hw.* / airlinker.* 一致）：
  audrv.init()                 初始化音频（DAC + PA 电源 + 音量），返回 bool，需在 sys.taskInit 协程内调用
  audrv.vol(v)                 设置音量 0~100，返回实际生效值
  audrv.speak(text, opts)      异步排队播放 TTS，返回任务 id（失败返回 nil）
  audrv.playFile(path, opts)   异步排队播放音频文件，返回任务 id（失败返回 nil）
  audrv.speakSync(text, opts)  同步播放 TTS，阻塞到播完/失败/超时，返回 bool, reason
  audrv.playFileSync(path, opts) 同步播放音频文件，返回 bool, reason
  audrv.stop()                 停止当前播放并清空排队队列
  audrv.paOn() / audrv.paOff() 手动开关 PA 电源（仅建议空闲时使用，播放期间由 exaudio 托管）
  audrv.isInited()             音频是否已初始化
  audrv.isPlaying()            是否正在播放或队列中还有待播任务
  audrv.queueSize()            当前排队任务数

opts（可选表）：
  vol     number  本次播放使用的音量（0~100），播完不恢复原音量
  timeout number  本次播放等待结束的超时毫秒，默认 CONF.audio.play_timeout

状态上报：SYS_STA.AUDIO_INITTED / AUDIO_STATUS / AUDIO_VOLUME / AUDIO_PA
事件广播：EVENTS.AUDIO_PLAY_START(jobId, type, content)
          EVENTS.AUDIO_PLAY_DONE(jobId, reason, type, content)
          reason: "done" 播完 / "timeout" 超时 / "stopped" 被停止 / "start_failed" 启动失败 / "not_inited" 未初始化
]]
audrv = {}

require "conf"
require "status"

local TAG = "audrv"
local A = CONF.audio or {}

local okExt, exaudio = pcall(require, "exaudio")
if not okExt then
    exaudio = nil
end

local PA_PIN = A.pa_ctrl or 73                -- Air1603/8607 开发板 PA_EN=IO73（Air1601 V1.1=IO12，V1.2=IO73）
local PA_ON_LEVEL = A.pa_on_level or 1        -- PA 打开电平：1=高电平使能
local PA_OFF_LEVEL = (PA_ON_LEVEL == 1) and 0 or 1
local PLAY_TIMEOUT = A.play_timeout or 60000  -- 单次播放等结束回调超时 ms
local QUEUE_MAX = A.queue_max or 8            -- 排队上限，防止无限堆积
local QUEUE_NEW_EVT = "AUDIO_QUEUE_NEW"
local JOB_DONE_EVT = "AUDIO_JOB_DONE"         -- 内部事件：worker 等待本次播放结束

local inited = false
local workerStarted = false
local playing = false
local currentJob = nil
local queue = {}
local nextJobId = 0
local volume = A.volume or 70

-- ==================== 内部工具 ====================

local function clampVolume(v)
    v = tonumber(v) or volume
    if v < 0 then v = 0 end
    if v > 100 then v = 100 end
    return math.floor(v)
end

-- 播放结束回调（由 exaudio 触发）：只处理当前任务的 PLAY_DONE
local function makeCallback(job)
    return function(event)
        if currentJob ~= job then
            return
        end
        if event == exaudio.PLAY_DONE then
            if job.type == 1 then
                -- 与官方 play_tts.lua 一致：TTS 播完复位播放通道
                pcall(exaudio.play_stop, { type = 1 })
            end
            job.done = true
            job.doneReason = "done"
            sys.publish(JOB_DONE_EVT, job.id, "done", event)
        else
            log.info(TAG, "播放事件", job.id, event)
        end
    end
end

local function finishJob(job, reason)
    if currentJob == job then
        currentJob = nil
    end
    playing = false
    job.finished = true
    job.reason = reason or job.reason
    SYS_STA.AUDIO_STATUS = CONSTS.AUDIO_IDLE
    SYS_STA.AUDIO_PA = 0
    log.info(TAG, "播放结束", job.id, job.reason, job.type, job.content)
    sys.publish(EVENTS.AUDIO_PLAY_DONE, job.id, job.reason, job.type, job.content)
end

-- 串行播放 worker：一次只播一个任务，播完（或超时/被停止）再取下一个
local function audioWorker()
    while true do
        if #queue == 0 then
            sys.waitUntil(QUEUE_NEW_EVT)
        end
        local job = table.remove(queue, 1)
        if job then
            if not inited then
                finishJob(job, "not_inited")
            else
                currentJob = job
                playing = true
                SYS_STA.AUDIO_STATUS = CONSTS.AUDIO_PLAYING
                SYS_STA.AUDIO_PA = 1
                if job.vol then
                    audrv.vol(job.vol)
                end
                sys.publish(EVENTS.AUDIO_PLAY_START, job.id, job.type, job.content)

                local param = {
                    type = job.type,        -- 0=播放文件，1=播放 TTS
                    content = job.content,  -- 文件路径 或 TTS 文本（可带 [m51] 等音色前缀）
                    cbfnc = makeCallback(job)
                }
                local ok, ret = pcall(exaudio.play_start, param)
                if not ok or ret == false then
                    log.error(TAG, "启动播放失败", job.type, job.content, ret)
                    finishJob(job, "start_failed")
                else
                    -- 分段等待结束回调：兼容极短音频先回调、stop() 唤醒以及回调丢失
                    local left = job.timeout or PLAY_TIMEOUT
                    while not job.done and currentJob == job and left > 0 do
                        local step = (left > 500) and 500 or left
                        sys.waitUntil(JOB_DONE_EVT, step)
                        left = left - step
                    end
                    local reason
                    if job.done then
                        reason = job.doneReason or "done"
                    elseif currentJob ~= job then
                        reason = "stopped"
                    else
                        reason = "timeout"
                        log.warn(TAG, "播放超时，强制停止", (job.timeout or PLAY_TIMEOUT) .. "ms", job.type, job.content)
                        pcall(exaudio.play_stop, { type = job.type })
                    end
                    finishJob(job, reason)
                end
            end
        end
    end
end

local function startWorker()
    if workerStarted then
        return
    end
    workerStarted = true
    sys.taskInitEx(audioWorker, "audrv")
end

-- 入队内部实现，返回 job 表（含 id）
local function enqueueJob(job)
    if not inited then
        log.error(TAG, "音频未初始化，请先调用 audrv.init()")
        return nil
    end
    if #queue >= QUEUE_MAX then
        log.warn(TAG, "播放队列已满，丢弃任务", QUEUE_MAX, job.type, job.content)
        return nil
    end
    nextJobId = nextJobId + 1
    job.id = nextJobId
    queue[#queue + 1] = job
    sys.publish(QUEUE_NEW_EVT)
    return job
end

-- ==================== 初始化与 PA 电源 ====================

-- 初始化音频：DAC + PA 电源配置 + 默认音量
-- 必须在 sys.taskInit 协程内调用（exaudio.setup 内含 dac_delay 延时）
-- @return bool 是否成功
function audrv.init()
    if inited then
        return true
    end
    if not exaudio or not exaudio.setup then
        log.error(TAG, "固件缺少 exaudio 库，无法初始化音频")
        return false
    end

    -- 初始化前先把 PA 拉低（关闭），避免上电/初始化爆音
    pcall(gpio.setup, PA_PIN, PA_OFF_LEVEL)
    SYS_STA.AUDIO_PA = 0

    local param = {
        model = A.model or "dac",     -- 内置 DAC 输出（Air1601/1603 无 I2S 录音）
        pa_ctrl = PA_PIN,             -- 放大器电源控制脚
        pa_on_level = PA_ON_LEVEL,    -- PA 打开电平
        dac_delay = A.dac_delay or 6, -- DAC 启动前冗余时间，单位 100ms
    }
    local ok, ret = pcall(exaudio.setup, param)
    if not ok or not ret then
        log.error(TAG, "音频初始化失败", ret)
        return false
    end

    inited = true
    SYS_STA.AUDIO_INITTED = true
    SYS_STA.AUDIO_STATUS = CONSTS.AUDIO_IDLE
    audrv.vol(volume)
    startWorker()
    log.info(TAG, "音频初始化完成", "model=" .. param.model, "PA=IO" .. PA_PIN, "vol=" .. volume)
    return true
end

-- 手动打开 PA 电源（高/低电平由 CONF.audio.pa_on_level 决定）
-- 注意：播放期间 exaudio 会自行管理 PA，无需手动调用
function audrv.paOn()
    local ok = pcall(gpio.setup, PA_PIN, PA_ON_LEVEL)
    if ok then
        SYS_STA.AUDIO_PA = 1
    end
    return ok
end

-- 手动关闭 PA 电源
function audrv.paOff()
    local ok = pcall(gpio.setup, PA_PIN, PA_OFF_LEVEL)
    if ok then
        SYS_STA.AUDIO_PA = 0
    end
    return ok
end

-- ==================== 音量 ====================

-- 设置音量（0~100）
-- @number v 音量，缺省保持当前值
-- @return number 实际生效音量
function audrv.vol(v)
    volume = clampVolume(v)
    SYS_STA.AUDIO_VOLUME = volume
    if inited and exaudio and exaudio.vol then
        pcall(exaudio.vol, volume)
    end
    return volume
end

-- ==================== 播放接口 ====================

-- 异步播放 TTS（入队，不阻塞）
-- @string text TTS 文本，支持音色前缀，如 "[m51][f2]支付宝到账,1千万元"；音色见 exaudio 文档
-- @table  opts 可选：{ vol = 0~100, timeout = ms }
-- @return number|nil 任务 id
function audrv.speak(text, opts)
    text = tostring(text or "")
    if text == "" then
        log.warn(TAG, "speak 文本为空")
        return nil
    end
    opts = opts or {}
    local job = enqueueJob({
        type = 1,
        content = text,
        vol = opts.vol,
        timeout = opts.timeout,
    })
    return job and job.id or nil
end

-- 异步播放音频文件（入队，不阻塞），支持 mp3/amr/wav
-- @string path 文件路径，如 "/luadb/sample.mp3"
-- @table  opts 可选：{ vol = 0~100, timeout = ms }
-- @return number|nil 任务 id
function audrv.playFile(path, opts)
    if type(path) ~= "string" or path == "" then
        log.warn(TAG, "playFile 路径为空")
        return nil
    end
    opts = opts or {}
    local job = enqueueJob({
        type = 0,
        content = path,
        vol = opts.vol,
        timeout = opts.timeout,
    })
    return job and job.id or nil
end

local function waitJob(job, timeout)
    if not job then
        return false, "enqueue_failed"
    end
    local elapsed = 0
    while not job.finished and elapsed < timeout do
        sys.wait(50)
        elapsed = elapsed + 50
    end
    if not job.finished then
        return false, "timeout"
    end
    return job.reason == "done", job.reason
end

-- 同步播放 TTS（阻塞到播完/失败/超时），必须在 sys.taskInit 协程内调用
-- @return bool 是否播放完成, string reason
function audrv.speakSync(text, opts)
    opts = opts or {}
    text = tostring(text or "")
    if text == "" then
        return false, "empty_text"
    end
    local job = enqueueJob({
        type = 1,
        content = text,
        vol = opts.vol,
        timeout = opts.timeout,
    })
    return waitJob(job, opts.wait_timeout or ((opts.timeout or PLAY_TIMEOUT) + 1000))
end

-- 同步播放音频文件（阻塞到播完/失败/超时），必须在 sys.taskInit 协程内调用
-- @return bool 是否播放完成, string reason
function audrv.playFileSync(path, opts)
    if type(path) ~= "string" or path == "" then
        return false, "empty_path"
    end
    opts = opts or {}
    local job = enqueueJob({
        type = 0,
        content = path,
        vol = opts.vol,
        timeout = opts.timeout,
    })
    return waitJob(job, opts.wait_timeout or ((opts.timeout or PLAY_TIMEOUT) + 1000))
end

-- 停止当前播放并清空排队队列
-- @return bool
function audrv.stop()
    queue = {}
    local job = currentJob
    if job then
        currentJob = nil
        playing = false
        job.finished = true
        job.reason = "stopped"
        pcall(exaudio.play_stop, { type = job.type })
        sys.publish(JOB_DONE_EVT, -1, "stopped") -- 唤醒 worker，由 worker 统一 publish AUDIO_PLAY_DONE
        SYS_STA.AUDIO_STATUS = CONSTS.AUDIO_IDLE
        SYS_STA.AUDIO_PA = 0
        log.info(TAG, "播放已停止", job.id, job.type, job.content)
    end
    return true
end

-- ==================== 状态查询 ====================

function audrv.isInited()
    return inited
end

function audrv.isPlaying()
    return playing or currentJob ~= nil or #queue > 0
end

function audrv.queueSize()
    return #queue
end

return audrv
