--[[
ui_home.lua -- 首页 (参考旧项目 ui_m.lua 布局, 现代深色主题, 适配 1024x600 airui)

结构:
  背景:    优先加载壁纸图 (bg_home.jpg/png), 缺失时降级为单 shape 绘制的
           16 段垂直渐变 (深蓝 -> 近黑), 无资源依赖;
  顶部:    左侧大号时钟 (hero) + 问候语/日期, 右侧 WiFi 与版本"胶囊"状态条;
  下方:    4 列半透明毛玻璃卡片网格, 白字 + 彩色代表字色块 + 右侧箭头。

要点:
  * 条目在 APP_ITEMS 里按 { name, tag, color, cb } 描述, 与旧工程 menueitems
    同构: 业务页面就绪后给 cb 填回调即可, 增删条目只改表, 布局自动重排;
    未填 cb 的条目点击弹"功能开发中"提示 (msgbox 缺失时退化为日志);
  * 控件一次性构建常驻; 每秒只刷新时钟文本, 日期/问候/WiFi 仅在内容
    变化时 set_text, 避免每秒重复重绘同一内容;
  * 毛玻璃卡片 = 白底 + 低透明度 (style.bg_opa), 叠在壁纸/渐变上;
    固件不支持透明度时卡片会显示为实心白, 不影响功能;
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
    TEXT_SUB  = 0x9FB0C8, -- 次要文字 (日期/箭头)
    CHIP_TEXT = 0xD7E1F0, -- 胶囊内文字
    CARD_BG   = 0xFFFFFF, -- 卡片底色 (低透明度)
    CARD_OPA  = 30,       -- 卡片透明度 0-255 (毛玻璃效果)
    CARD_DOWN_OPA = 56,   -- 按下态透明度 (变亮反馈)
    CHIP_OPA  = 36,       -- 状态胶囊透明度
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
local BADGE = 44      -- 代表字色块边长
local CHIP_H = 38     -- 状态胶囊高度

-- hzfont 行高估算: label 只做水平对齐, 垂直居中一律靠 y 手动摆放
local function lineHeight(fs)
    return math.floor(fs * 1.35)
end

-- 应用条目: name 显示名 / tag 色块代表字 / color 色块颜色 / cb 点击回调
-- 条目与颜色沿自旧工程 menueitems; cb 待业务页面就绪后填入
local APP_ITEMS = {
    { name = "词典",       tag = "词", color = 0x3D7BF7 },
    { name = "函数图像",   tag = "函", color = 0x1F9E92 },
    { name = "科学计算器", tag = "算", color = 0x5B57C9 },
    { name = "知识点手册", tag = "知", color = 0xCE7E12 },
    { name = "元素周期表", tag = "元", color = 0x8B5CF6 },
    { name = "番茄钟",     tag = "茄", color = 0xE25A4C },
    { name = "日历",       tag = "历", color = 0xDD5C56 },
    { name = "天气",       tag = "天", color = 0x2E9BE0 },
    { name = "媒体",       tag = "媒", color = 0xD2588C },
    { name = "系统更新",   tag = "升", color = 0x2FA268 },
    { name = "系统设置",   tag = "设", color = 0x7C8CA6 },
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
local bgLayers = {}       -- 背景层 (壁纸图或渐变 shape, 与 bgRoot 平级)
local loopTimer = nil
local homeClock, homeGreet, homeDate, homeWifiLabel
local lastDateStr, lastGreetStr, lastWifiStr

-- ====================================================================
-- 点击提示: 业务未就绪的条目弹"功能开发中"
-- ====================================================================

local function toast(name)
    -- msgbox 在部分固件版本上可能缺失, pcall 兜底退化为日志
    local ok = pcall(airui.msgbox, {
        text = name .. " · 功能开发中",
        timeout = 1200,
    })
    if not ok then
        log.info("home", "功能开发中", name)
    end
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
-- 单张卡片: 半透明白底圆角 + 左侧彩色代表字 + 白字名称 + 右侧箭头
-- 按钮做卡片底 (自带按下变亮), 色块/文字作为子控件叠加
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

    -- 左侧色块底 + 代表字 (白字, 与旧工程一致)
    local by = math.floor((h - BADGE) / 2)
    airui.container({
        parent = card,
        x = 14, y = by,
        w = BADGE, h = BADGE,
        color = item.color or 0x3D7BF7,
        radius = 12,
    })
    airui.label({
        parent = card,
        x = 14, y = by + math.floor((BADGE - lineHeight(20)) / 2),
        w = BADGE, h = lineHeight(20),
        text = item.tag or "",
        font_size = 20,
        color = 0xFFFFFF,
        align = airui.TEXT_ALIGN_CENTER,
    })

    -- 名称 (白字)
    airui.label({
        parent = card,
        x = 14 + BADGE + 12, y = math.floor((h - lineHeight(20)) / 2),
        w = w - (14 + BADGE + 12) - 30, h = lineHeight(20),
        text = item.name or "",
        font_size = 20,
        color = COLORS.TEXT_MAIN,
    })

    -- 右侧箭头 (纯装饰)
    airui.label({
        parent = card,
        x = w - 28, y = math.floor((h - lineHeight(16)) / 2),
        w = 16, h = lineHeight(16),
        text = ">",
        font_size = 16,
        color = COLORS.TEXT_SUB,
        align = airui.TEXT_ALIGN_CENTER,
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
        x = MX, y = 18, w = 300, h = 66,
        text = "00:00:00",
        font_size = 48,
        color = COLORS.TEXT_MAIN,
    })
    -- 问候语 + 日期 (时钟右侧)
    homeGreet = airui.label({
        parent = bgRoot,
        x = MX + 312, y = 30, w = 240, h = lineHeight(20),
        text = "",
        font_size = 20,
        color = COLORS.TEXT_SOFT,
    })
    homeDate = airui.label({
        parent = bgRoot,
        x = MX + 312, y = 62, w = 340, h = lineHeight(16),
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
    if bgRoot then
        pcall(bgRoot.destroy, bgRoot)
        bgRoot = nil
    end
    for i = #bgLayers, 1, -1 do
        pcall(bgLayers[i].destroy, bgLayers[i])
        bgLayers[i] = nil
    end
    homeClock, homeGreet, homeDate, homeWifiLabel = nil, nil, nil, nil
    lastDateStr, lastGreetStr, lastWifiStr = nil, nil, nil
    built = false
end
