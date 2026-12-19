-- 防御的な検査 (test_*_defense.lua / test_init.lua) の共通の道具。
--   T.test(機能, 種類, 名前, fn)   種類は下の KINDS のどれか
--   T.eq / T.ok / T.raises         失敗は error で上げる (最初の 1 つで止まる)
--   T.run(題)                      全部回して ok/FAIL を出し、機能 × 種類の件数表を出して終了する
-- 名前に付ける目印:
--   【現状仕様として固定】  仕様が決まっていない所。今の振る舞いをそのまま押さえる (変えたら気付くため)
--   【不具合 HS-Sx】       明らかな不具合。正しい期待値で書いてあり、直るまで FAIL のまま
-- 乱数は FUZZ_SEED (既定 20261219) で種を決める。回数は FUZZ_N (既定は各検査が決める)。
local T = {}

T.KINDS = { "同値分割", "境界値", "判定表", "状態遷移", "異常系", "ファズ", "性質", "安全", "負荷" }
local KIND_SET = {}
for _, k in ipairs(T.KINDS) do KIND_SET[k] = true end

local tests = {}

function T.test(feature, kind, name, fn)
    assert(KIND_SET[kind], "知らない種類: " .. tostring(kind))
    tests[#tests + 1] = { feature = feature, kind = kind, name = name, fn = fn }
end

local function show(v, depth)
    depth = depth or 0
    if type(v) == "table" and depth < 6 then
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b)
            if type(a) == type(b) and (type(a) == "number" or type(a) == "string") then return a < b end
            return type(a) < type(b)
        end)
        local parts, n = {}, #v
        for _, k in ipairs(keys) do
            if math.type(k) == "integer" and k >= 1 and k <= n then
                parts[#parts + 1] = show(v[k], depth + 1)
            else
                parts[#parts + 1] = tostring(k) .. "=" .. show(v[k], depth + 1)
            end
        end
        return "{" .. table.concat(parts, ", ") .. "}"
    end
    if type(v) == "string" then return string.format("%q", v) end
    -- 700.0 と 700 は同じ値として見せる (Lua 5.4 は整数と浮動小数を書き分けるため)
    if math.type(v) == "float" and v == math.floor(v) and math.abs(v) < 2^53 then return string.format("%d", v) end
    return tostring(v)
end
T.show = show

function T.eq(got, want, what)
    local same
    if type(got) == "number" and type(want) == "number" then
        same = math.abs(got - want) < 1e-9
    else
        same = (show(got) == show(want))
    end
    if not same then
        error(string.format("%s: 期待 %s / 実際 %s", what or "値", show(want), show(got)), 2)
    end
end

function T.ok(cond, what)
    if not cond then error((what or "条件") .. " が成り立たない", 2) end
end

-- fn が例外を上げることを確かめ、そのメッセージを返す
function T.raises(fn, what)
    local okRun, err = pcall(fn)
    if okRun then error((what or "例外") .. " が上がらない", 2) end
    return tostring(err)
end

function T.seed()
    return tonumber(os.getenv("FUZZ_SEED") or "") or 20261219
end

function T.fuzzN(default)
    return tonumber(os.getenv("FUZZ_N") or "") or default
end

-- 名前で絞る: TEST_FILTER に含まれる文字列を名前に持つ物だけ回す (手で原因を追う時用)
function T.run(title)
    local filter = os.getenv("TEST_FILTER")
    local failures, ran = 0, 0
    local counts, features, featureSet = {}, {}, {}
    for _, t in ipairs(tests) do
        if not filter or t.name:find(filter, 1, true) then
            ran = ran + 1
            if not featureSet[t.feature] then featureSet[t.feature] = true; features[#features + 1] = t.feature end
            counts[t.feature] = counts[t.feature] or {}
            counts[t.feature][t.kind] = (counts[t.feature][t.kind] or 0) + 1
            local label = "[" .. t.feature .. "/" .. t.kind .. "] " .. t.name
            math.randomseed(T.seed())   -- 検査ごとに同じ種から (並びを変えても再現する)
            local okRun, err = xpcall(t.fn, debug.traceback)
            if okRun then
                io.write("ok   ", label, "\n")
            else
                failures = failures + 1
                io.write("FAIL ", label, "\n     ", (tostring(err):gsub("\n", "\n     ")), "\n")
            end
        end
    end
    if os.getenv("TEST_COUNTS") then
        io.write("件数 (機能 × 種類):\n")
        for _, f in ipairs(features) do
            local parts = {}
            for _, k in ipairs(T.KINDS) do
                if counts[f][k] then parts[#parts + 1] = k .. " " .. counts[f][k] end
            end
            io.write("  ", f, ": ", table.concat(parts, " / "), "\n")
        end
    end
    io.write(string.format("%s: %d 件中 %d 件失敗\n", title, ran, failures))
    os.exit(failures == 0 and 0 or 1)
end

return T
