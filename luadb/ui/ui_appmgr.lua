--[[
ui_appmgr.lua -- 轻量应用生命周期管理 + 共享 toast
(对标旧工程 APPREGIST 注册表 + startXXX/StopAPP 模式)

页面切换模型:
  airui 是单画布, 没有 lvgl 那样的多 screen 切换 —— "打开应用" =
  销毁首页组件 -> 调 app.start() 建应用页; "返回" = 调 app.stop() 毁
  应用页 -> 重建首页。全流程在 sys.taskInit 协程里串行执行, 避免在
  LVGL 事件回调里直接做重活。

用法:
  1) 应用页模块暴露 { start = ..., stop = ... } 并调用
     appmgr.register("<id>", M) 注册 (见 ui_settings.lua);
  2) 首页条目 cb 里调 appmgr.open("<id>") 拉起;
  3) 应用页内的返回控件调 appmgr.back() 即可回首页;
  4) 同一时刻只允许一个应用在前台 (open 有互斥保护)。

共享 toast:
  页面 (首页/应用页) start 时调 appmgr.toastInit() 创建隐藏胶囊,
  stop 时调 appmgr.toastDestroy() 销毁; 任意处 appmgr.toast("文本")
  显示 1.5s。LVGL msgbox 无法控字号, 故弃用自制。
--]]

APPS = { current = nil, mods = {} }
appmgr = {}

-- ==================== 应用注册与切换 ====================

-- 注册应用: id -> { name = 显示名, start = 建页, stop = 毁页 }
function appmgr.register(id, mod)
    APPS.mods[id] = mod
end

-- 拉起应用: 销毁首页 -> app.start()
function appmgr.open(id)
    if APPS.current then
        log.warn("appmgr", "已有应用在前台, 忽略", APPS.current)
        return
    end
    local mod = APPS.mods[id]
    if not mod then
        log.warn("appmgr", "应用未注册", id)
        return
    end
    sys.taskInit(function()
        if homeUI_destroy then
            homeUI_destroy()
        end
        APPS.current = id
        mod.start()
        log.info("appmgr", "打开应用", id, mod.name or "")
    end)
end

-- 返回首页: app.stop() -> 重建首页
function appmgr.back()
    local id = APPS.current
    if not id then
        return
    end
    local mod = APPS.mods[id]
    sys.taskInit(function()
        if mod and mod.stop then
            mod.stop()
        end
        APPS.current = nil
        if homeUI_show then
            homeUI_show()
        end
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
