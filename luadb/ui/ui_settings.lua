--[[
ui_settings.lua -- 系统设置 (安卓 14 平板双栏风格: 左侧总菜单 + 右侧详细设置)

布局 (1024x600):
  顶栏:   返回按钮 (玻璃圆) + "设置" 标题;
  左栏:   分类列表 (WLAN/显示/声音/关于设备), 选中项套高亮药丸;
  右栏:   选中分类的详情页 —— 标题 + 设置行 (标题/摘要 + 右侧控件),
          行间细分隔线。四个详情面板一次性建好后常驻, 切分类只做
          hidden 切换 (对应旧工程 menuPages 模式, 零重建)。

真实功能:
  * 显示亮度: +/- 按钮经 hw.blBrightness 实际调节 PWM 背光;
  * 其余条目为占位, 点击/切换弹 toast "暂未开放"。

生命周期: 经 ui_appmgr 拉起 ——
  appmgr.open("settings") -> M.start();  返回键 -> appmgr.back() -> M.stop()。
--]]

local W, H = UI.W, UI.H
local M = { name = "系统设置" }

-- ==================== 常量 ====================

local COLORS = {
    TEXT_MAIN = 0xFFFFFF,
    TEXT_SOFT = 0xE8EEF7,
    TEXT_SUB  = 0x9FB0C8,
    PANE_OPA  = 24,     -- 左右栏毛玻璃底
    SEL_OPA   = 64,     -- 左栏选中高亮
    LINE      = 0x3A4757,
    ACCENT    = 0x4F8CFF,
    BTN_BG    = 0xFFFFFF,
    BTN_OPA   = 40,
}

-- 左栏 (总菜单)
local LIST_X, LIST_Y, LIST_W = 24, 88, 260
local ROW_H, ROW_GAP = 68, 10
-- 右栏 (详细设置)
local PANE_X = LIST_X + LIST_W + 20
local PANE_Y = 88
local PANE_W = W - PANE_X - 24
local PANE_H = H - PANE_Y - 24
local ROW_STEP = 96   -- 详情行步距 (行高 84 + 间隔)
local ROW_Y0 = 64     -- 首行 y (面板标题下方)

-- WiFi 状态文案 (SYS_STA.WIFI_STATUS -> CONSTS.WIFI_*)
local function wifiStatusText()
    local m = {
        [CONSTS.WIFI_DISABLED] = "WiFi 未启用",
        [CONSTS.WIFI_CONNECTED] = "WiFi 已连接",
        [CONSTS.WIFI_CONNECTING] = "WiFi 连接中",
        [CONSTS.WIFI_DISCONNECTED] = "WiFi 未连接",
    }
    return m[SYS_STA.WIFI_STATUS] or "WiFi 未连接"
end

-- 分类: id / 显示名 / 图标 / 详情页标题
local SECTIONS = {
    { id = "wlan",  name = "WLAN",    icon = "wifi",    title = "WLAN" },
    { id = "disp",  name = "显示",    icon = "display", title = "显示" },
    { id = "sound", name = "声音",    icon = "sound",   title = "声音" },
    { id = "about", name = "关于设备", icon = "info",    title = "关于设备" },
}

-- hzfont 行高偏大, label 高度按 1.6 倍字号
local function lh(fs)
    return math.floor(fs * 1.6)
end

-- ==================== 页面状态 ====================

local bgLayers = {}   -- 背景渐变 (与根容器平级, 垫底)
local root = nil      -- 页面根容器
local panePages = {}  -- [i] = 右栏详情面板 (建好常驻, hidden 切换)
local selMarks = {}   -- [i] = 左栏选中高亮药丸
local briBar, briValLabel

-- ==================== 基础控件 ====================

-- 降级背景: 16 段垂直渐变 (与首页同配色)
local function buildGradient()
    local items = {}
    local N = 16
    local sh = math.ceil(H / N)
    local top, bot = { 0x1C, 0x2B, 0x4D }, { 0x0C, 0x13, 0x22 }
    for i = 0, N - 1 do
        local c = {}
        for k = 1, 3 do
            c[k] = math.floor(top[k] + (bot[k] - top[k]) * i / (N - 1))
        end
        local col = c[1] * 65536 + c[2] * 256 + c[3]
        items[#items + 1] = { type = "rect", x = 0, y = i * sh, w = W, h = sh + 1,
            fill = true, fill_color = col, color = col }
    end
    return airui.shape({ x = 0, y = 0, w = W, h = H, items = items })
end

-- 开关: airui.switch 优先, 失败 (固件缺组件) 时退化为文本按钮
local function makeSwitch(parent, x, y, checked, cb)
    local ok, sw = pcall(airui.switch, {
        parent = parent, x = x, y = y, w = 52, h = 28,
        checked = checked, on_change = cb,
    })
    if ok and sw then
        return sw
    end
    local state = checked
    local btn = airui.button({
        parent = parent, x = x, y = y, w = 64, h = 32,
        text = state and "开" or "关", font_size = 16,
        style = { bg_color = state and COLORS.ACCENT or 0x3A4757,
            radius = 16, pad = 0 },
        on_click = function()
            state = not state
            pcall(btn.set_text, btn, state and "开" or "关")
            pcall(btn.set_style, btn, { bg_color = state and COLORS.ACCENT or 0x3A4757 })
            if cb then cb(state) end
        end,
    })
    return btn
