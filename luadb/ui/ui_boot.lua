-- logo 尺寸（1:1 居中显示，不缩放）
local LOGO_SIZE_X = 400
local LOGO_SIZE_Y = 258
-- logo 首帧上屏余量：airui 首帧刷新是异步的，RGB 帧缓冲跨热复位不清屏，
-- 背光早于首帧会把上一次会话的残留画面闪给用户（闪屏）。
-- 按屏幕尺寸取值：10寸 100ms、7寸 200ms；未列尺寸默认 100ms，真机闪屏时按表补
local BOOT_BACKLIGHT_DELAY_BY_SIZE = {
    [10] = 100,
    [7]  = 200,
}

local bg_shape
local logo_img

-- 底部状态标签：显示当前正在进行的操作
-- 字号 16 为 hzfont 下限，必须在 CONF.screen.font_sizes 中预转换过
local status_label
local pendingStatus = "正在启动..."
local STATUS_FONT = 16
local STATUS_H = 28
local STATUS_MARGIN = 12

-- 创建底部状态标签（依赖 hzfont 已预转换，故在 bootUI_init 时创建）
local function status_show()
    status_label = airui.label({
        x = 0,
        y = UI.H - STATUS_H - STATUS_MARGIN,
        w = UI.W,
        h = STATUS_H,
        text = pendingStatus,
        font_size = STATUS_FONT,
        color = 0xFFFFFF,
        align = airui.TEXT_ALIGN_CENTER,
    })
end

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
            x = math.floor((UI.W - LOGO_SIZE_X) / 2),
            y = math.floor((UI.H - LOGO_SIZE_Y) / 2),
            w = LOGO_SIZE_X, h = LOGO_SIZE_Y,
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
    if status_label then
        pcall(status_label.destroy, status_label)
        status_label = nil
    end
end

function bootUI_init()
    logo_show()
    status_show()
    SYS_STA.BOOT_UI = true
    log.info("boot_ui", "开机界面就绪", pendingStatus)
    return true
end

-- 更新开机界面底部状态文字（bootUI_init 之前调用会缓存，创建标签时生效）
function bootUI_status(text)
    pendingStatus = tostring(text or "")
    if status_label then
        local ok = pcall(status_label.set_text, status_label, pendingStatus)
        if not ok then
            log.warn("boot_ui", "状态标签刷新失败，重建", pendingStatus)
            pcall(status_label.destroy, status_label)
            status_label = nil
            status_show()
        end
    end
    return true
end

function bootUI_destroy()
    SYS_STA.BOOT_UI = false
    return logo_hide()
end
