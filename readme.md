# SMC_AIR1603

基于 LuatOS（Air1603）的 1024×600 大屏触摸 UI 固件，是 [SMC_T]（ESP32-S3 触摸屏项目）的下一代平台。使用官方 `airui` UI 框架，当前处于执行框架搭建阶段，已完成显示/触摸/背光初始化链路与字体预加载，业务界面尚未开始开发。

当前版本：`0.1.0`（定义在 `luadb/main.lua` 的 `VERSION`）。

## 与上一代平台（SMC_T）的对比

| 维度 | SMC_T（上一代） | SMC_AIR1603（本项目） |
| --- | --- | --- |
| SoC | ESP32-S3，LuatOS-SoC V1008 | Air8607A（主控 Air1603），LuatOS-SoC V1032 |
| 屏幕 | 320×240 SPI LCD，40MHz | 10.1 寸 RGB 1024×600（50MHz PCLK，免序列 IC） |
| 触摸 | FT6336U | GT911（I2C1，中断下降沿） |
| UI 框架 | 自研 LVGL 7 封装（`lib/glib` + `ui/ui_com` 公共库） | 官方 `airui`（挂 `display`/`lcd` 核心库） |
| 字体 | 预转换 `.bin` 字体文件放 `/luadb/` 根目录，开机逐个加载 | `hzfont` 运行时加载，字号在 `conf.lua` 的 `font_sizes` 中声明后统一预转换 |
| 背光 | 固定亮度 | PWM 调光，`blOpen/blClose/blBrightness` 三级接口，带占空比上下限映射 |
| 通讯/业务 | WiFi、OTA、MQTT/WS、十余个应用页面 | 暂无（状态常量已预留 WiFi 相关定义） |
| 成熟度 | 量产版 1.5.4 | 框架骨架 0.1.0（主流程仍为键盘演示 `kb_test`） |

从 SMC_T 迁移/沿用的内容：

- `luadb/tools/toollib.lua`：`padString`、`colorText`、`mapNumber`、`limitNumber` 等通用工具函数，直接沿自老工程；
- `status.lua` 的全局常量 + 运行状态表模式（对应老工程的 `consts.lua`）；
- 显示扩展库 `drv/exd_air8607_rgb.lua` 参考官方 `exd_hx8282_rgb.lua` 裁剪适配。

## 硬件平台

| 部件 | 说明 |
| --- | --- |
| SoC | Air8607A（主控 Air1603），固件 `LuatOS-SoC_V1032_Air1603_102.soc` |
| 屏幕 | 10.1 寸 RGB 接口 1024×600，免初始化 IC（无寄存器序列），时序参数内置 |
| 触摸 | GT911，I2C1（FAST），`pin_rst=14`、`pin_int=51` |
| 背光 | PWM3（GPIO13），3kHz，占空比范围 30~100（对应亮度 0~100） |
| 引脚 | LCD 复位/显示使能 GPIO15，供电使能 GPIO17（低有效）；PA 功放使能 GPIO73（高电平使能） |

## 目录说明

| 路径 | 用途 |
| --- | --- |
| `luadb/` | 设备端 Lua 源码，运行时挂载为 `/luadb/` |
| `luadb/main.lua` | 入口：加载模块、`sys.taskInit` 启动主流程、`sys.run()` |
| `luadb/conf.lua` | 板级配置集中地：屏幕尺寸/引脚/背光/触摸/字号 |
| `luadb/status.lua` | 全局常量（`CONSTS`）与运行状态表（`SYS_STA`） |
| `luadb/drv/hwmain.lua` | 硬件编排：上电时序、显示/触摸初始化、背光控制（`hw.*`） |
| `luadb/drv/exd_air8607_rgb.lua` | 显示 IC 初始化扩展库，双后端自适应（`display` 优先，缺库降级 `lcd`） |
| `luadb/drv/airui_ini.lua` | `airui` 初始化与 hzfont 字号预转换 |
| `luadb/drv/audiotts.lua` | 音频 / PA 电源 / TTS 驱动库（`audrv.*`，封装 `exaudio`：DAC 播放、PA 开关、TTS 排队播放） |
| `luadb/ui/ui_home.lua` | 首页（安卓 14 风格深色主题：壁纸/渐变背景 + 时钟问候/状态胶囊 + 4 列毛玻璃卡片，圆形彩色应用图标） |
| `luadb/ui/ui_boot.lua` | 开机画面（安卓 14 风格：黑底 + 居中 logo + 四颗渐次点亮圆点加载器 + 底部灰色状态小字） |
| `luadb/ui/ui_appmgr.lua` | 应用生命周期管理（open/back 单画布页面切换、安卓 14 风格启动/返回过渡动画、应用注册表、共享 toast） |
| `luadb/ui/ui_settings.lua` | 系统设置（安卓 14 双栏：左分类菜单 + 右详情面板，亮度实际调节 PWM 背光） |
| `luadb/icons/` | 首页应用图标（56×56 PNG，圆形彩色底 + 白色 Material 风格图形） |
| `luadb/tools/toollib.lua` | 通用工具函数（数值界定/映射、补零、颜色标签、列表合并、md5 等） |
| `docs/drivers.md` | 驱动层使用文档（hw/显示/airui/airlinker/audiotts 的配置、接口、状态、事件与示例） |
| `soc/` | 底层固件 `.soc` |

