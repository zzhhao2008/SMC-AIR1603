--[[
负责Airui的初始化
]] local S = CONF.screen
function init_airui()
    if not airui.init(S.w, S.h) then
        log.error("main", "airui.init 失败")
        return
    end
    airui.set_rotation(S.rotation or 0)
    SYS_STA.LCD_INITTED = true
    return true
end
