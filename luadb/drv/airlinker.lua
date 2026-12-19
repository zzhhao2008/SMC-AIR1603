--[[
Airlink 驱动库
@module  airlinker
@summary Air1603 主机通过 AirLink(UART) 控制 WiFi 从机（6205），对外提供 WiFi 开关与联网操作
@version 2.0
@date    2026.12.19
@board   Air8607A（主控 Air1603）+ AirLinker WiFi 从机（UART1，2M 波特率）

=== 初始化路径（参考 air8607 factory 工程验证过的做法，勿改回手调 airlink.setup）===

AirLink 链路不直接调 airlink.init/start/setup，而是交给 exnetif 统一管理：

    exnetif.set_priority_order({
        {
            airlink_wifi = {
                airlink_type    = airlink.MODE_UART,
                airlink_uart_id = CONF.airlink.uart,
                airlink_uart_baud = CONF.airlink.baud,
                ssid = "luatos", password = "", -- 占位条目：完成 6205 WLAN 硬件初始化
            }
        }
    })

exnetif 内部执行 airlink.init()/start() 并完成 6205 的 WLAN 硬件初始化（占位 SSID
也会正确发送 0x201，连接失败不影响后续 scan/connect）；链路就绪判定轮询全局
airlink.ready()。set_priority_order 每次开机只允许调用一次，重复调用会被拒绝，
且会占用以太网/4G 等其他网络的优先级名额。

链路就绪后，wlan.connect/disconnect/scan 指令经 airlink 0x201/0x202/0x205
透传给从机执行（运行期切换热点只动链路层：wlan.disconnect → 等 500ms →
wlan.connect，不重建优先级表）。

对外接口（均为全局函数风格，与 hw.* 一致）：
  airlinker.init(timeout)                    初始化 AirLink 并等待链路就绪（需在 sys.taskInit 内调用）
  airlinker.wlanOpen()                       开启 WiFi（恢复可连接状态）
  airlinker.wlanClose()                      关闭 WiFi（断开 STA 并标记禁用）
  airlinker.connect(ssid, password, timeout) 连接到指定 AP，阻塞等待获取 IP
  airlinker.disconnect()                     断开当前 AP
  airlinker.isReady()                        AirLink 链路是否就绪
  airlinker.isConnected()                    WiFi 是否已连上 AP 且获取 IP
  airlinker.scan()                           发起 WiFi 扫描（异步）
  airlinker.getScanResult()                  获取最近一次扫描结果

状态上报：SYS_STA.WIFI_STATUS/WIFI_SSID/WIFI_IP/WIFI_RSSI/WIFI_MAC，
事件广播：EVENTS.WLAN_CONNECTED / WLAN_DISCONNECTED / WLAN_CONNECT_FAILED，
扫描结果完成后广播 EVENTS.WLAN_SCAN_DONE（订阅后用 getScanResult() 取结果）。
]]
airlinker = {}

require "conf"
require "status"
local exnetif = require "exnetif"

local TAG = "airlink"

local C = CONF.airlink
local READY_TIMEOUT = C.ready_timeout or 10000     -- 链路就绪超时 ms
local CONNECT_TIMEOUT = C.connect_timeout or 30000 -- WiFi 连接超时 ms
local ADAPTER = socket.LWIP_STA                    -- airlink WiFi 固定落在 STA 网卡

local linkInited = false      -- exnetif 已接管且 airlink.ready() 为 true
local priorityApplied = false -- set_priority_order 每次开机仅一次
local wifiOn = false          -- WiFi 是否处于开启状态
local connecting = false
local scanStabilized = false  -- airlink 就绪后 2s 稳定期是否已等待

local scanResults = {}

-- ==================== 内部工具 ====================

-- AirLink 链路是否就绪（全局 airlink.ready()，与 factory 工程一致）
local function linkReady()
    if airlink == nil or airlink.ready == nil then
        return false
    end
    local ok, r = pcall(airlink.ready)
    return ok and (r and true or false)
end

local function setStatus(st)
    SYS_STA.WIFI_STATUS = st
end

local function publish(event, ...)
    if event then
        sys.publish(event, ...)
    end
end

-- ==================== 初始化 ====================

