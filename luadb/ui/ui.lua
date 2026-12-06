--[[
UI执行环境、加载所有UI
]] 

UI = {
    W = CONF.screen.w,
    H = CONF.screen.h,
}

require "ui_boot"
require "ui_home" -- 首页 (启动完成后由 main.lua 调 homeUI_show 显示)

