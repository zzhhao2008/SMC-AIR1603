# 驱动层使用文档（SMC_AIR1603）

本文档说明 `luadb/drv/` 下各驱动库的配置、初始化顺序、对外接口、状态与事件，以及典型调用示例。所有接口均为全局表风格（`hw.*`、`audrv.*`、`airlinker.*`），在 `sys.taskInit` 协程中按启动链路顺序调用。

---

## 1. 驱动层总览

| 驱动文件 | 全局入口 | 职责 | 依赖的核心库 |
| --- | --- | --- | --- |
| `drv/hwmain.lua` | `hw` | 上电时序、显示/触摸初始化编排、背光 PWM 控制 | `exd_air8607_rgb`、`airui_ini`、`airlinker`、`pwm`、`gpio`、`i2c`、`tp` |
| `drv/exd_air8607_rgb.lua` | `exd_air8607_rgb` | 10.1 寸 1024×600 RGB 屏（免初始化序列）显示 IC 初始化，`display` 优先、缺库降级 `lcd` | `display` 或 `lcd` |
| `drv/airui_ini.lua` | 全局函数 `init_airui` / `preConverseFonts` | `airui` 框架初始化、hzfont 字号预转换 | `airui`、`hzfont` |
| `drv/airlinker.lua` | `airlinker` | AirLink(UART) 链路、WiFi 开关/连接/扫描（由 `exnetif` 统一拉起链路） | `exnetif`、`airlink`、`wlan` |
| `drv/audiotts.lua` | `audrv` | 内置 DAC 音频播放、PA 功放电源控制、TTS 文字转语音（串行播放队列） | `exaudio`、`gpio` |

全局配置与状态集中在：

- `luadb/conf.lua`：`CONF.screen`、`CONF.airlink`、`CONF.audio`
- `luadb/status.lua`：`CONSTS`（状态常量）、`SYS_STA`（运行状态表）、`EVENTS`（事件名）

### 启动链路中的驱动调用顺序（`luadb/main.lua`）

```
hw.power_on()          -- 背光 0 占空比 → LCD 供电/复位 → I2C1 → lcd_init → touch_init
init_airui()           -- airui.init + set_rotation
preConverseFonts()     -- 按 CONF.screen.font_sizes 预转换 hzfont
bootUI_init()          -- 开机界面（UI 层，非驱动）
hw.blOpen()            -- 按 SYS_STA.BL_BRIGHTNESS 点亮背光
audrv.init()           -- 音频：DAC + PA + 默认音量（本文重点）
airlinker.init()       -- AirLink 链路就绪
```

> 驱动层不直接调用 `sys.run()`；主流程全部运行在 `main.lua` 的 `sys.taskInit` 协程中。

---

## 2. 音频 / PA / TTS 驱动（`audiotts.lua`）

参考官方 demo：`air8607/Air1601_Air1602_Air1603_Air1604_Air1605/demo/audio/Air1601&Air1603`（`play_tts.lua`、`play_file.lua`），将 `exaudio` 封装为带**串行播放队列**的驱动库，全局入口为 **`audrv`**。

### 2.1 硬件与固件前提

- 主控 Air1603（Air8607A），使用**内置 DAC** 输出音频，无需外部编解码芯片；无 I2S，**不支持录音**。
- 固件需内置 `exaudio` 扩展库（官方 demo 要求固件 >= V1024）；缺失时 `audrv.init()` 返回 `false` 并打印错误日志，不阻塞开机。
- PA 功放使能脚：Air1603 / 8607 开发板为 **IO73**、高电平使能（`pa_on_level = 1`）。
  - 兼容其他板型时只需改 `CONF.audio.pa_ctrl`：Air1601 V1.1 = IO12，Air1601 V1.2 = IO73。

### 2.2 配置项（`CONF.audio`，`luadb/conf.lua`）

| 字段 | 类型 | 默认值 | 说明 |
| --- | --- | --- | --- |
| `model` | string | `"dac"` | 音频编解码类型，`"dac"` 表示内置 DAC |
| `pa_ctrl` | number | `73` | PA 功放电源控制脚（GPIO 编号） |
| `pa_on_level` | number | `1` | PA 打开电平：`1` 高电平使能，`0` 低电平使能 |
| `dac_delay` | number | `6` | DAC 启动前冗余时间，单位 100ms（6 = 600ms） |
| `volume` | number | `70` | 默认音量 0~100 |
| `play_timeout` | number | `60000` | 单次播放等待结束回调超时（ms） |
| `queue_max` | number | `8` | 等待队列上限，超出后新任务被丢弃 |