end

-- 详情行: 标题 (+摘要) + 可选右侧控件, 底部细分隔线
-- y 为行顶; 摘要存在时行内两行文本
local function makeRow(parent, y, title, summary, widgetFn)
    local row = airui.container({
        parent = parent, x = 0, y = y, w = PANE_W, h = ROW_STEP - 12,
    })
    if summary then
        airui.label({ parent = row, x = 24, y = 10, w = PANE_W - 220, h = lh(20),
            text = title, font_size = 20, color = COLORS.TEXT_MAIN })
        airui.label({ parent = row, x = 24, y = 10 + lh(20), w = PANE_W - 220, h = lh(16),
            text = summary, font_size = 16, color = COLORS.TEXT_SUB })
    else
        airui.label({ parent = row, x = 24, y = math.floor((ROW_STEP - 12 - lh(20)) / 2),
            w = PANE_W - 220, h = lh(20), text = title, font_size = 20,
            color = COLORS.TEXT_MAIN })
    end
    if widgetFn then
        widgetFn(row, PANE_W)
    end
    airui.container({ parent = parent, x = 24, y = y + ROW_STEP - 12,
        w = PANE_W - 48, h = 1, color = COLORS.LINE, color_opacity = 110 })
end

-- 玻璃小按钮 (圆角)
local function glassBtn(parent, x, y, w, h, text, cb)
    return airui.button({
        parent = parent, x = x, y = y, w = w, h = h,
        text = text, font_size = 20,
        style = { bg_color = COLORS.BTN_BG, bg_opa = COLORS.BTN_OPA,
            radius = math.floor(h / 2), pad = 0 },
        on_click = cb,
    })
end

-- ==================== 详情面板 ====================

-- 亮度 (+/- 实际调 PWM 背光)
local function setBrightness(v)
    v = limitNumber(math.floor(tonumber(v) or 100), 0, 100)
    SYS_STA.BL_BRIGHTNESS = v
    pcall(hw.blBrightness, v)
    if briValLabel then
        pcall(briValLabel.set_text, briValLabel, v .. "%")
    end
    if briBar then
        pcall(briBar.set_value, briBar, v)
    end
end

local function buildDispPane(page)
    -- 亮度调节区 (面板标题下方, 行区之上)
    airui.label({ parent = page, x = 24, y = 64, w = PANE_W - 48, h = lh(20),
        text = "亮度", font_size = 20, color = COLORS.TEXT_MAIN })
    briBar = airui.bar({
        parent = page, x = 24, y = 104, w = PANE_W - 330, h = 12,
        value = SYS_STA.BL_BRIGHTNESS or 100, min = 0, max = 100,
        radius = 6, indicator_color = COLORS.ACCENT, bg_color = 0x3A4757,
    })
    briValLabel = airui.label({ parent = page, x = PANE_W - 296, y = 94, w = 90, h = lh(20),
        text = tostring(SYS_STA.BL_BRIGHTNESS or 100) .. "%", font_size = 20,
        color = COLORS.TEXT_SUB })
    glassBtn(page, PANE_W - 196, 88, 84, 44, " - ",
        function() setBrightness((SYS_STA.BL_BRIGHTNESS or 100) - 20) end)
    glassBtn(page, PANE_W - 104, 88, 84, 44, " + ",
        function() setBrightness((SYS_STA.BL_BRIGHTNESS or 100) + 20) end)

    makeRow(page, 150, "自动息屏", "暂未开放", function(row)
        makeSwitch(row, PANE_W - 104, 22, false,
            function() appmgr.toast("自动息屏 · 暂未开放") end)
    end)
    makeRow(page, 150 + ROW_STEP, "壁纸", "跟随首页壁纸设置", function(row)
        glassBtn(row, PANE_W - 152, 14, 120, 44, "去设置",
            function() appmgr.toast("壁纸设置 · 暂未开放") end)
    end)
end

local function buildWlanPane(page)
    makeRow(page, ROW_Y0, "WLAN", "开启后连接无线网络", function(row)
        makeSwitch(row, PANE_W - 104, 22, SYS_STA.WIFI_STATUS == CONSTS.WIFI_CONNECTED,
            function(state)
                appmgr.toast(state and "WLAN 开启 · 暂未开放" or "WLAN 已关闭")
            end)
    end)
    makeRow(page, ROW_Y0 + ROW_STEP, "当前状态", wifiStatusText())
    makeRow(page, ROW_Y0 + ROW_STEP * 2, "已保存的网络", "0 个")
end

local function buildSoundPane(page)
    makeRow(page, ROW_Y0, "触摸提示音", "点按时的反馈音", function(row)
        makeSwitch(row, PANE_W - 104, 22, false,
            function() appmgr.toast("触摸提示音 · 暂未开放") end)
    end)
    makeRow(page, ROW_Y0 + ROW_STEP, "提示音量", "--")
