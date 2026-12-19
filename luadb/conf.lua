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
    font_sizes = { 16, 20, 26, 48, 64 }, -- 界面用到的字号必须都在这里（hzfont 最小 16; 48/64 为首页时钟）
}

CONF.airlink={
    uart = 1,
    baud = 2000000,
    -- placeholder_ssid = "luatos", -- 占位 SSID：仅用于完成 6205 WLAN 硬件初始化
    ready_timeout = 10000,    -- AirLink 链路就绪超时(ms)
    connect_timeout = 30000,  -- WiFi 连接超时(ms)
}

-- ==================== 音频 / PA / TTS ====================
CONF.audio = {
    model = "dac",        -- 内置 DAC 输出（Air1603 无 I2S 录音）
    pa_ctrl = 73,         -- PA 功放使能脚：Air1603/8607 开发板 IO73（Air1601 V1.1=IO12，V1.2=IO73）
    pa_on_level = 1,      -- PA 打开电平：1=高电平使能
    dac_delay = 6,        -- DAC 启动前冗余时间，单位 100ms
    volume = 70,          -- 默认音量 0~100
    play_timeout = 60000, -- 单次播放等待结束回调超时(ms)
    queue_max = 8,        -- 播放排队上限
}

