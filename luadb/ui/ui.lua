--[[
UI执行环境、加载所有UI
]] 

UI = {
    W = CONF.screen.w,
    H = CONF.screen.h,
}

require "ui_boot"
require "ui_appmgr"  -- 应用生命周期管理 (须先于 ui_settings 加载, 其注册依赖它)
require "ui_home"    -- 首页 (启动完成后由 main.lua 调 homeUI_show 显示)
require "ui_settings" -- 系统设置 (注册进 ui_appmgr, 首页卡片拉起)

