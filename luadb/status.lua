--[[
记录当前系统运行状态
]] 
local DBG_TAG = "status"

CONSTS = {
    WIFI_DISABLED = 0,
    WIFI_CONNECTED = 1,
    WIFI_CONNECTING = 2,
    WIFI_DISCONNECTED = 3,
    WIFI_CONNECT_FAILED = 4,
    WIFI_CONNECT_TIMEOUT = 5,
    WIFI_CONNECT_RESET = 6,
    WIFI_CONNECT_FAIL_MAX_RETRY = 7,
    WIFI_CONNECT_FAIL_MAX_TIMEOUT = 8,

    BL_OPEN = 1,
    BL_CLOSE = 0,

    AUDIO_IDLE = 0,
    AUDIO_PLAYING = 1,

    SYS_BOOTING = 1,
    SYS_NORMAL = 2,
    SYS_SLEEP = 3
}

SYS_STA = {
    WIFI_STATUS = 0,
    WIFI_RSSI = 0,
    WIFI_SSID = "",
    WIFI_IP = "",
    WIFI_MAC = "",

    LCD_INITTED = false,
    TP_INITTED = false,
    UI_INITTED = false,  -- airui 框架初始化完成
    BOOT_UI = false,     -- 开机界面是否显示中
    BL_BRIGHTNESS = 100,
    BL_STATUS = 0, -- 屏幕背光状态

    AUDIO_INITTED = false, -- 音频驱动是否初始化完成
    AUDIO_STATUS = 0,      -- CONSTS.AUDIO_IDLE / AUDIO_PLAYING
    AUDIO_VOLUME = 70,     -- 当前音量 0~100
    AUDIO_PA = 0,          -- PA 功放电源状态：1=开 0=关（播放期间由 exaudio 托管）

    SYS_STATUS = 1 -- 系统整体状态
}

-- 系统事件定义
EVENTS = ({
    SYSCTLC = 0, -- 系统控制
    POWERON = 1, -- 开机事件
    POWEROFF = 2, -- 关机事件
    WAKEUP = 16, -- 唤醒事件
    SLEEP = 17,

    WLAN_SCAN_DONE = "WLAN_SCAN_DONE",
    WLAN_CONNECTED = "WLAN_CONNECTED",
    WLAN_DISCONNECTED = "WLAN_DISCONNECTED",
    WLAN_CONNECT_FAILED = "WLAN_CONNECT_FAILED",

    LCD_INITED = 100, -- LCD初始化完成
    LVGL_INITED = 101, -- LVGL初始化完成
    LVGL_TOUCH_REG = 102, -- 触摸屏注册完成
    SD_CARD_MNT = 103, -- SD卡挂载完成

    AUDIO_PLAY_START = "AUDIO_PLAY_START", -- 音频开始播放(jobId, type, content)
    AUDIO_PLAY_DONE = "AUDIO_PLAY_DONE",   -- 音频播放结束(jobId, reason, type, content)

    APP_CURRENT_STOP = 200,
    APP_CURRENT_STOP_FORCE = 201,

    DEBUG_TAG_RELEASE = -1,
})

CALLBACK = ({})

function RegCB(event, func, overwrite)
    if CALLBACK[event] and not overwrite then
        return false
    end
    CALLBACK[event] = func
    return true
end

function DeRegCB(event)
    CALLBACK[event] = nil
    return true
end

function resetCB()
    for k, _ in pairs(CALLBACK) do
        CALLBACK[k] = nil
    end
    return true
end

APPREGIST = ({
    ALL = 0,
    MAINSCR = 1,
    SETTINGS = 2,
    WIFISETTINGS = 3,
    WIFISETTING = 3,
    MQTT = 4,
    TIMER = 5,
    WEA = 6,
    OTA = 7,
    mp4 = 8,
    PIC = 9,
    PWD = 10,
    DICT = 11,
    CALEN = 12,
    GRAPH = 13,
    CALC = 14,
    KLG = 15,        -- 知识点手册 (原公式手册, 数据在 SD 卡)
    PERIODIC = 16
})

app_timers = {}

function StopAPP(app)
    sys.publish(EVENTS.APP_CURRENT_STOP, app)
    resetCB()
    if app == APPREGIST.ALL then
        -- 如果停止所有应用，也要停止定时器相关的任务
        if app_timers then
            for _, timer in ipairs(app_timers) do
                if sys.timerIsActive(timer) then
                    sys.timerStop(timer)
                end
            end
        end
    end
end