--[[
ui_appmgr.lua -- 轻量应用生命周期管理 + 切换动画 + 共享 toast
(对标旧工程 APPREGIST 注册表 + startXXX/StopAPP 模式)

页面切换模型:
  airui 是单画布, 没有 lvgl 那样的多 screen 切换 —— "打开应用" =
  销毁首页组件 -> 调 app.start() 建应用页; "返回" = 调 app.stop() 毁
  应用页 -> 重建首页。全流程在 sys.taskInit 协程里串行执行, 避免在
  LVGL 事件回调里直接做重活。

切换动画 (实机开销优化版):
  遮罩全程【不透明】黑幕 —— LVGL 对全不透明图层走免 alpha 混合的
  快速路径, 避免每步整屏逐像素混合的重绘开销 (渐变遮罩在 1024x600
  上每步都是一次全屏混合, 实机开销过大)。动画期间只有飞行图标的
  小块区域在重绘:
  启动: 不透明黑幕立即盖住首页, 被点卡片的图标副本放大并飞向屏幕
        中心 (image set_pos + set_zoom, pivot 设在图标中心); 全黑下
        销毁首页/建应用页, 短暂停留后硬切揭出 (无渐变);
  返回: 黑幕盖住应用页, 切回首页后硬切揭开。
  动画期间 APPS.animating 置位, open/back 互斥。

用法:
  1) 应用页模块暴露 { name, start, stop } 并调用
     appmgr.register("<id>", M) 注册 (见 ui_settings.lua);
  2) 首页条目 cb 里调 appmgr.open(id, iconX, iconY, iconName) 拉起,
     图标坐标/文件名用于启动动画定位 (不传则退化为纯黑幕过渡);
  3) 应用页内的返回控件调 appmgr.back() 即可回首页;
  4) 同一时刻只允许一个应用在前台, 且动画期间忽略新的切换请求。

共享 toast:
  页面 (首页/应用页) start 时调 appmgr.toastInit() 创建隐藏胶囊,
  stop 时调 appmgr.toastDestroy() 销毁; 任意处 appmgr.toast("文本")
  显示 1.5s。LVGL msgbox 无法控字号, 故弃用自制。
--]]

APPS = { current = nil, mods = {}, animating = false }
appmgr = {}

local W, H = UI.W, UI.H

-- 动画参数 (实机优化: 遮罩全程【不透明】, LVGL 对全不透明图层走免
-- alpha 混合的快速路径, 避免每步整屏逐像素混合的重绘开销; 动画期间
-- 只有飞行图标的小块区域在变, 重绘范围小。代价是黑幕不再渐变,
-- 进出场为硬切。)
local OPEN_STEPS = 6          -- 图标飞行步数
local OPEN_STEP_MS = 35      -- 飞行步时长 -> 约 210ms
local SWITCH_HOLD_MS = 90    -- 全黑停留时间 (给页面构建/渲染留一拍)
local FLY_ICON = 56          -- 飞行图标边长 (与首页 ICON 一致)
local FLY_ZOOM_MAX = 3       -- 飞行终点放大倍数
local FLY_RISE = 20          -- 飞行终点相对屏幕中心的抬升

-- ==================== 应用注册与切换 ====================

-- 注册应用: id -> { name = 显示名, start = 建页, stop = 毁页 }
function appmgr.register(id, mod)
    APPS.mods[id] = mod
end

-- 不透明黑幕: 一次创建即全黑, 期间不再改透明度 (零混合开销)
local function veilCreate()
    return airui.container({
        x = 0, y = 0, w = W, h = H,
        color = 0x000000, color_opacity = 255,
    })
end