状态与事件（`luadb/status.lua`）：

| 名称 | 值 | 说明 |
| --- | --- | --- |
| `CONSTS.AUDIO_IDLE` | `0` | 空闲 |
| `CONSTS.AUDIO_PLAYING` | `1` | 播放中 |
| `SYS_STA.AUDIO_INITTED` | bool | 音频驱动是否初始化成功 |
| `SYS_STA.AUDIO_STATUS` | number | `CONSTS.AUDIO_IDLE` / `CONSTS.AUDIO_PLAYING` |
| `SYS_STA.AUDIO_VOLUME` | number | 当前音量 0~100 |
| `SYS_STA.AUDIO_PA` | number | PA 电源状态：`1` 开、`0` 关 |
| `EVENTS.AUDIO_PLAY_START` | `"AUDIO_PLAY_START"` | 开始播放：`(jobId, type, content)` |
| `EVENTS.AUDIO_PLAY_DONE` | `"AUDIO_PLAY_DONE"` | 播放结束：`(jobId, reason, type, content)` |

### 2.3 内部行为说明

- **初始化**：`audrv.init()` 先把 PA 脚拉低（关闭，防上电爆音），再调用
  `exaudio.setup({ model="dac", pa_ctrl=73, pa_on_level=1, dac_delay=6 })`，写状态并应用默认音量，最后启动名为 `"audrv"` 的 worker 协程。重复调用直接返回 `true`。
- **串行播放**：所有 `speak` / `playFile` 任务进入 FIFO 队列，worker 一次只播一个；播完、失败、超时或被 `stop()` 后才播下一个。`type` 取值：`0` = 播放文件（mp3/amr/wav），`1` = 播放 TTS。
- **PA 托管**：播放期间由 `exaudio` 通过 `pa_ctrl`/`pa_on_level` 自动开关 PA；驱动在开始任务时置 `SYS_STA.AUDIO_PA = 1`，结束/停止后置 `0`。`paOn()` / `paOff()` 仅供空闲时手动控制。
- **TTS 收尾**：收到 `exaudio.PLAY_DONE` 回调后，TTS 任务按官方 demo 调用 `exaudio.play_stop({ type = 1 })` 复位播放通道，再标记任务完成。
- **超时保护**：worker 分段等待结束回调（默认 `play_timeout` = 60s），超时自动 `exaudio.play_stop({ type = job.type })` 并以 `reason="timeout"` 结束，避免死等卡住队列。

### 2.4 接口列表

#### `audrv.init()` → `bool`

初始化音频（DAC + PA 电源 + 默认音量 + 启动播放 worker）。**必须在 `sys.taskInit` 协程内调用**（`exaudio.setup` 内含 `dac_delay` 延时，默认约 600ms 阻塞）。

- 返回 `true`：初始化成功或此前已初始化。
- 返回 `false`：固件缺少 `exaudio` 或 `exaudio.setup` 失败，已输出错误日志。

#### `audrv.vol(v)` → `number`

设置音量并写入 `SYS_STA.AUDIO_VOLUME`。`v` 为 `nil` 时保持当前值；自动夹取到 `0~100` 并向下取整。仅在已初始化时调用 `exaudio.vol`。返回实际生效音量。

#### `audrv.speak(text, opts)` → `number|nil`

异步播放 TTS（入队立即返回，不阻塞）。`text` 为空、未初始化或队列已满时返回 `nil`，否则返回任务 id。

- `text`：TTS 文本，可带音色前缀，如 `"[m51][f2]支付宝到账,1千万元"`。
- `opts`（可选表）：

| 字段 | 类型 | 说明 |
| --- | --- | --- |
| `vol` | number | 本次播放使用的音量 0~100（调用 `vol()` 生效，播完**不**自动恢复原音量） |
| `timeout` | number | 本次等待结束回调的超时毫秒，默认 `CONF.audio.play_timeout` |

#### `audrv.playFile(path, opts)` → `number|nil`

异步播放音频文件（入队立即返回），支持 `mp3` / `amr` / `wav`。`path` 为空、未初始化或队列已满时返回 `nil`。`opts` 同 `speak`。

