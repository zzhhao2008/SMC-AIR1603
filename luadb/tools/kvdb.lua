kvdb = {}

function kvdb.init()
    if not fskv.init() then
        log.error("kvdb", "init failed")
        return
    end
    festivals = kvdb.get("festivals") or {}
    schedule = kvdb.get("schedule") or {}
    sysConfig = kvdb.get("sysConfig") or defaultSysConfig
    STATUS.UID = sysConfig.uid or 0
end

function kvdb.get(key)
    return fskv.get(key)
end

function kvdb.set(key, value)
    return fskv.set(key, value)
end

function kvdb.del(key)
    return fskv.del(key)
end

function kvdb.clear()
    return fskv.clear()
end