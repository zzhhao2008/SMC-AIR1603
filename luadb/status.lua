--[[
记录当前系统运行状态
]] 
local DBG_TAG = "status"

CONSTS = {
    WIFI_DISABLED = 0,
    WIFI_CONNECTED = 1,
    WIFI_CONNECTING = 2,
    WIFI_DISCONNECTED = 3,
    WIFI_CONNECT_FAILED = 4,
    WIFI_CONNECT_TIMEOUT = 5,
    WIFI_CONNECT_RESET = 6,
    WIFI_CONNECT_FAIL_MAX_RETRY = 7,
    WIFI_CONNECT_FAIL_MAX_TIMEOUT = 8,

    BL_OPEN = 1,
    BL_CLOSE = 0,

    SYS_BOOTING = 1,
    SYS_NORMAL = 2,
    SYS_SLEEP = 3
}

SYS_STA = {
    WIFI_STATUS = 0,
    WIFI_RSSI = 0,
    WIFI_SSID = "",
    WIFI_IP = "",
    WIFI_MAC = "",

    LCD_INITTED = false,
    TP_INITTED = false,
    BL_BRIGHTNESS = 100,
    BL_STATUS = 0, -- 屏幕背光状态

    SYS_STATUS = 1 -- 系统整体状态
}

SYS = {} -- 系统操作库

function SYS.TAGSTA(newsta)
    if newsta == nil then
        return SYS_STA
    else
        log.info(DBG_TAG, "更改系统状态：", newsta)
        SYS_STA = newsta
    end
end