#### `audrv.speakSync(text, opts)` → `bool, string`

同步播放 TTS，阻塞到播完/失败/超时。**必须在 `sys.taskInit` 协程内调用**（内部 `sys.wait` 轮询 50ms）。

- 返回 `true, "done"` 表示播放完成；否则 `false, reason`。
- `opts` 在 `vol`、`timeout` 基础上增加 `wait_timeout`：调用方等待上限，默认 `(timeout or play_timeout) + 1000`。
- 额外可能返回的 `reason`：`empty_text`、`enqueue_failed`、`not_inited`、`start_failed`、`timeout`、`stopped`。

#### `audrv.playFileSync(path, opts)` → `bool, string`

同步播放音频文件，参数与返回值同 `speakSync`；空路径返回 `false, "empty_path"`。

#### `audrv.stop()` → `bool`

停止当前播放并**清空所有排队任务**。当前有任务时：调用 `exaudio.play_stop({ type = job.type })`、清空队列、立即将任务标记为 `stopped` 并唤醒 worker（最终由 worker 广播一次 `EVENTS.AUDIO_PLAY_DONE`）；空闲时调用无副作用。始终返回 `true`。

#### `audrv.paOn()` / `audrv.paOff()` → `bool`

手动将 PA 控制脚置为 `pa_on_level` / 反电平，并更新 `SYS_STA.AUDIO_PA`。仅建议在**没有播放任务**时用于省电/调试；播放期间由 `exaudio` 自动托管，手动操作会打断正常功放时序。

#### 查询接口

| 接口 | 返回 | 说明 |
| --- | --- | --- |
| `audrv.isInited()` | `bool` | 音频是否初始化成功 |
| `audrv.isPlaying()` | `bool` | 是否正在播放，或队列中还有待播任务 |
| `audrv.queueSize()` | `number` | **等待队列**中的任务数（不含正在播放的任务） |

### 2.5 事件与 reason 取值

```lua
sys.subscribe(EVENTS.AUDIO_PLAY_START, function(jobId, jtype, content)
    -- jtype: 0=文件, 1=TTS
end)

sys.subscribe(EVENTS.AUDIO_PLAY_DONE, function(jobId, reason, jtype, content)
    -- reason: "done" / "timeout" / "stopped" / "start_failed" / "not_inited"
end)
```

| `reason` | 出现位置 | 含义 |
| --- | --- | --- |
| `done` | 事件 / 同步返回 | 收到 `PLAY_DONE` 回调，正常播完 |
| `timeout` | 事件 / 同步返回 | 超过 `timeout` 未收到结束回调，已强制停止 |
| `stopped` | 事件 / 同步返回 | 被 `audrv.stop()` 停止 |
| `start_failed` | 事件 / 同步返回 | `exaudio.play_start` 调用失败或返回 false（仍会先广播 `AUDIO_PLAY_START`） |
| `not_inited` | 事件 / 同步返回 | 任务执行时驱动未初始化 |
| `enqueue_failed` | 同步返回 | 入队失败（为空、未初始化或队列已满） |
| `empty_text` / `empty_path` | 同步返回 | 同步接口入参为空 |
| `timeout`（同步） | 同步返回 | `wait_timeout` 内任务未结束（不等同于播放超时） |

### 2.6 使用示例

**示例 1：开机初始化（已接入 `main.lua`）**

```lua
require "hwmain"
require "audiotts"

if audrv.init() then
    log.info("main", "音频初始化完成", "PA=IO" .. CONF.audio.pa_ctrl, "vol=" .. SYS_STA.AUDIO_VOLUME)
else
    log.error("main", "音频初始化失败，继续启动")
end
```

**示例 2：异步播放 TTS / 连续播报（自动排队）**

```lua
audrv.vol(70)
audrv.speak("系统启动完成")
audrv.speak("[m51][f2]支付宝到账,1千万元", { vol = 80 })
audrv.speak("[m52]当前温度二十六度", { timeout = 30000 })
-- 三条依次串行播放；某条播完/失败后自动播下一条
```

**示例 3：同步播放（在协程任务内）**

```lua
sys.taskInit(function()
    local ok, reason = audrv.speakSync("[m53]门锁已打开", { timeout = 20000 })
    if not ok then
        log.warn("app", "TTS 播放失败", reason)
    end
end)
```