-- 初始化 AirLink：交给 exnetif 统一拉起链路，并阻塞等待 airlink.ready()
-- 必须在 sys.taskInit 协程内调用（内部使用 sys.wait）
-- @number timeout 链路就绪超时毫秒，默认 CONF.airlink.ready_timeout
-- @return bool 是否就绪
function airlinker.init(timeout)
    if linkInited then
        return true
    end

    if airlink == nil or airlink.MODE_UART == nil then
        log.error(TAG, "固件缺少 airlink 库，无法初始化")
        return false
    end
    if priorityApplied then
        log.error(TAG, "exnetif 优先级已占用，链路未就绪，重启后才能重试")
        return false
    end

    -- 占位条目：完成 6205 WLAN 硬件初始化（与 factory 工程一致，
    -- 连接占位 SSID 失败不影响后续 scan/connect）
    local entry = {
        airlink_wifi = {
            airlink_type = airlink.MODE_UART,
            airlink_uart_id = C.uart,
            airlink_uart_baud = C.baud,
            ssid = C.placeholder_ssid or "luatos",
            password = ""
        }
    }

    local ok = pcall(exnetif.set_priority_order, { entry })
    if not ok then
        log.error(TAG, "exnetif.set_priority_order 调用失败")
        return false
    end
    priorityApplied = true
    log.info(TAG, "exnetif 已接管 AirLink", "UART" .. C.uart, C.baud)

    -- 轮询等待链路就绪
    timeout = timeout or READY_TIMEOUT
    local elapsed = 0
    while not linkReady() do
        if elapsed >= timeout then
            log.error(TAG, "AirLink 链路就绪超时", timeout .. "ms")
            return false
        end
        sys.wait(200)
        elapsed = elapsed + 200
    end

    linkInited = true
    setStatus(CONSTS.WIFI_DISCONNECTED)
    log.info(TAG, "AirLink 链路就绪")
    return true
end

-- ==================== WiFi 开关 ====================

-- 开启 WiFi：WLAN 硬件已由 exnetif 初始化，这里只恢复可连接状态
-- @return bool 是否成功
function airlinker.wlanOpen()
    if not linkInited then
        log.error(TAG, "AirLink 未初始化，请先调用 airlinker.init()")
        return false
    end
    if not wifiOn then
        wifiOn = true
        log.info(TAG, "WiFi 已开启")
    end
    setStatus(CONSTS.WIFI_DISCONNECTED)
    return true
end

-- 关闭 WiFi：断开 STA 并标记禁用
-- 注：airlink 无独立 stop 接口，关闭即断开连接；重新开启需重启设备才能重建链路
-- @return bool 是否成功
function airlinker.wlanClose()
    airlinker.disconnect()
    wifiOn = false
    setStatus(CONSTS.WIFI_DISABLED)
    SYS_STA.WIFI_SSID = ""
    SYS_STA.WIFI_IP = ""
    log.info(TAG, "WiFi 已关闭")
    return true
end

-- ==================== STA 连接 ====================

-- 连接到指定 AP，阻塞等待获取 IP
-- 运行期切换热点只动链路层（与 factory 工程一致）：
--   wlan.disconnect → 等 500ms → wlan.connect（自动重连强制开启）
-- 必须在 sys.taskInit 协程内调用
-- @string ssid     AP 名称
-- @string password 密码，开放网络传 "" 或 nil
-- @number timeout  超时毫秒，默认 CONF.airlink.connect_timeout
-- @return bool 是否连接成功并获取到 IP
function airlinker.connect(ssid, password, timeout)
    if not linkInited then
        if not airlinker.init() then
            return false
        end
    end
    if connecting then
        log.warn(TAG, "已有连接流程进行中")
        return false
    end

    ssid = ssid or ""
    password = password or ""
    if ssid == "" then
        log.error(TAG, "connect 缺少 ssid")
        return false
    end

    timeout = timeout or CONNECT_TIMEOUT
    connecting = true
    setStatus(CONSTS.WIFI_CONNECTING)
    SYS_STA.WIFI_SSID = ssid
    log.info(TAG, "开始连接 WiFi", ssid)

    wlan.disconnect()
    sys.wait(500)
    local ok = wlan.connect(ssid, password, 1)
    if not ok then
        connecting = false
        setStatus(CONSTS.WIFI_CONNECT_FAILED)
        publish(EVENTS.WLAN_CONNECT_FAILED, ssid)
        log.error(TAG, "发起连接失败", ssid)
        return false
    end

    -- 等待关联 AP 并获取 IP（wlan.ready 为 true 表示已连上且拿到 IP）
    local elapsed = 0
    while not wlan.ready() do
        if elapsed >= timeout then
            connecting = false
            setStatus(CONSTS.WIFI_CONNECT_TIMEOUT)
            publish(EVENTS.WLAN_CONNECT_FAILED, ssid)
            log.error(TAG, "连接超时", ssid, timeout .. "ms")
            return false
        end
        sys.wait(200)
        elapsed = elapsed + 200
    end

    connecting = false
    local ip = wlan.getIP()
    SYS_STA.WIFI_IP = ip or ""
    SYS_STA.WIFI_MAC = wlan.getMac() or ""
    local info = wlan.getInfo()
    if info then
        SYS_STA.WIFI_RSSI = info.rssi or 0
    end
    setStatus(CONSTS.WIFI_CONNECTED)
    publish(EVENTS.WLAN_CONNECTED, ssid, ip)
    log.info(TAG, "WiFi 已连接", ssid, ip, "rssi", SYS_STA.WIFI_RSSI)
    return true
