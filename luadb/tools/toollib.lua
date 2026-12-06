--[[
工具库
]]

-- 工具函数：补零为<len>位字符串
-- @param n 数字
function padString(n,len)
    n = tonumber(n) or 0
    len = tonumber(len) or 2
    return string.format("%0"..len.."d", n)
end

-- 为文本添加颜色标签
-- @param str 文本内容
-- @param color 颜色值
function colorText(str, color)
    if color == nil then
        color = "000000"
    end
    if str == nil then
        log.warn("colorText", "EmptyStrIn!")
        str = ""
    end
    return "#" .. color .. " " .. str .. "#"
end

-- 检查值是否在列表中
-- @param value 要检查的值
-- @param list 列表
function isValueInList(value, list)
    for i, v in ipairs(list) do
        if v == value then
            return true
        end
    end
end

-- 将唯一值合并到列表中
-- @param listReceiver 接收列表
-- @param listTransmitter 发送列表
function listMergeUnique(listReceiver, listTransmitter)
    for i, value in ipairs(listTransmitter) do
        if not isValueInList(value, listReceiver) then
            table.insert(listReceiver, value)
        end
    end
end

-- 获取字符串的md5值（小写）
function md5l(s)
    return string.lower(crypto.md5(s))
end

--数值映射
-- @param raw 原始值
-- @param a 原始值最小值
-- @param b 原始值最大值
-- @param c 目标值最小值
-- @param d 目标值最大值
function mapNumber(raw,a,b,c,d)
    return c + (raw - a) * (d - c) / (b - a)
end

-- 数值范围界定
function limitNumber(raw,min,max)
    if raw < min then
        return min
    elseif raw > max then
        return max
    else
        return raw
    end
end