**示例 4：播放本地音频文件**

```lua
-- 异步：入队即返回
local id = audrv.playFile("/luadb/10.amr", { vol = 75, timeout = 15000 })
if not id then
    log.warn("app", "音频入队失败（未初始化或队列已满）")
end

-- 同步：等待播完
sys.taskInit(function()
    local ok, reason = audrv.playFileSync("/luadb/sample-6s.mp3", { timeout = 15000 })
    log.info("app", "文件播放结果", ok, reason)
end)
```

**示例 5：播报前打断旧任务 + UI 状态联动**

```lua
audrv.stop()                 -- 打断当前播报并清空旧队列
audrv.speak("[m51][f1]报警，请注意")

sys.subscribe(EVENTS.AUDIO_PLAY_DONE, function(jobId, reason, jtype, content)
    if reason == "done" then
        -- 可在此刷新界面播报状态；不要在回调里做阻塞等待
        log.info("app", "播报结束", jobId, jtype, content)
    end
end)
```

**示例 6：PA 手动省电（空闲时）**

```lua
audrv.paOff()  -- 空闲关闭功放电源
audrv.paOn()   -- 再次使用前手动打开；正常播放时无需调用
```

### 2.7 注意事项

1. `audrv.init()`、`speakSync()`、`playFileSync()` 依赖协程调度，必须在 `sys.taskInit` / `sys.taskInitEx` 创建的任务内调用；异步 `speak` / `playFile` 可在任意位置调用。
2. `stop()` 会清空排队队列，不只是停止当前一条；若只想打断当前而保留后续任务，需业务层自行重新入队。
3. 队列容量默认 8（`CONF.audio.queue_max`），满载时新任务被丢弃并返回 `nil`。
4. `opts.vol` 会直接修改全局音量（`SYS_STA.AUDIO_VOLUME`），不会在播放结束后恢复；需要恢复时在 `AUDIO_PLAY_DONE` 或同步返回后重新 `audrv.vol()`。
5. TTS 文本支持 `[m51][f2]` 等音色前缀（demo 示例音色：`[m51][f2]`、`[m51][f1]`、`[m51][f0]`、`[m52]`、`[m53]`、`[m54]`、`[m55]`），完整音色列表见 <https://docs.openluat.com/osapi/ext/exaudio/#tts_2>。
6. 长文本 TTS 若超过默认 60s 会被当作超时强停，请通过 `opts.timeout` 放宽。
7. 驱动不负责录音；Air1603 仅有内置 DAC，无 I2S 录音能力。
8. 日志 tag 为 `audrv`，排障时关注 `音频初始化完成`、`播放开始/结束`、`播放超时，强制停止` 等日志。

---

## 3. 显示与背光驱动（`hwmain.lua` + `exd_air8607_rgb.lua` + `airui_ini.lua`）

### 3.1 `hw.*`（`luadb/drv/hwmain.lua`）

| 接口 | 参数 | 返回 | 说明 |
| --- | --- | --- | --- |
| `hw.power_on()` | 无 | 无 | 上电时序：背光 PWM 先以 0 占空比启动 → LCD 供电脚 `pin_pwr=17` 拉低有效 → 复位脚 `pin_rst=15` 置高 → `i2c.setup(1, FAST)` → `exd.setup` 显示初始化（发布 `EVENTS.LCD_INITED`，参数为渲染后端名）→ `tp.init("gt911")` 触摸初始化（发布 `EVENTS.LVGL_TOUCH_REG`） |
| `hw.blBrightness(brightness)` | `0~100` | 无 | 夹取并写入 `SYS_STA.BL_BRIGHTNESS`，按 `backlight_duty_min=30 ~ backlight_duty_max=100` 映射为 PWM 占空比后输出 |
| `hw.blOpen()` | 无 | 无 | 置 `SYS_STA.BL_STATUS = CONSTS.BL_OPEN`，按 `SYS_STA.BL_BRIGHTNESS` 点亮背光 |
| `hw.blClose()` | 无 | 无 | 置 `CONSTS.BL_CLOSE`，PWM 占空比置 0 |
| `hw.setRawBL(duty)` | 占空比整数 | 无 | 直接 `pwm.setDuty(PWM3, duty)`；不做夹取，一般用 `blBrightness` |

要点：