-- 拉起应用: 启动动画 -> 销毁首页 -> app.start() -> 揭幕
-- iconX/iconY: 被点卡片图标的屏幕坐标; iconName: 图标文件名 (/luadb/<name>.png)
function appmgr.open(id, iconX, iconY, iconName)
    if APPS.current or APPS.animating then
        log.warn("appmgr", "切换中, 忽略打开请求", APPS.current or "")
        return
    end
    local mod = APPS.mods[id]
    if not mod then
        log.warn("appmgr", "应用未注册", id)
        return
    end
    APPS.animating = true
    sys.taskInit(function()
        -- 1) 不透明黑幕立即盖住首页, 图标在其上放大飞向屏幕中心
        local veil = veilCreate()
        local fly = nil
        if iconX then
            fly = airui.image({
                x = iconX, y = iconY, w = FLY_ICON, h = FLY_ICON,
                src = "/luadb/" .. (iconName or id) .. ".png",
            })
            pcall(fly.set_pivot, fly, math.floor(FLY_ICON / 2), math.floor(FLY_ICON / 2))
        end
        local tx = math.floor((W - FLY_ICON) / 2)
        local ty = math.floor((H - FLY_ICON) / 2) - FLY_RISE
        for i = 1, OPEN_STEPS do
            local t = i / OPEN_STEPS
            if fly then
                pcall(fly.set_pos, fly,
                    math.floor(iconX + (tx - iconX) * t),
                    math.floor(iconY + (ty - iconY) * t))
                pcall(fly.set_zoom, fly, math.floor(256 * (1 + (FLY_ZOOM_MAX - 1) * t)))
            end
            sys.wait(OPEN_STEP_MS)
        end
        pcall(fly.destroy, fly)
        fly = nil

        -- 2) 全黑下切页。
        -- 注意 z-order: 新建的页面组件会叠在 veil 之上 (LVGL 后建者在顶,
        -- binding 无置顶接口), 所以切完页要再造一层不透明黑幕 veil2 盖顶;
        -- 两层都是全不透明, 切页过程无混合开销。
        if homeUI_destroy then
            homeUI_destroy()
        end
        APPS.current = id
        mod.start()
        local veil2 = veilCreate()
        pcall(veil.destroy, veil)

        -- 3) 硬切揭幕 (无渐变, 无混合开销)
        sys.wait(SWITCH_HOLD_MS)
        pcall(veil2.destroy, veil2)
        APPS.animating = false
        log.info("appmgr", "打开应用", id, mod.name or "")
    end)
end

-- 返回首页: 黑幕盖住应用页 -> app.stop() -> 重建首页 -> 硬切揭幕
function appmgr.back()
    if not APPS.current or APPS.animating then
        return
    end
    local id = APPS.current
    local mod = APPS.mods[id]
    APPS.animating = true
    sys.taskInit(function()
        local veil = veilCreate()
        sys.wait(SWITCH_HOLD_MS)
        if mod and mod.stop then
            mod.stop()
        end
        APPS.current = nil
        if homeUI_show then
            homeUI_show()
        end
        -- 同 open: 重建的首页组件在 veil 之上, 再造一层黑幕盖顶
        local veil2 = veilCreate()
        pcall(veil.destroy, veil)
        sys.wait(SWITCH_HOLD_MS)
        pcall(veil2.destroy, veil2)
        APPS.animating = false
        log.info("appmgr", "返回首页", id)
    end)
end

-- ==================== 共享 toast ====================

local TOAST_W, TOAST_H = 400, 52
local toastBox, toastLabel, toastTimer

-- 创建隐藏的 toast 胶囊 (须在当前页面组件建完之后调用, 保证置顶)
function appmgr.toastInit()
    if toastBox then
        return
    end
    toastBox = airui.container({
        x = math.floor((UI.W - TOAST_W) / 2), y = UI.H - 120,
        w = TOAST_W, h = TOAST_H,
        color = 0x1C2530, color_opacity = 242,
        radius = math.floor(TOAST_H / 2),
    })
    toastLabel = airui.label({
        parent = toastBox,
        x = 0, y = math.floor((TOAST_H - 26) / 2), -- 16 号字 label 高 1.6 倍
        w = TOAST_W, h = 26,
        text = "",
        font_size = 16,
        color = 0xFFFFFF,
        align = airui.TEXT_ALIGN_CENTER,
    })
    pcall(toastBox.hide, toastBox)
end

-- 显示 toast, 1.5s 后自动隐藏 (重复调用会顺延)
function appmgr.toast(text)
    if not toastBox then
        log.info("toast", tostring(text or ""))
        return
    end
    pcall(toastLabel.set_text, toastLabel, tostring(text or ""))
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

-- 销毁 toast (页面销毁时调用)
function appmgr.toastDestroy()
    if toastTimer then
        sys.timerStop(toastTimer)
        toastTimer = nil
    end
    if toastBox then
        pcall(toastBox.destroy, toastBox)
        toastBox = nil
        toastLabel = nil
    end
end