## 执行框架

启动链路（全部在 `sys.taskInit` 协程内顺序执行）：

```
main.lua
  └─ hw.power_on()        背光 PWM 占空 0 启动 → LCD 供电/复位 → I2C1 → lcd_init → touch_init
  └─ init_airui()         airui.init + 旋转设置
  └─ preConverseFonts()   按 conf.font_sizes 预转换 hzfont（漏配字号渲染为方框，不报错）
  └─ bootUI_init()        开机界面：logo + 底部状态标签
  └─ hw.blOpen()          点亮背光
  └─ audrv.init()         音频初始化：DAC + PA(IO73) + 默认音量
  └─ airlinker.init()     AirLink 链路初始化
  └─ bootUI_destroy()     拆除开机界面
  └─ homeUI_show()        显示首页（ui/ui_home.lua）
  └─ SYS_STATUS = NORMAL  系统进入正常运行态
  └─ sys.run()            进入 LuatOS 主循环
```

关键设计：

- **上电防花屏**：背光先以 0 占空比启动，UI 就绪后由 `hw.blOpen()` 按 `SYS_STA.BL_BRIGHTNESS`（默认 100）点亮；
- **显示双后端**：固件有 `display` 核心库走 `display`，否则降级旧 `lcd` 后端并告警建议升级 V1028；PC 模拟器（`rtos.bsp() == "PC"`）跳过硬件初始化；
- **配置驱动**：屏幕、触摸、背光、字号参数全部集中在 `conf.lua`，驱动层只读 `CONF.screen`；
- **状态集中**：`SYS_STA` 记录 LCD/触摸初始化结果、背光亮度与开关、音频初始化/播放/音量/PA 状态、系统级状态；
- **音频驱动**：`drv/audiotts.lua`（`audrv`）参考官方音频 demo 封装 `exaudio`，参数集中 `CONF.audio`：
  - `audrv.init()` 初始化内置 DAC（`model="dac"`），PA 使能脚 `pa_ctrl=73`、高电平使能，初始化前先拉低 PA 防爆音；
  - `audrv.speak("文本")` / `audrv.playFile("/luadb/xx.mp3")` 异步入队串行播放，`speakSync/playFileSync` 同步阻塞版，`audrv.stop()` 停止并清队列，`audrv.vol(0~100)` 调音量；
  - `audrv.paOn()/paOff()` 手动开关 PA 电源（播放期间由 `exaudio` 通过 `pa_ctrl` 自动托管）；
  - 播放结束广播 `EVENTS.AUDIO_PLAY_DONE(jobId, reason, type, content)`，`reason` 为 `done/timeout/stopped/start_failed/not_inited`。

## 烧录

1. 底层固件取 `soc/LuatOS-SoC_V1032_Air1603_102.soc`；
2. `luadb/` 目录整体作为脚本区烧录（建议勾选下载 `.lua` 源码而非脚本打包，便于调试）；
3. 上电后观察日志确认：显示初始化完成（backend 为 `display` 为佳）、GT911 触摸初始化完成、背光点亮。

## 开发状态与下一步

已完成：上电时序、显示/触摸初始化、背光亮度控制、字号预转换、工具库迁移。

待办（承接 SMC_T 的经验）：

- 业务页面框架（APP 注册与生命周期模板，可参考老工程 `docs/architecture.md`、`docs/events.md` 的设计）；
- WiFi/通讯模块（`CONSTS` 中 WiFi 状态常量已预留）；
- `status.lua` 的 `SYS.TAGSTA` 语义修正（当前会整表替换，应改为字段更新）；
- 主流程中 `kb_test` 替换为真实的页面入口；
- 显示/触摸初始化失败时的降级与停机策略。

## 已知注意事项

- `hzfont` 最小字号 16，`conf.lua` 的 `font_sizes` 必须覆盖界面用到的所有字号，漏配不报错、只渲染方框；
- 首页壁纸取 `/luadb/bg_home.jpg`（1024×600，与屏幕同比例），文件缺失时自动降级为代码绘制的深蓝渐变背景；
- airui.button 有默认内边距，子控件坐标相对内容区：卡片内元素定位必须 `style.pad = 0`，否则整体右移约 20px（模拟器实测踩坑）；
- hzfont 实际行高大于字号，label 高度按 1.6 倍字号设置，过小 CJK 字形下半被裁；LVGL msgbox 无法控制字号，页面提示用自制 toast 替代；
- 固件缺少 `display` 核心库时会走旧 `lcd` 后端，部分 airui 特性可能不可用，建议使用 V1028 及以上固件；
- `hw.blBrightness` 映射的占空比下限为 30（`backlight_duty_min`），避免低亮度频闪/熄灭。