end

local function buildAboutPane(page)
    local sysver = "-"
    pcall(function() sysver = "LuatOS " .. rtos.version() end)
    makeRow(page, ROW_Y0, "设备名称", "SMC_AIR1603")
    makeRow(page, ROW_Y0 + ROW_STEP, "固件版本", "V" .. (VERSION or "?"))
    makeRow(page, ROW_Y0 + ROW_STEP * 2, "屏幕分辨率",
        tostring(CONF.screen.w) .. " x " .. tostring(CONF.screen.h))
    makeRow(page, ROW_Y0 + ROW_STEP * 3, "运行环境", sysver)
end

local BUILDERS = { buildWlanPane, buildDispPane, buildSoundPane, buildAboutPane }

-- ==================== 分类切换 ====================

local function selectSection(idx)
    for i = 1, #SECTIONS do
        if selMarks[i] then
            pcall(selMarks[i].set_hidden, selMarks[i], i ~= idx)
        end
        if panePages[i] then
            pcall(panePages[i].set_hidden, panePages[i], i ~= idx)
        end
    end
end

-- ==================== 生命周期 ====================

-- 建页 (appmgr.open -> start)
function M.start()
    -- 背景渐变 (垫底, 与根容器平级)
    bgLayers = { buildGradient() }

    root = airui.container({ x = 0, y = 0, w = W, h = H })

    -- 顶栏: 返回 + 标题
    airui.button({
        parent = root, x = 20, y = 14, w = 48, h = 48,
        text = "<", font_size = 22,
        style = { bg_color = 0xFFFFFF, bg_opa = 30, radius = 24, pad = 0 },
        on_click = function() appmgr.back() end,
    })
    airui.label({ parent = root, x = 84, y = 22, w = 200, h = lh(26),
        text = "设置", font_size = 26, color = COLORS.TEXT_MAIN })

    -- 左栏: 分类列表 (毛玻璃底 + 高亮药丸 + 行按钮)
    airui.container({ parent = root, x = LIST_X, y = LIST_Y, w = LIST_W, h = PANE_H,
        color = 0xFFFFFF, color_opacity = COLORS.PANE_OPA, radius = 20 })
    for i, sec in ipairs(SECTIONS) do
        local rowY = 14 + (i - 1) * (ROW_H + ROW_GAP)
        selMarks[i] = airui.container({
            parent = root, x = LIST_X + 8, y = LIST_Y + rowY,
            w = LIST_W - 16, h = ROW_H,
            color = COLORS.ACCENT, color_opacity = 90,
            radius = math.floor(ROW_H / 2),
        })
        pcall(selMarks[i].set_hidden, selMarks[i], true)
        airui.button({
            parent = root, x = LIST_X + 8, y = LIST_Y + rowY,
            w = LIST_W - 16, h = ROW_H,
            style = { bg_color = 0, bg_opa = 0, border_width = 0, radius = math.floor(ROW_H / 2), pad = 0 },
            on_click = function() selectSection(i) end,
        })
        -- 行内容 (图标 + 名称), 建在行按钮之上
        local rowTop = LIST_Y + rowY
        airui.image({ parent = root, x = LIST_X + 20, y = rowTop + math.floor((ROW_H - 32) / 2),
            w = 32, h = 32, src = "/luadb/" .. sec.icon .. ".png" })
        airui.label({ parent = root, x = LIST_X + 64, y = rowTop + math.floor((ROW_H - lh(20)) / 2) + 4,
            w = LIST_W - 72, h = lh(20), text = sec.name, font_size = 20,
            color = COLORS.TEXT_MAIN })
    end

    -- 右栏: 详情面板 (全部建好, hidden 切换)
    for i, sec in ipairs(SECTIONS) do
        local page = airui.container({
            parent = root, x = PANE_X, y = PANE_Y, w = PANE_W, h = PANE_H,
            color = 0xFFFFFF, color_opacity = COLORS.PANE_OPA, radius = 20,
        })
        panePages[i] = page
        airui.label({ parent = page, x = 24, y = 14, w = PANE_W - 48, h = lh(26),
            text = sec.title, font_size = 26, color = COLORS.TEXT_MAIN })
        BUILDERS[i](page)
        pcall(page.set_hidden, page, i ~= 1)
    end

    selectSection(1)
    appmgr.toastInit()
    log.info("settings", "设置页已显示")
end

-- 毁页 (appmgr.back -> stop); 根容器销毁连带清掉全部子控件
function M.stop()
    if root then
        pcall(root.destroy, root)
        root = nil
    end
    for i = #bgLayers, 1, -1 do
        pcall(bgLayers[i].destroy, bgLayers[i])
        bgLayers[i] = nil
    end
    panePages = {}
    selMarks = {}
    briBar, briValLabel = nil, nil
    appmgr.toastDestroy()
    log.info("settings", "设置页已销毁")
end

appmgr.register("settings", M)

return M