- 屏幕/触摸初始化结果写入 `SYS_STA.LCD_INITTED`、`SYS_STA.TP_INITTED`。
- 背光 PWM 通道 `3`、频率 `3000Hz`（`CONF.screen.backlight_*`）。
- `pwm.on` 全局只注册一次，用于 `EV_STEP_DONE` 后恢复 `lastDuty` 输出；不要在其他模块重复注册 `pwm.on`。
- 触摸初始化失败只记录错误日志，不中断启动。

### 3.2 `exd_air8607_rgb.*`（`luadb/drv/exd_air8607_rgb.lua`）

```lua
local exd = require "exd_air8607_rgb"
local ok, info = exd.setup({ pin_rst = 15 })  -- 也可传 rotation / screen_size 等覆盖默认值
```

| 接口 | 返回 | 说明 |
| --- | --- | --- |
| `exd_air8607_rgb.setup(params)` | `bool, table|string` | 合并默认参数（1024×600，hbp=140/hspw=20/hfp=160/vbp=20/vspw=3/vfp=12，PCLK=50MHz）与入参后初始化。优先 `display`，缺库降级 `lcd`；PC 模拟器跳过硬件。成功返回 `true, { backend, w, h, screen_size, ic }`；重复调用告警并返回缓存；失败返回 `false, 错误描述` |
| `exd_air8607_rgb.info()` | `table|nil` | 返回已初始化的屏幕信息表，未初始化返回 `nil` |
| `exd_air8607_rgb.version()` | `string` | 扩展库版本号（`yyyyMMddHHmm`） |

要点：只负责显示 IC 初始化，**不操作供电/背光/触摸**；`hw.power_on()` 已封装调用。固件无 `display` 时降级 `lcd`，建议使用 Air1603 V1028 及以上固件。

### 3.3 `init_airui()` / `preConverseFonts()`（`luadb/drv/airui_ini.lua`）

| 接口 | 返回 | 说明 |
| --- | --- | --- |
| `init_airui()` | `bool` | 调用 `airui.init(CONF.screen.w, CONF.screen.h)` 并设置旋转；成功置 `SYS_STA.LCD_INITTED=true`、`SYS_STA.UI_INITTED=true`，发布 `EVENTS.LVGL_INITED`；`airui.init` 失败仅记错误日志并返回 `false` |
| `preConverseFonts()` | 无 | 遍历 `CONF.screen.font_sizes`，逐个 `airui.font_load({ type="hzfont", size=sz, cache_size=1024, antialias=1 })` |

要点：hzfont 最小字号 16；界面用到的字号必须全部列入 `font_sizes`，漏配不报错但会渲染为方框。

---

## 4. AirLink / WiFi 驱动（`airlinker.lua`）

链路不由驱动直接调用 `airlink.setup`，而是通过 `exnetif.set_priority_order` 注册占位 WiFi 条目，由 `exnetif` 统一完成 `airlink.init/start` 与 6205 从机 WLAN 硬件初始化；`set_priority_order` 每次开机只能调用一次。

### 4.1 配置（`CONF.airlink`）

| 字段 | 默认值 | 说明 |
| --- | --- | --- |
| `uart` | `1` | AirLink 使用的 UART 编号 |
| `baud` | `2000000` | AirLink 波特率 |
| `ready_timeout` | `10000` | `init()` 等待链路就绪超时（ms） |
| `connect_timeout` | `30000` | `connect()` 等待关联并获取 IP 超时（ms） |
| `placeholder_ssid` | `"luatos"` | 可选，占位 SSID，仅用于触发 6205 WLAN 硬件初始化 |

### 4.2 接口

