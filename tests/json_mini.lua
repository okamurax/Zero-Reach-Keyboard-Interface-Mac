-- 検査用の小さな JSON (RFC 8259)。偽 hs.json.decode と、検査側で中身を組み立てる encode に使う。
-- decode は厳格: 読めない物・末尾のゴミは例外 (本物の hs.json.decode も読めなければ例外)。
-- null は nil として扱う (表の中では項目が無いのと同じ)。数の精度や \u のサロゲートは厳密には真似ない。
local J = {}

local function decodeError(s, i, what)
    error(string.format("json: %s at %d", what, i), 0)
end

local function skip(s, i)
    local _, e = s:find("^[ \t\r\n]*", i)
    return e + 1
end

local parseValue

local function utf8char(cp)
    return utf8.char(cp)
end

local function parseString(s, i)
    -- s:sub(i, i) == '"'
    local out, j = {}, i + 1
    while true do
        local c = s:sub(j, j)
        if c == "" then decodeError(s, j, "unterminated string") end
        if c == '"' then return table.concat(out), j + 1 end
        if c == "\\" then
            local e = s:sub(j + 1, j + 1)
            local map = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
            if map[e] then
                out[#out + 1] = map[e]; j = j + 2
            elseif e == "u" then
                local hex = s:sub(j + 2, j + 5)
                if not hex:match("^%x%x%x%x$") then decodeError(s, j, "bad \\u escape") end
                local cp = tonumber(hex, 16)
                j = j + 6
                if cp >= 0xD800 and cp <= 0xDBFF and s:sub(j, j + 1) == "\\u" then
                    local lo = tonumber(s:sub(j + 2, j + 5), 16)
                    if lo and lo >= 0xDC00 and lo <= 0xDFFF then
                        cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
                        j = j + 6
                    end
                end
                out[#out + 1] = utf8char(cp)
            else
                decodeError(s, j, "bad escape")
            end
        elseif c:byte() < 0x20 then
            decodeError(s, j, "control character in string")
        else
            out[#out + 1] = c; j = j + 1
        end
    end
end

local function parseNumber(s, i)
    local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
    if not num or num == "" or num == "-" then decodeError(s, i, "bad number") end
    -- 先頭の 0 の後に数字が続くのは JSON では不可
    if num:match("^-?0%d") then decodeError(s, i, "leading zero") end
    local v = tonumber(num)
    if not v then decodeError(s, i, "bad number") end
    return v, i + #num
end

parseValue = function(s, i, depth)
    if depth > 200 then decodeError(s, i, "too deep") end
    i = skip(s, i)
    local c = s:sub(i, i)
    if c == "{" then
        local obj = {}
        i = skip(s, i + 1)
        if s:sub(i, i) == "}" then return obj, i + 1 end
        while true do
            i = skip(s, i)
            if s:sub(i, i) ~= '"' then decodeError(s, i, "expected key") end
            local k
            k, i = parseString(s, i)
            i = skip(s, i)
            if s:sub(i, i) ~= ":" then decodeError(s, i, "expected ':'") end
            local v
            v, i = parseValue(s, i + 1, depth + 1)
            obj[k] = v
            i = skip(s, i)
            local d = s:sub(i, i)
            if d == "}" then return obj, i + 1 end
            if d ~= "," then decodeError(s, i, "expected ',' or '}'") end
            i = i + 1
        end
    elseif c == "[" then
        local arr, n = {}, 0
        i = skip(s, i + 1)
        if s:sub(i, i) == "]" then return arr, i + 1 end
        while true do
            local v
            v, i = parseValue(s, i, depth + 1)
            n = n + 1
            arr[n] = v
            i = skip(s, i)
            local d = s:sub(i, i)
            if d == "]" then return arr, i + 1 end
            if d ~= "," then decodeError(s, i, "expected ',' or ']'") end
            i = i + 1
        end
    elseif c == '"' then
        return parseString(s, i)
    elseif c == "-" or c:match("%d") then
        return parseNumber(s, i)
    elseif s:sub(i, i + 3) == "true" then
        return true, i + 4
    elseif s:sub(i, i + 4) == "false" then
        return false, i + 5
    elseif s:sub(i, i + 3) == "null" then
        return nil, i + 4
    end
    decodeError(s, i, "unexpected character")
end

function J.decode(s)
    if type(s) ~= "string" then error("json: not a string", 0) end
    local v, i = parseValue(s, 1, 0)
    i = skip(s, i)
    if i <= #s then decodeError(s, i, "trailing garbage") end
    return v
end

local function encodeString(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        local map = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
        return map[c] or string.format("\\u%04x", c:byte())
    end) .. '"'
end

-- 表は「1..n が詰まっていれば配列、そうでなければ物」。物のキーは並べ替えて決定的にする
function J.encode(v)
    local t = type(v)
    if t == "string" then return encodeString(v) end
    if t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then return "null" end
        if math.type(v) == "integer" then return tostring(v) end
        return string.format("%.17g", v)
    end
    if t == "boolean" then return tostring(v) end
    if t == "nil" then return "null" end
    if t == "table" then
        local n = #v
        local isArray = true
        for k in pairs(v) do
            if math.type(k) ~= "integer" or k < 1 or k > n then isArray = false; break end
        end
        if isArray and (n > 0 or next(v) == nil) and not (n == 0 and getmetatable(v) == J.objectMeta) then
            local parts = {}
            for i = 1, n do parts[i] = J.encode(v[i]) end
            return "[" .. table.concat(parts, ",") .. "]"
        end
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = tostring(k) end
        table.sort(keys)
        local parts = {}
        for _, k in ipairs(keys) do
            local val = v[k]
            if val == nil then val = v[tonumber(k)] end
            parts[#parts + 1] = encodeString(k) .. ":" .. J.encode(val)
        end
        return "{" .. table.concat(parts, ",") .. "}"
    end
    error("json: cannot encode " .. t)
end

-- 空の物 {} を配列 [] でなく物として書きたい時に付ける
J.objectMeta = {}
function J.object(t) return setmetatable(t or {}, J.objectMeta) end

return J
