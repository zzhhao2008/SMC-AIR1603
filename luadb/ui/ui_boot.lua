-- 开机画面 (安卓 14 风格): 纯黑背景 + 居中 logo + logo 下方四颗渐次点亮的
-- 圆点加载器 + 底部灰色小字状态。对应 Android 14 开机的"logo + loader"结构。
--
-- logo 显示尺寸: 需与 /luadb/logo.png 实际宽高比一致, 否则会拉伸变形
-- (当前 logo.png 为 256x256 方图, 显示 160x160)
local LOGO_SIZE_X = 400
local LOGO_SIZE_Y = 258
-- logo 整体略高于屏幕中心 (安卓 14 开机 logo 视觉位置), 下方留给加载圆点
local LOGO_RAISE = 60

-- logo 首帧上屏余量：airui 首帧刷新是异步的，RGB 帧缓冲跨热复位不清屏，
-- 背光早于首帧会把上一次会话的残留画面闪给用户（闪屏）。
-- 按屏幕尺寸取值：10寸 100ms、7寸 200ms；未列尺寸默认 100ms，真机闪屏时按表补
local BOOT_BACKLIGHT_DELAY_BY_SIZE = {
    [10] = 100,
    [7]  = 200,
}

local bg_shape
local logo_img
local logo_bottom -- logo 底边 y (圆点加载器摆在其下方)

-- 圆点加载器 (安卓 14 风格): 4 颗圆点, 150ms 轮流点亮 + 前一颗半亮拖尾
local DOT_N = 4
local DOT_D = 12      -- 圆点直径
local DOT_GAP = 10    -- 圆点间距
local dots = {}
local dotTimer = nil

-- 底部状态标签：显示当前正在进行的操作 (灰色小字, 居中, 类似安卓"powered by"位置)
-- 字号 16 为 hzfont 下限，必须在 CONF.screen.font_sizes 中预转换过
local status_label
local pendingStatus = "正在启动..."
local STATUS_FONT = 16
local STATUS_MARGIN = 56

-- 创建底部状态标签（依赖 hzfont 已预转换，故在 bootUI_init 时创建）
local function status_show()
    status_label = airui.label({
        x = 0,
        y = UI.H - STATUS_MARGIN,
        w = UI.W,
        h = math.floor(STATUS_FONT * 1.6), -- hzfont 行高偏大, 留足防 CJK 裁字
        text = pendingStatus,
        font_size = STATUS_FONT,
        color = 0x9AA0A6,
        align = airui.TEXT_ALIGN_CENTER,
    })
end

-- 画开机 logo：黑色全屏背景 + logo 居中略偏上（裸 airui 形状，零字体/主题依赖）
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
        local ly = math.floor((UI.H - LOGO_SIZE_Y) / 2) - LOGO_RAISE
        logo_img = airui.image({
            x = math.floor((UI.W - LOGO_SIZE_X) / 2),
            y = ly,
            w = LOGO_SIZE_X, h = LOGO_SIZE_Y,
            src = logo_path,
        })
        logo_bottom = ly + LOGO_SIZE_Y
        log.info("boot_ui", "LOGO 显示", logo_path)
    else
        -- 无 logo 时圆点摆在屏幕中心稍下
        logo_bottom = math.floor(UI.H / 2) - 20
        log.warn("boot_ui", "logo 资源缺失，仅显示黑底")
    end
end

-- 四颗圆点加载器: 依次点亮, 前一颗保持半亮拖尾 (安卓 14 开机 loader 观感)
local function dots_show()
    local total = DOT_N * DOT_D + (DOT_N - 1) * DOT_GAP
    local x0 = math.floor((UI.W - total) / 2)
    local y0 = (logo_bottom or math.floor(UI.H / 2)) + 44
    for i = 1, DOT_N do
        dots[i] = airui.container({
            x = x0 + (i - 1) * (DOT_D + DOT_GAP),
            y = y0,
            w = DOT_D, h = DOT_D,
            color = 0xFFFFFF, color_opacity = 60,
            radius = math.floor(DOT_D / 2),
        })
    end

    local dotIdx = 0
    local function pulse()
        dotIdx = (dotIdx + 1) % DOT_N
        for i = 1, DOT_N do
            local dot = dots[i]
            if dot then
                local opa
                if (i - 1) == dotIdx then
                    opa = 255
                elseif (i - 1) == (dotIdx + DOT_N - 1) % DOT_N then
                    opa = 150
                else
                    opa = 60
                end
                pcall(dot.set_color, dot, 0xFFFFFF, opa)
            end
        end
    end
    pulse() -- 先点亮第一颗, 再进循环
    dotTimer = sys.timerLoopStart(pulse, 150)
end

-- 销毁开机界面释放资源（FB 保留最后一帧，桌面首帧自然覆盖）
local function logo_hide()
    if dotTimer then
        sys.timerStop(dotTimer)
        dotTimer = nil
    end
    for i = 1, DOT_N do
        if dots[i] then
            pcall(dots[i].destroy, dots[i])
            dots[i] = nil
        end
    end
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
    dots_show()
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
