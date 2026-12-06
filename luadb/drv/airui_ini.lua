--[[
负责Airui的初始化
]] -- 屏幕配置
local S = CONF.screen

function init_airui()
    if not airui.init(S.w, S.h) then
        log.error("main", "airui.init 失败")
        return
    end
    airui.set_rotation(S.rotation or 0)
    SYS_STA.LCD_INITTED = true
    SYS_STA.UI_INITTED = true
    sys.publish(EVENTS.LVGL_INITED) -- UI 框架初始化完成事件
    return true
end
-- 预先转换字体
function preConverseFonts()
    -- 界面用到的字号必须逐个加载，漏了不会报错，只会渲染出方框
    for _, sz in ipairs(S.font_sizes) do
        airui.font_load({
            type = "hzfont",
            size = sz,
            cache_size = 1024,
            antialias = 1
        })
    end
end
