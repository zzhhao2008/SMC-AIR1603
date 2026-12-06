--[[
ui_home.lua -- 首页 (参考旧项目 ui_m.lua 布局, 安卓 14 风格深色主题, 适配 1024x600 airui)

结构:
  背景:    优先加载壁纸图 (bg_home.jpg/png), 缺失时降级为单 shape 绘制的
           16 段垂直渐变 (深蓝 -> 近黑), 无资源依赖;
  顶部:    左侧大号时钟 (hero) + 问候语/日期, 右侧 WiFi 与版本"胶囊"状态条;
  下方:    4 列半透明毛玻璃卡片网格, 应用图标 (安卓 14 圆形彩色底 + 白色
           Material 风格图形, 预制在 /luadb/icons/*.png) + 白字名称。

实测经验 (PC 模拟器 1.25 倍缩放截图逐像素核对过):
  * airui.button 有默认内边距, 子控件坐标是相对"内容区"而非边框,
    必须在 style 里显式 pad = 0, 否则整排子控件右移 ~20px;
  * hzfont 实际行高明显大于字号, label 高度按 1.6 倍字号给, 小了 CJK
    字形下半被裁; label 只做水平对齐, 垂直居中一律靠 y 手动摆;
  * lvgl msgbox 走 LVGL 默认主题, 文字字号失控, 本页提示用自制 toast
    (深色圆角胶囊, 底部居中, 1.5s 自动隐藏) 替代。

要点:
  * 条目在 APP_ITEMS 里按 { name, icon, cb } 描述, 与旧工程 menueitems
    同构: 业务页面就绪后给 cb 填回调即可, 增删条目只改表, 布局自动重排;
    未填 cb 的条目点击弹 toast"功能开发中";
  * 控件一次性构建常驻; 每秒只刷新时钟文本, 日期/问候/WiFi 仅在内容
    变化时 set_text, 避免每秒重复重绘同一内容;
  * 时钟大字号 (48) 必须在 conf.lua 的 CONF.screen.font_sizes 中声明,
    否则 hzfont 不预转换, 渲染成方框且不报错;
  * 模块顶层不创建任何 UI 组件 (airui.init 之前加载本模块是安全的),
    组件统一在 homeUI_show() 首次调用时构建; homeUI_destroy() 预留给
    页面切换框架。
--]]

local W, H = UI.W, UI.H

-- 主题配色 (深色)
local COLORS = {
    TEXT_MAIN = 0xFFFFFF, -- 主文字 (纯白)
    TEXT_SOFT = 0xE8EEF7, -- 问候语
    TEXT_SUB  = 0x9FB0C8, -- 次要文字 (日期)
    CHIP_TEXT = 0xD7E1F0, -- 胶囊内文字
    CARD_BG   = 0xFFFFFF, -- 卡片底色 (低透明度)
    CARD_OPA  = 30,       -- 卡片透明度 0-255 (毛玻璃效果)
    CARD_DOWN_OPA = 56,   -- 按下态透明度 (变亮反馈)
    CHIP_OPA  = 36,       -- 状态胶囊透明度
    TOAST_BG  = 0x1C2530, -- toast 胶囊底色
}

-- 壁纸候选路径 (取第一个存在的; 全缺失时用代码渐变)
local BG_CANDIDATES = {
    "/luadb/bg_home.jpg",
    "/luadb/bg_home.png",
    "/bg_home.jpg",
    "/bg_home.png",
}

-- 渐变降级: 顶/底色 (深蓝 -> 近黑)
local GRAD_TOP = { 0x1C, 0x2B, 0x4D }
local GRAD_BOT = { 0x0C, 0x13, 0x22 }

-- 顶部状态区高度
local TOP_H = 120

-- 卡片网格参数 (对应旧工程 MENU_*)
local COLS = 4        -- 列数 (1024 宽, 旧工程 320 宽用 2 列)
local MX = 32         -- 左右外边距 (与顶部文字对齐)
local GAPX = 16       -- 列间距
local GAPY = 16       -- 行间距
local BOTTOM = 28     -- 底部留白
local CARD_H = 96     -- 卡片高度
local ICON = 56       -- 应用图标边长 (安卓 14 圆形彩色底)
local CHIP_H = 38     -- 状态胶囊高度

-- hzfont 行高实测偏大: label 高度按 1.6 倍字号给, 防止 CJK 字形下半被裁
local function lineHeight(fs)
    return math.floor(fs * 1.6)
end

-- 应用条目: name 显示名 / icon 图标 (/luadb/icons/<icon>.png) / cb 点击回调
-- 与旧工程 menueitems 同构; cb 待业务页面就绪后填入
local APP_ITEMS = {
    { name = "词典",       icon = "dict",     cb = nil },
    { name = "函数图像",   icon = "graph",    cb = nil },
    { name = "科学计算器", icon = "calc",     cb = nil },
    { name = "知识点手册", icon = "klg",      cb = nil },
    { name = "元素周期表", icon = "periodic", cb = nil },
    { name = "番茄钟",     icon = "timer",    cb = nil },
    { name = "日历",       icon = "calen",    cb = nil },
    { name = "天气",       icon = "weather",  cb = nil },
    { name = "媒体",       icon = "media",    cb = nil },
    { name = "系统更新",   icon = "ota",      cb = nil },
    { name = "系统设置",   icon = "settings", cb = nil },
}

-- WiFi 状态文案 (SYS_STA.WIFI_STATUS -> CONSTS.WIFI_*)
local WIFI_TEXT = {
    [CONSTS.WIFI_DISABLED] = "WiFi 未启用",
    [CONSTS.WIFI_CONNECTED] = "WiFi 已连接",
    [CONSTS.WIFI_CONNECTING] = "WiFi 连接中",
    [CONSTS.WIFI_DISCONNECTED] = "WiFi 未连接",
}

local WEEK = { "周日", "周一", "周二", "周三", "周四", "周五", "周六" }

-- ====================================================================
-- 页面状态
-- ====================================================================

local built = false
local bgRoot = nil        -- 内容根容器 (透明), destroy 它即清掉全部内容
local bgLayers = {}       -- 背景层 + toast (与 bgRoot 平级, 后建在上)
local loopTimer = nil
local homeClock, homeGreet, homeDate, homeWifiLabel
local toastBox, toastLabel, toastTimer
local lastDateStr, lastGreetStr, lastWifiStr

-- ====================================================================
-- toast 提示: 深色圆角胶囊底部居中, 1.5s 自动隐藏
-- (lvgl msgbox 无法控制字号, 弃用)
-- ====================================================================

local TOAST_W, TOAST_H = 360, 52

local function toastCreate()
    toastBox = airui.container({
        x = math.floor((W - TOAST_W) / 2), y = H - 120,
        w = TOAST_W, h = TOAST_H,
        color = COLORS.TOAST_BG, color_opacity = 242,
        radius = math.floor(TOAST_H / 2),
    })
    toastLabel = airui.label({
        parent = toastBox,
        x = 0, y = math.floor((TOAST_H - lineHeight(16)) / 2),
        w = TOAST_W, h = lineHeight(16),
        text = "",
        font_size = 16,
        color = 0xFFFFFF,
        align = airui.TEXT_ALIGN_CENTER,
    })
    pcall(toastBox.hide, toastBox)
end

local function toast(name)
    if not toastBox then
        return
    end
    pcall(toastLabel.set_text, toastLabel, name .. " · 功能开发中")
    pcall(toastBox.open, toastBox)
    if toastTimer then
        sys.timerStop(toastTimer)
    end
    toastTimer = sys.timerStart(function()
        if toastBox then
            pcall(toastBox.hide, toastBox)
        end
    end, 1500)
end

-- ====================================================================
-- 背景: 壁纸图优先, 缺失时单 shape 画 16 段垂直渐变
-- ====================================================================

local function buildBackground()
    for _, p in ipairs(BG_CANDIDATES) do
        if io.exists(p) then
            local img = airui.image({ x = 0, y = 0, w = W, h = H, src = p })
            log.info("home", "壁纸已加载", p)
            return { img }
        end
    end

    local items = {}
    local N = 16
    local sh = math.ceil(H / N)
    for i = 0, N - 1 do
        local c = {}
        for k = 1, 3 do
            c[k] = math.floor(GRAD_TOP[k] +
                (GRAD_BOT[k] - GRAD_TOP[k]) * i / (N - 1))
        end
        local col = c[1] * 65536 + c[2] * 256 + c[3]
        items[#items + 1] = {
            type = "rect",
            x = 0, y = i * sh, w = W, h = sh + 1, -- +1 防止色带间漏缝
            fill = true, fill_color = col, color = col,
        }
    end
    log.info("home", "壁纸缺失, 使用渐变背景")
    return { airui.shape({ x = 0, y = 0, w = W, h = H, items = items }) }
end

-- ====================================================================
-- 状态胶囊: 半透明白底圆角条 + 居中文字, 返回容器与标签引用
-- ====================================================================

local function makeChip(x, w, text)
    local chip = airui.container({
        x = x, y = 26, w = w, h = CHIP_H,
        color = 0xFFFFFF, color_opacity = COLORS.CHIP_OPA,
        radius = math.floor(CHIP_H / 2),
    })
    local label = airui.label({
        parent = chip,
        x = 0, y = math.floor((CHIP_H - lineHeight(16)) / 2),
        w = w, h = lineHeight(16),
        text = text,
        font_size = 16,
        color = COLORS.CHIP_TEXT,
        align = airui.TEXT_ALIGN_CENTER,
    })
    return chip, label
end

-- ====================================================================
-- 单张卡片: 半透明毛玻璃 + 安卓 14 风格应用图标 + 白字名称
-- 按钮 style 必须 pad = 0: button 自带默认内边距, 子控件坐标是相对
-- 内容区的, 不清零会整体右移 ~20px (实测踩坑)
-- ====================================================================

local function makeCard(parent, x, y, w, h, item)
    local card = airui.button({
        parent = parent,
        x = x, y = y, w = w, h = h,
        style = {
            bg_color = COLORS.CARD_BG,
            bg_opa = COLORS.CARD_OPA,
            border_width = 0,
            radius = 16,
            pad = 0,
            pressed_bg_color = COLORS.CARD_BG,
            pressed_bg_opa = COLORS.CARD_DOWN_OPA,
        },
        on_click = function()
            if item.cb then
                item.cb()
            else
                toast(item.name)
            end
        end,
    })

    -- 应用图标 (圆形彩色底白图形, 预制 PNG)
    airui.image({
        parent = card,
        x = 14, y = math.floor((h - ICON) / 2),
        w = ICON, h = ICON,
        src = "/luadb/" .. (item.icon or "dict") .. ".png",
    })

    -- 名称 (白字, 图标右侧)
    airui.label({
        parent = card,
        x = 14 + ICON + 14, y = math.floor((h - lineHeight(20)) / 2),
        w = w - (14 + ICON + 14) - 12, h = lineHeight(20),
        text = item.name or "",
        font_size = 20,
        color = COLORS.TEXT_MAIN,
    })
end

-- ====================================================================
-- 构建卡片网格: COLS 列等宽, 行数按条目数自适应, 整片垂直居中
-- ====================================================================

local function buildGrid(parent)
    local n = #APP_ITEMS
    local rows = math.max(1, math.ceil(n / COLS))

    local areaH = H - TOP_H - BOTTOM
    local cardW = math.floor((W - MX * 2 - GAPX * (COLS - 1)) / COLS)
    local totalH = CARD_H * rows + GAPY * (rows - 1)
    local y0 = TOP_H + math.max(0, math.floor((areaH - totalH) / 2))

    for i = 1, n do
        local col = (i - 1) % COLS
        local row = math.floor((i - 1) / COLS)
        makeCard(parent, MX + col * (cardW + GAPX), y0 + row * (CARD_H + GAPY),
            cardW, CARD_H, APP_ITEMS[i])
    end
end

-- ====================================================================
-- 问候语 (按小时)
-- ====================================================================

local function greetingText(hour)
    if hour < 5 then return "夜深了" end
    if hour < 9 then return "早上好" end
    if hour < 12 then return "上午好" end
    if hour < 14 then return "中午好" end
    if hour < 18 then return "下午好" end
    return "晚上好"
end

-- ====================================================================
-- 每秒刷新: 时钟必刷; 日期/问候/WiFi 仅在内容变化时 set_text
-- ====================================================================

local function refresh()
    local ok, t = pcall(os.date, "*t")
    if ok and t then
        if homeClock then
            homeClock:set_text(padString(t.hour) .. ":" .. padString(t.min) .. ":" ..
                padString(t.sec))
        end
        if homeDate then
            local ds = t.year .. "年" .. padString(t.month) .. "月" ..
                padString(t.day) .. "日 · " .. (WEEK[t.wday] or "")
            if ds ~= lastDateStr then
                lastDateStr = ds
                homeDate:set_text(ds)
            end
        end
        if homeGreet then
            local gs = greetingText(t.hour)
            if gs ~= lastGreetStr then
                lastGreetStr = gs
                homeGreet:set_text(gs)
            end
        end
    end
    if homeWifiLabel then
        local ws = WIFI_TEXT[SYS_STA.WIFI_STATUS] or "WiFi 未连接"
        if ws ~= lastWifiStr then
            lastWifiStr = ws
            homeWifiLabel:set_text(ws)
        end
    end
end

-- ====================================================================
-- 对外接口
-- ====================================================================

-- 构建并显示首页 (幂等: 重复调用不重建)
function homeUI_show()
    if built then
        return
    end
    built = true

    -- 背景层 (壁纸或渐变, 先建垫底)
    bgLayers = buildBackground()

    -- 内容根容器 (透明, 叠在背景上; 后创建者在上层)
    bgRoot = airui.container({ x = 0, y = 0, w = W, h = H })

    -- 左侧 hero 大时钟 (对应旧主屏 hourLabel)
    homeClock = airui.label({
        parent = bgRoot,
        x = MX, y = 12, w = 300, h = lineHeight(48),
        text = "00:00:00",
        font_size = 48,
        color = COLORS.TEXT_MAIN,
    })
    -- 问候语 + 日期 (时钟右侧)
    homeGreet = airui.label({
        parent = bgRoot,
        x = MX + 312, y = 26, w = 240, h = lineHeight(20),
        text = "",
        font_size = 20,
        color = COLORS.TEXT_SOFT,
    })
    homeDate = airui.label({
        parent = bgRoot,
        x = MX + 312, y = 64, w = 340, h = lineHeight(16),
        text = "",
        font_size = 16,
        color = COLORS.TEXT_SUB,
    })

    -- 右侧状态胶囊: WiFi + 固件版本
    local chipWifiX = W - MX - 150
    _, homeWifiLabel = makeChip(chipWifiX, 150, "WiFi 未连接") -- 持有标签引用供刷新
    makeChip(chipWifiX - 12 - 110, 110, "V" .. (VERSION or "?"))

    -- 卡片网格 (构建后常驻)
    buildGrid(bgRoot)

    -- toast (最后建, 保证浮在最上层)
    toastCreate()
    table.insert(bgLayers, toastBox)

    refresh()
    loopTimer = sys.timerLoopStart(refresh, 1000)
    log.info("home", "首页已显示", #APP_ITEMS .. " 个应用入口")
end

-- 销毁首页 (页面切换框架接入时使用)
function homeUI_destroy()
    if loopTimer then
        sys.timerStop(loopTimer)
        loopTimer = nil
    end
    if toastTimer then
        sys.timerStop(toastTimer)
        toastTimer = nil
    end
    if bgRoot then
        pcall(bgRoot.destroy, bgRoot)
        bgRoot = nil
    end
    for i = #bgLayers, 1, -1 do
        pcall(bgLayers[i].destroy, bgLayers[i])
        bgLayers[i] = nil
    end
    homeClock, homeGreet, homeDate, homeWifiLabel = nil, nil, nil, nil
    toastBox, toastLabel = nil, nil
    lastDateStr, lastGreetStr, lastWifiStr = nil, nil, nil
    built = false
end
