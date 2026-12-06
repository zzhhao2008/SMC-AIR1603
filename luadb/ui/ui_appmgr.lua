--[[
ui_appmgr.lua -- 轻量应用生命周期管理 + 切换动画 + 共享 toast
(对标旧工程 APPREGIST 注册表 + startXXX/StopAPP 模式)

页面切换模型:
  airui 是单画布, 没有 lvgl 那样的多 screen 切换 —— "打开应用" =
  销毁首页组件 -> 调 app.start() 建应用页; "返回" = 调 app.stop() 毁
  应用页 -> 重建首页。全流程在 sys.taskInit 协程里串行执行, 避免在
  LVGL 事件回调里直接做重活。

切换动画 (安卓 14 应用启动观感):
  启动: 黑幕渐显的同时, 被点卡片的图标副本放大并飞向屏幕中心
        (image set_pos + set_zoom, pivot 设在图标中心), 图标就位后
        在全黑状态下销毁首页/建应用页, 再黑幕渐隐揭出新页面;
  返回: 黑幕快速压暗盖住应用页, 切回首页后揭开。
  全程约 0.5s, 每步都是 set_color/set_pos/set_zoom 单属性更新,
  不重建对象。动画期间 APPS.animating 置位, open/back 互斥。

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

-- 动画参数 (步进式单属性更新, 无对象重建, 模拟器/真机通用)
local VEIL_OPA = 235          -- 黑幕最终透明度 (留一丝透气感)
local OPEN_STEPS = 7          -- 启动动画步数
local OPEN_STEP_MS = 35       -- 启动动画步时长 -> 进场约 245ms
local OUT_STEPS = 7           -- 揭幕步数
local OUT_STEP_MS = 30        -- 揭幕约 210ms
local BACK_IN_MS = 25         -- 返回压暗步时长
local FLY_ICON = 56           -- 飞行图标边长 (与首页 ICON 一致)
local FLY_ZOOM_MAX = 3        -- 飞行终点放大倍数
local FLY_RISE = 20           -- 飞行终点相对屏幕中心的抬升

-- ==================== 应用注册与切换 ====================

-- 注册应用: id -> { name = 显示名, start = 建页, stop = 毁页 }
function appmgr.register(id, mod)
    APPS.mods[id] = mod
end

-- 黑幕工具
local function veilCreate()
    return airui.container({
        x = 0, y = 0, w = W, h = H,
        color = 0x000000, color_opacity = 0,
    })
end

local function veilSet(veil, opa)
    pcall(veil.set_color, veil, 0x000000, opa)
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
        -- 1) 黑幕渐显 + 图标放大飞向屏幕中心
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
            veilSet(veil, math.floor(VEIL_OPA * t))
            if fly then
                pcall(fly.set_pos, fly,
                    math.floor(iconX + (tx - iconX) * t),
                    math.floor(iconY + (ty - iconY) * t))
                pcall(fly.set_zoom, fly, math.floor(256 * (1 + (FLY_ZOOM_MAX - 1) * t)))
            end
            sys.wait(OPEN_STEP_MS)
        end
        pcall(fly.set_opacity, fly, 0)
        pcall(fly.destroy, fly)
        fly = nil

        -- 2) 全黑状态下切页。
        -- 注意 z-order: 新建的页面组件会叠在 veil 之上 (LVGL 后建者在顶,
        -- binding 无置顶接口), 所以切完页要立刻再造一层全黑 veil2 盖顶;
        -- 期间不让出协程, LVGL 不渲染, 不会闪出新页面。
        if homeUI_destroy then
            homeUI_destroy()
        end
        APPS.current = id
        mod.start()
        local veil2 = airui.container({
            x = 0, y = 0, w = W, h = H,
            color = 0x000000, color_opacity = VEIL_OPA,
        })
        sys.wait(1) -- 让出一帧, 黑幕与新页面一起上屏
        pcall(veil.destroy, veil)

        -- 3) 黑幕渐隐, 揭出新页面
        for i = OUT_STEPS, 1, -1 do
            veilSet(veil2, math.floor(VEIL_OPA * i / OUT_STEPS))
            sys.wait(OUT_STEP_MS)
        end
        pcall(veil2.destroy, veil2)
        APPS.animating = false
        log.info("appmgr", "打开应用", id, mod.name or "")
    end)
end

-- 返回首页: 压暗 -> app.stop() -> 重建首页 -> 揭幕
function appmgr.back()
    if not APPS.current or APPS.animating then
        return
    end
    local id = APPS.current
    local mod = APPS.mods[id]
    APPS.animating = true
    sys.taskInit(function()
        local veil = veilCreate()
        for i = 1, OPEN_STEPS do
            veilSet(veil, math.floor(VEIL_OPA * i / OPEN_STEPS))
            sys.wait(BACK_IN_MS)
        end
        if mod and mod.stop then
            mod.stop()
        end
        APPS.current = nil
        if homeUI_show then
            homeUI_show()
        end
        -- 同 open: 重建的首页组件在 veil 之上, 需再造全黑 veil2 盖顶再揭
        local veil2 = airui.container({
            x = 0, y = 0, w = W, h = H,
            color = 0x000000, color_opacity = VEIL_OPA,
        })
        sys.wait(1)
        pcall(veil.destroy, veil)
        for i = OUT_STEPS, 1, -1 do
            veilSet(veil2, math.floor(VEIL_OPA * i / OUT_STEPS))
            sys.wait(OUT_STEP_MS)
        end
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
