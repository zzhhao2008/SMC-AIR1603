--[[
管理系统硬件初始化操作，并连带加载其它硬件的初始化程序
]] hw = {}

if not CONF then
    require "conf"
end

require "airui_ini"
require "airlinker"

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
        sys.publish(EVENTS.LVGL_TOUCH_REG) -- 触摸注册完成事件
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
    sys.publish(EVENTS.LCD_INITED, info.backend) -- 显示初始化完成事件，附带渲染后端
end

local lastDuty = 0

-- 全局只注册一次 PWM 事件回调（pwm.on 全局唯一，重复调用会覆盖）。
-- 必须在任何 step_start 之前注册，否则 EV_STEP_DONE 收不到；
-- step 队列执行完后硬件停止输出，全靠本回调恢复正常 PWM 输出。
pwm.on(function(channel, event, param)
    if channel ~= S.backlight_pwm then
        return
    end
    if event == pwm.EV_STEP_DONE then
        -- 队列结束后恢复常规 PWM，落到目标占空比（precision 默认 100，即百分比）
        pwm.setDuty(S.backlight_pwm, lastDuty)
        log.info("BL", "背光已设置", lastDuty)
    end
end)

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

hw.setRawBL = function(duty)
    duty = math.ceil(duty)
    pwm.setDuty(S.backlight_pwm, duty)
    --[[
    sys.taskInit(function()
        pwm.step_clear(S.backlight_pwm)
        local step = 1
        if lastDuty > duty then
            step = -1
        end
        for i = lastDuty, duty, step do
            -- step_add 的 duty 单位是千分比(0~1000)，CONF 里是百分比，需 *10
            pwm.step_add(S.backlight_pwm, S.backlight_freq, i * 10, 2)
        end
        pwm.step_start(S.backlight_pwm)
        lastDuty = duty
    end)]]
end

hw.blBrightness = function(brightness)
    local newBrightness = tonumber(brightness) or 100
    newBrightness = limitNumber(newBrightness, 0, 100)
    SYS_STA.BL_BRIGHTNESS = newBrightness
    local duty = mapNumber(newBrightness, 0, 100, S.backlight_duty_min, S.backlight_duty_max)
    hw.setRawBL(duty)
    log.info("BL", "背光已打开", SYS_STA.BL_BRIGHTNESS)
end

hw.blOpen = function()
    SYS_STA.BL_STATUS = CONSTS.BL_OPEN
    hw.blBrightness(SYS_STA.BL_BRIGHTNESS)
    log.info("BL", "背光已打开", SYS_STA.BL_BRIGHTNESS)
end

hw.blClose = function()
    SYS_STA.BL_STATUS = CONSTS.BL_CLOSE
    hw.setRawBL(0)
    log.info("BL", "背光已关闭")
end
