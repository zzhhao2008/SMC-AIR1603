--[[
Airlink 驱动库
@module  airlinker
@summary Air1603 主机通过 AirLink(UART) 控制 WiFi 从机，对外提供 WiFi 开关与联网操作
@version 1.0
@date    2026.12.06
@board   Air8607A（主控 Air1603）+ AirLinker WiFi 从机（UART1，2M 波特率）

工作链路（官方文档 docs.openluat.com/osapi/core/airlink）：
  1. airlink.setup(id, conf)  创建 AirLink 实例（实例模式，Air1603 固件已开启
     LUAT_USE_AIRLINK_INSTANCE），mode=MODE_UART，uart_id/baudrate 取自 CONF.airlink；
  2. airlink.status(id).ready 为 true 表示链路握手完成；
  3. 之后调用 wlan.init / wlan.connect 等接口，wlan 指令由 AirLink 透传给从机执行
     （0x200 wlan_init / 0x201 wlan_sta_connect / 0x202 wlan_sta_disconnect ...）。

对外接口（均为全局函数风格，与 hw.* 一致）：
  airlinker.init(timeout)                    初始化 AirLink 并等待链路就绪（需在 sys.taskInit 内调用）
  airlinker.wlanOpen()                       开启 WiFi（初始化从机 WiFi 模块）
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

local TAG = "airlink"

local C = CONF.airlink
local AID = C.id or 0                          -- airlink 实例编号
local READY_TIMEOUT = C.ready_timeout or 10000 -- 链路就绪超时 ms
local CONNECT_TIMEOUT = C.connect_timeout or 30000 -- WiFi 连接超时 ms

local linkInited = false  -- AirLink 实例是否已创建且就绪
local wlanInited = false  -- 从机 WiFi 模块是否已初始化
local connecting = false

local scanResults = {}

-- ==================== 内部工具 ====================

-- AirLink 链路是否就绪（兼容旧固件：无 airlink.status 时回退 airlink.ready()）
local function linkReady()
    if airlink.status then
        local st = airlink.status(AID)
        return st ~= nil and st.ready == true
    end
    if airlink.ready then
        return airlink.ready()
    end
    return false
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

-- 初始化 AirLink 实例并等待链路就绪
-- 必须在 sys.taskInit 协程内调用（内部使用 sys.wait）
-- @number timeout 链路就绪超时毫秒，默认 CONF.airlink.ready_timeout
-- @return bool 是否就绪
function airlinker.init(timeout)
    if linkInited then
        return true
    end

    local ok, rc
    if airlink.setup then
        -- 实例模式（推荐，Air1603 固件已开启）
        local conf = {
            drv = C.drv or "air6205",
            mode = airlink.MODE_UART,
            uart_id = C.uart,
            baudrate = C.baud
        }
        if C.sta_adapter then
            conf.sta_adapter = C.sta_adapter
        end
        ok, rc = airlink.setup(AID, conf)
        if not ok then
            log.error(TAG, "AirLink 实例创建失败", rc)
            return false
        end
        log.info(TAG, "AirLink 实例已创建", AID, C.drv or "air6205", "UART" .. C.uart, C.baud)
    else
        -- 旧固件流程：init + config + start
        airlink.init()
        if airlink.config and airlink.CONF_UART_ID then
            airlink.config(airlink.CONF_UART_ID, C.uart)
        end
        airlink.start(airlink.MODE_UART)
        log.info(TAG, "AirLink 已启动（旧流程）", "UART" .. C.uart)
    end

    -- 等待链路握手完成
    timeout = timeout or READY_TIMEOUT
    local elapsed = 0
    while not linkReady() do
        if elapsed >= timeout then
            log.error(TAG, "AirLink 链路就绪超时", timeout .. "ms")
            return false
        end
        sys.wait(100)
        elapsed = elapsed + 100
    end

    linkInited = true
    log.info(TAG, "AirLink 链路就绪")
    return true
end

-- ==================== WiFi 开关 ====================

-- 开启 WiFi：初始化从机 WiFi 模块（wlan 指令透传给从机执行）
-- @return bool 是否成功
function airlinker.wlanOpen()
    if not linkInited then
        log.error(TAG, "AirLink 未初始化，请先调用 airlinker.init()")
        return false
    end
    if not linkReady() then
        log.error(TAG, "AirLink 链路未就绪，无法开启 WiFi")
        return false
    end
    if not wlanInited then
        if not wlan.init() then
            log.error(TAG, "WiFi 初始化失败")
            return false
        end
        wlanInited = true
        log.info(TAG, "WiFi 已开启")
    end
    setStatus(CONSTS.WIFI_DISCONNECTED)
    return true
end

-- 关闭 WiFi：断开 STA 并标记禁用
-- 注：wlan 库无独立 close 接口，关闭即断开连接；如需对从机断电省电，可后续扩展 airlink.power
-- @return bool 是否成功
function airlinker.wlanClose()
    airlinker.disconnect()
    wlanInited = false
    setStatus(CONSTS.WIFI_DISABLED)
    SYS_STA.WIFI_SSID = ""
    SYS_STA.WIFI_IP = ""
    log.info(TAG, "WiFi 已关闭")
    return true
end

-- ==================== STA 连接 ====================

-- 连接到指定 AP，阻塞等待获取 IP
-- 必须在 sys.taskInit 协程内调用
-- @string ssid    AP 名称
-- @string password 密码，开放网络传 "" 或 nil
-- @number timeout 超时毫秒，默认 CONF.airlink.connect_timeout
-- @return bool 是否连接成功并获取到 IP
function airlinker.connect(ssid, password, timeout)
    if not wlanInited then
        if not airlinker.wlanOpen() then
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

    local ok = wlan.connect(ssid, password)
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
    if wlanInited then
        wlan.disconnect()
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
    return wlanInited and wlan.ready()
end

-- 发起 WiFi 扫描（异步，立即返回）
-- 扫描完成后广播 EVENTS.WLAN_SCAN_DONE，届时用 airlinker.getScanResult() 取结果
-- @return bool 是否成功发起
function airlinker.scan()
    if not wlanInited then
        log.error(TAG, "WiFi 未开启，无法扫描")
        return false
    end
    wlan.scan()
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

return airlinker
