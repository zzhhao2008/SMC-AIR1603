-- logo 尺寸（1:1 居中显示，不缩放）
local LOGO_SIZE = 128

-- logo 首帧上屏余量：airui 首帧刷新是异步的，RGB 帧缓冲跨热复位不清屏，
-- 背光早于首帧会把上一次会话的残留画面闪给用户（闪屏）。
-- 按屏幕尺寸取值：10寸 100ms、7寸 200ms；未列尺寸默认 100ms，真机闪屏时按表补
local BOOT_BACKLIGHT_DELAY_BY_SIZE = {
    [10] = 100,
    [7]  = 200,
}

local bg_shape
local logo_img

-- 画开机 logo：黑色全屏背景 + logo 图居中（裸 airui 形状，零字体/主题依赖）
local function logo_show()
    bg_shape = airui.shape({
        x = 0, y = 0, w = UI.W, h = UI.H,
        items = {
            { type = "rect", x = 0, y = 0, w = UI.W, h = UI.H,
              fill = true, fill_color = 0x000000, color = 0x000000 },
        },
    })

    -- logo 居中 1:1 显示；资源缺失只显示黑底
    local logo_path = nil
    for _, p in ipairs({ "/luadb/logo.png", "/logo.png" }) do
        if io.exists(p) then
            logo_path = p
            break
        end
    end
    if logo_path then
        logo_img = airui.image({
            x = math.floor((UI.W - LOGO_SIZE) / 2),
            y = math.floor((UI.H - LOGO_SIZE) / 2),
            w = LOGO_SIZE, h = LOGO_SIZE,
            src = logo_path,
        })
        log.info("boot_ui", "LOGO 显示", logo_path)
    else
        log.warn("boot_ui", "logo 资源缺失，仅显示黑底")
    end
end

-- 销毁 logo 形状释放资源（FB 保留 logo 帧，桌面首帧自然覆盖）
local function logo_hide()
    if logo_img then
        pcall(logo_img.destroy, logo_img)
        logo_img = nil
    end
    if bg_shape then
        pcall(bg_shape.destroy, bg_shape)
        bg_shape = nil
    end
end

function bootUI_init()
    return logo_show()
end

function bootUI_destroy()
    return logo_hide()
end