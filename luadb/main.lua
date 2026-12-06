PROJECT = "SMC_AIR1603"
VERSION = "0.1.0"

require "conf"
require "status"
require "toollib"
require "kvdb"
require "hwmain"

require "ui"

-- ==================== 主流程 ====================
sys.taskInit(function()
    hw.power_on()

    init_airui()
    preConverseFonts()
    bootUI_init()
    sys.wait(10)
    hw.blOpen()
    airlinker.init()
    sys.wait(1000)
    bootUI_destroy()
end)

sys.run()
