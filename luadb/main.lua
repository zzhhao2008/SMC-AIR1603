PROJECT = "SMC_AIR1603"
VERSION = "0.1.0"

require "conf"
require "status"
require "toollib"
require "kvdb"
require "hwmain"
require "audiotts"

require "ui"

-- ==================== 主流程 ====================
sys.taskInit(function()
    hw.power_on() -- LCD/触摸初始化（内部发布 LCD_INITED / LVGL_TOUCH_REG）
    bootUI_status("硬件初始化完成") -- bootUI_init 前调用会缓存，标签创建后生效

    init_airui() -- 发布 LVGL_INITED
    bootUI_status("UI 框架就绪")

    preConverseFonts()
    bootUI_status("字体加载完成")

    bootUI_init() -- 开机界面：logo + 底部状态标签
    sys.wait(10)
    hw.blOpen()

    bootUI_status("音频初始化...")
    if audrv.init() then
        log.info("main", "音频初始化完成", "PA=IO" .. CONF.audio.pa_ctrl, "vol=" .. SYS_STA.AUDIO_VOLUME)
    else
        log.error("main", "音频初始化失败，继续启动")
    end

    bootUI_status("AirLink 初始化...")
    if airlinker.init() then
        bootUI_status("启动完成")
    else
        bootUI_status("AirLink 初始化失败")
        log.error("main", "AirLink 初始化失败，继续启动")
    end

    sys.wait(300)
    bootUI_destroy()

    -- 启动链路走完, 显示首页 (参考旧工程 ui_m.lua 布局)
    homeUI_show()

    SYS_STA.SYS_STATUS = CONSTS.SYS_NORMAL -- 启动链路走完，系统进入正常运行态
end)

sys.run()
