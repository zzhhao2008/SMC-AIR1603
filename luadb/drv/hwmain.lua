--[[
管理系统硬件初始化操作，并连带加载其它硬件的初始化程序
]] hw = {}

if not CONF then
    require "conf"
end

require "airui_ini"

local exd = require "exd_air8607_rgb"

local S = CONF.screen

local function touch_init()
    local dev = tp.init("gt911", {
        port = S.tp.port,
        pin_rst = S.tp.pin_rst,
        pin_int = S.tp.pin_int,
        int_type = tp.FALLING,
        w = S.w,
        h = S.h
    })
    if dev then
        airui.device_bind_touch(dev)
        log.info("main", "GT911 触摸初始化完成")
        SYS_STA.TP_INITTED = true
        return true
    end
    log.error("main", "触摸初始化失败，按钮将无法点击")
    return false
end

local function lcd_init()
    local ok, info = exd.setup({
        pin_rst = S.pin_rst
    })
    if not ok then
        log.error("main", "显示初始化失败", info)
        return
    end
    log.info("main", "显示初始化完成", info.backend, info.w, info.h)
    if info.backend ~= "display" then
        log.warn("main", "固件缺少 display 核心库（当前走旧 lcd 后端），建议升级 Air1603 V1028")
    end
    SYS_STA.LCD_INITTED = true
end

-- ==================== 上电时序 ====================
hw.power_on = function()
    -- 背光 PWM 先给 0 占空比，UI 就绪后再点亮，避免上电花屏
    log.info("main",
        string.format("call pwm.setup(%d, %d, %d) -- 背光: 通道, 频率Hz, 占空比%%", S.backlight_pwm,
            S.backlight_freq, 0))
    pwm.setup(S.backlight_pwm, S.backlight_freq, 0)
    log.info("main", string.format("call pwm.start(%d) -- 背光通道", S.backlight_pwm))
    pwm.start(S.backlight_pwm)

    gpio.setup(S.pin_pwr, 0) -- LCD 供电使能（低有效）
    gpio.setup(S.pin_rst, 1) -- LCD 复位/显示使能

    pcall(i2c.setup, 1, i2c.FAST) -- GT911 走 I2C1
    sys.wait(100)
    lcd_init()
    sys.wait(100)
    touch_init()
end

hw.blBrightness = function(brightness)
    log.info("main",
        string.format("call pwm.setup(%d, %d, %d) -- 背光: 通道, 频率Hz, 占空比%%", S.backlight_pwm,
            S.backlight_freq, S.backlight_duty))
    if pwm.setup(S.backlight_pwm, S.backlight_freq, S.backlight_duty) then
        log.info("main", string.format("call pwm.start(%d) -- 背光通道", S.backlight_pwm))
        pwm.start(S.backlight_pwm)
        log.info("main", "背光已点亮")
    else
        log.error("main", "背光 PWM 初始化失败，请确认 PWM 通道")
    end
end
