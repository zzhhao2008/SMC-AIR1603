PROJECT = "SMC_AIR1603"
VERSION = "0.1.0"

require "conf"
require "status"
require "toollib"
require "hwmain"

-- ==================== 触摸 ====================

function kb_test()
    -- 创建键盘
    local kb = airui.keyboard({
        mode = "pinyin_26"
    })

    -- 创建输入框
    local ta = airui.textarea({
        x = 20,
        y = 20,
        placeholder = "请输入"
    })

    -- 将输入框关联键盘
    ta:attach_keyboard(kb)

    -- 返回当前绑定的 textarea，推荐使用输入框关联键盘的方式
    local target = kb:get_target()
    if target then
        log.info("keyboard", "已绑定到输入框")
    end
end

-- ==================== 主流程 ====================
sys.taskInit(function()
    hw.power_on()

    init_airui()
    preConverseFonts()

    kb_test()
end)

sys.run()