| 接口 | 参数 | 返回 | 说明 |
| --- | --- | --- | --- |
| `airlinker.init(timeout)` | 可选超时 ms | `bool` | 通过 `exnetif.set_priority_order` 拉起链路并轮询 `airlink.ready()`；**需在协程内调用**。已初始化直接返回 `true`；缺 `airlink` 库、优先级已被占用或超时返回 `false` |
| `airlinker.wlanOpen()` | 无 | `bool` | 开启 WiFi（恢复可连接状态），状态置 `CONSTS.WIFI_DISCONNECTED`；未初始化返回 `false` |
| `airlinker.wlanClose()` | 无 | `bool` | 断开 STA 并置 `CONSTS.WIFI_DISABLED`，清空 `WIFI_SSID/WIFI_IP`；airlink 无独立 stop 接口，重新开启需重启设备重建链路 |
| `airlinker.connect(ssid, password, timeout)` | `ssid` 必填、`password` 可空 | `bool` | 阻塞连接：未初始化会先尝试 `init()`；流程为 `wlan.disconnect()` → 等 500ms → `wlan.connect(ssid, password, 1)` → 轮询 `wlan.ready()` 获取 IP。需在协程内调用 |
| `airlinker.disconnect()` | 无 | `bool` | 断开当前 AP，清空 IP，发布 `EVENTS.WLAN_DISCONNECTED` |
| `airlinker.isReady()` | 无 | `bool` | 驱动已初始化且 `airlink.ready()` 为真 |
| `airlinker.isConnected()` | 无 | `bool` | WiFi 已开启且 `wlan.ready()`（已关联并获取 IP） |
| `airlinker.scan()` | 无 | `bool` | 异步发起扫描并立即返回；内部任务在就绪后先等 2s 稳定期再 `wlan.scan()`，完成后缓存结果 |
| `airlinker.getScanResult()` | 无 | `table` | 最近一次扫描结果数组（元素含 `ssid/rssi/bssid` 等） |

### 4.3 状态与事件

- 状态：`SYS_STA.WIFI_STATUS`（`CONSTS.WIFI_DISABLED/CONNECTED/CONNECTING/DISCONNECTED/CONNECT_FAILED/CONNECT_TIMEOUT` 等）、`WIFI_SSID`、`WIFI_IP`、`WIFI_RSSI`、`WIFI_MAC`
- 事件：`EVENTS.WLAN_CONNECTED(ssid, ip)`、`EVENTS.WLAN_DISCONNECTED`、`EVENTS.WLAN_CONNECT_FAILED(ssid)`、`EVENTS.WLAN_SCAN_DONE`（底层广播该事件时驱动订阅并缓存 `wlan.scanResult()`；订阅者收到事件后用 `getScanResult()` 取数据，同事件多订阅者回调顺序不保证，若暂时取空可稍后再取）

### 4.4 示例

```lua
sys.taskInit(function()
    if not airlinker.init() then
        log.error("app", "AirLink 初始化失败")
        return
    end
    if airlinker.connect("your_ssid", "your_password") then
        log.info("app", "WiFi 已连接", SYS_STA.WIFI_IP)
        airlinker.scan()
        sys.waitUntil(EVENTS.WLAN_SCAN_DONE, 10000)
        local list = airlinker.getScanResult()
    end
end)
```

---

## 5. 公共约定与排障

1. **协程约束**：凡内部使用 `sys.wait` / `sys.waitUntil` 的接口（`audrv.init`、`audrv.speakSync`、`audrv.playFileSync`、`airlinker.init`、`airlinker.connect`、`hw.power_on` 等）都必须在 `sys.taskInit` 任务内调用。
2. **配置驱动**：引脚、亮度范围、PA 脚、超时等均放在 `conf.lua`，驱动层只读 `CONF.*`，不要在业务代码硬编码引脚。
3. **状态/事件集中**：状态写入 `SYS_STA`（字段初值在 `status.lua`），事件名统一定义在 `EVENTS`。开机早期发布的事件（`LCD_INITED`、`LVGL_INITED`）早于业务订阅时可能错过，业务侧可直接读 `SYS_STA` 判断。
4. **错误处理**：驱动接口失败通常返回 `false`（或 `nil`）并打印对应 tag 的错误日志，不主动抛错终止启动；业务侧需判断返回值并按需降级。
5. **音频无声音排查顺序**：确认固件含 `exaudio`（日志有无 `固件缺少 exaudio 库`）→ 确认 `SYS_STA.AUDIO_INITTED == true` → 检查 `CONF.audio.pa_ctrl` 是否与板型一致（Air1603/8607=73）→ 确认 `volume` 非 0 → 确认音频文件路径以 `/luadb/` 开头且文件存在。
6. **显示异常排查顺序**：确认 `exd.setup` 返回的 `backend`（`display` 为佳）→ 检查 `CONF.screen.font_sizes` 是否覆盖所有界面字号 → 背光未亮检查 `hw.blBrightness` 取值是否在 0~100 及 PWM 通道是否被其他模块占用。