end

-- 断开当前 AP
-- @return bool 是否成功
function airlinker.disconnect()
    if wifiOn or linkInited then
        pcall(wlan.disconnect)
    end
    connecting = false
    if SYS_STA.WIFI_STATUS ~= CONSTS.WIFI_DISABLED then
        setStatus(CONSTS.WIFI_DISCONNECTED)
    end
    SYS_STA.WIFI_IP = ""
    publish(EVENTS.WLAN_DISCONNECTED)
    log.info(TAG, "WiFi 已断开")
    return true
end

-- ==================== 状态与扫描 ====================

-- AirLink 链路是否就绪
function airlinker.isReady()
    return linkInited and linkReady()
end

-- WiFi 是否已连上 AP 且获取 IP
function airlinker.isConnected()
    return linkInited and wifiOn and wlan.ready()
end

-- 发起 WiFi 扫描（异步，立即返回）
-- airlink 就绪后先给从机 2s 缓冲稳定期再扫（与 factory 工程/demo 一致）
-- 扫描完成后广播 EVENTS.WLAN_SCAN_DONE，届时用 airlinker.getScanResult() 取结果
-- @return bool 是否成功发起
function airlinker.scan()
    if not linkInited then
        log.error(TAG, "AirLink 未初始化，无法扫描")
        return false
    end
    sys.taskInit(function()
        if not scanStabilized and linkReady() then
            sys.wait(2000)
            scanStabilized = true
        end
        wlan.scan()
    end)
    return true
end

-- 获取最近一次扫描结果（table 数组，元素含 ssid/rssi/bssid）
function airlinker.getScanResult()
    return scanResults
end

-- ==================== 事件监听（require 时全局注册一次） ====================

-- 扫描完成：只缓存结果，不转发同名事件（避免订阅者收到后再次 publish 造成回环）
sys.subscribe("WLAN_SCAN_DONE", function()
    scanResults = wlan.scanResult() or {}
    log.info(TAG, "扫描完成", #scanResults .. " 个热点")
end)

-- 从机 STA 事件：跟踪意外掉线
sys.subscribe("WLAN_STA_INC", function(evt, data)
    log.info(TAG, "STA 事件", evt, data)
    if evt == "DISCONNECTED" and SYS_STA.WIFI_STATUS == CONSTS.WIFI_CONNECTED then
        setStatus(CONSTS.WIFI_DISCONNECTED)
        SYS_STA.WIFI_IP = ""
        publish(EVENTS.WLAN_DISCONNECTED, data)
    end
end)

-- STA 网卡 IP 事件：同步 IP 到状态表
sys.subscribe("IP_READY", function(ip, adapter)
    if adapter == ADAPTER then
        SYS_STA.WIFI_IP = ip or SYS_STA.WIFI_IP
    end
end)
sys.subscribe("IP_LOSE", function(adapter)
    if adapter == ADAPTER then
        SYS_STA.WIFI_IP = ""
    end
end)

return airlinker
