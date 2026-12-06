--[[
固件基本配置
@module  conf
@summary Air8607
@version 2.0
@date    2026.11.03
@board   Air8607A（主控 Air1603）+ 10.1 寸 RGB 1024x600 + GT911 触摸
]]
CONF = {}

-- ==================== 屏幕 ====================
CONF.screen = {
    w = 1024,
    h = 600,
    rotation = 0,
    pin_rst = 15,        -- LCD 复位/显示使能
    pin_pwr = 17,        -- LCD 供电使能（低有效）
    backlight_pwm = 3,   -- 背光 PWM3（GPIO13）
    backlight_freq = 3000,  -- 背光 PWM 频率
    backlight_duty_max = 100,   -- 最大占空比
    backlight_duty_min = 30,
    tp = { port = 1, pin_rst = 14, pin_int = 51 },
    font_sizes = { 16, 20, 26 }, -- 界面用到的字号必须都在这里（hzfont 最小 16）
}

