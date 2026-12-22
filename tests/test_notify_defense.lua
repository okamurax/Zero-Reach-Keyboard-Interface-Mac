-- 通知の受け口 (hammerspoon/notify.lua) の防御的な検査。test_notify.lua の続き。
-- 判定表 (method × path × 合言葉 × 版)・境界値・状態遷移 (待ち受けの開始/張り直し/停止)・異常系・
-- ファズ・性質 (合言葉なしでは決して通らない、click の文は常に正しい JSON) を見る。
-- link.txt を HOME の下に書くので、HOME を一時フォルダにして回す:
--
--   HOME=$(mktemp -d) /opt/homebrew/opt/lua@5.4/bin/lua5.4 tests/test_notify_defense.lua
--
-- 本物の通知の題や本文・本物の合言葉には触れない (ここで使うのは全部検査用の作り物)。

local here = arg[0]:match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local T = require("lua_test")
local J = require("json_mini")
local test, eq, ok = T.test, T.eq, T.ok

local HS_DIR = os.getenv("ZR_HS_DIR") or (here .. "/../hammerspoon")
local HOME = os.getenv("HOME")
assert(HOME and (HOME:find("^/var/folders/") or HOME:find("^/tmp/") or HOME:find("^/private/")),
    "本物の HOME で回さない (HOME=$(mktemp -d) を付ける)")
local DIR = HOME .. "/Library/Application Support/ZeroReachNotify"
local LINK = DIR .. "/link.txt"

------------------------------------------------------------------------
-- 偽 hs
------------------------------------------------------------------------
local world
local function reset()
    world = {
        net = { primary = nil, details = {} },
        servers = {}, timers = {}, logs = {}, sounds = 0, soundNames = {}, noSound = false,
        notices = {}, apps = {}, events = {}, decodeCalls = 0,
        port = 50123, fail = {},
    }
end

-- 主な口 en0 に addr を持たせる (nil ならネットワークが無い)
local function setAddress(addr)
    if addr then
        world.net.primary = "en0"
        world.net.details = { en0 = { IPv4 = { Addresses = { addr } } } }
    else
        world.net.primary = nil
        world.net.details = {}
    end
end

local function maybeFail(name)
    local f = world.fail[name]
    if f then
        if type(f) == "number" then
            if f <= 0 then return end
            world.fail[name] = f - 1
        end
        error("fake failure: " .. name, 3)
    end
end

local Server = {}
Server.__index = Server
function Server:setInterface(a) maybeFail("setInterface"); self.interface = a; return self end
function Server:maxBodySize(n) self.maxBody = n; return self end
function Server:setCallback(fn) self.fn = fn; return self end
function Server:start() self.running = true; self.starts = (self.starts or 0) + 1; return self end
function Server:stop() self.running = false; self.stops = (self.stops or 0) + 1; return self end
function Server:getPort() return world.port end
function Server:websocket(path, fn) self.wsPath = path; self.wsFn = fn; return self end
function Server:send(msg) world.events[#world.events + 1] = "send " .. msg; return self end

-- 偽のアプリ: { bundle=, hidden=, wins = { { title=, minimized= }, ... } }。操作は world.events に順に残す
local function fakeApp(spec)
    local app = { hidden = spec.hidden or false, wins = {} }
    for _, w in ipairs(spec.wins or {}) do
        local win = { t = w.title, minimized = w.minimized or false }
        local label = tostring(w.title)
        app.wins[#app.wins + 1] = setmetatable(win, { __index = {
            title = function(self) return self.t end,
            isMinimized = function(self) return self.minimized end,
            unminimize = function(self) world.events[#world.events + 1] = "unminimize " .. label; self.minimized = false end,
            focus = function() world.events[#world.events + 1] = "focus " .. label end,
            raise = function() world.events[#world.events + 1] = "raise " .. label end,
        } })
    end
    return setmetatable(app, { __index = {
        bundleID = function() return spec.bundle end,
        allWindows = function(self) return self.wins end,
        isHidden = function(self) return self.hidden end,
        unhide = function(self) world.events[#world.events + 1] = "unhide " .. tostring(spec.bundle); self.hidden = false end,
    } })
end

hs = {
    printf = function(fmt, ...) world.logs[#world.logs + 1] = string.format(fmt, ...) end,
    json = { decode = function(s)
        world.decodeCalls = world.decodeCalls + 1
        return J.decode(s)
    end },
    sound = { getByName = function(name)
        maybeFail("getByName")
        world.soundNames[#world.soundNames + 1] = name
        if world.noSound then return nil end
        return { play = function() world.sounds = world.sounds + 1 end }
    end },
    network = {
        primaryInterfaces = function() return world.net.primary, false end,
        interfaceDetails = function(name) return world.net.details[name] end,
    },
    httpserver = { new = function(ssl, bonjour)
        maybeFail("httpserverNew")
        local s = setmetatable({ ssl = ssl, bonjour = bonjour }, Server)
        world.servers[#world.servers + 1] = s
        return s
    end },
    application = { runningApplications = function() return world.apps end },
    timer = {
        doEvery = function(sec, fn)
            local t = { sec = sec, fn = fn, active = true }
            function t.stop() t.active = false end
            world.timers[#world.timers + 1] = t
            return t
        end,
        -- 1 回だけのタイマー。検査が fire() で時間切れにする (切れたら active でなくなる)
        doAfter = function(sec, fn)
            local t = { sec = sec, fn = fn, active = true, once = true }
            function t.stop() t.active = false end
            function t.fire() if t.active then t.active = false; fn() end end
            world.after = world.after or {}
            world.after[#world.after + 1] = t
            return t
        end,
    },
}

local function load()
    package.loaded.notify = nil
    return assert(loadfile(HS_DIR .. "/notify.lua"))()
end

-- sec 秒ごとのタイマーを 1 回ずつ動かす。本物の hs.timer と同じく、コールバックの例外は記録して続ける
local function tick(sec)
    for _, t in ipairs(world.timers) do
        if t.active and (not sec or t.sec == sec) then
            local okRun, err = pcall(t.fn)
            if not okRun then world.timerErrors = (world.timerErrors or 0) + 1; world.lastTimerError = err end
        end
    end
end
local function check() tick(10) end

local function readFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("a")
    f:close()
    return s
end

local function readLink()
    local s = readFile(LINK)
    if not s then return nil end
    local lines = {}
    for l in s:gmatch("([^\n]*)\n") do lines[#lines + 1] = l end
    return lines, s
end

local function live()
    local r
    for _, s in ipairs(world.servers) do if s.running then assert(not r, "待ち受けが 2 本ある"); r = s end end
    return r
end

local function cleanDir()
    os.execute(string.format('/bin/rm -rf "%s"', DIR))
end

local ADDR = "192.168.11.3"

-- 待ち受けを始めた状態にする。h は正しい頭 (合言葉・版)
local function started(opts)
    opts = opts or {}
    reset()
    cleanDir()
    setAddress(ADDR)
    local m = load()
    m.start(opts.onNotice or function(n) world.notices[#world.notices + 1] = n end)
    local s = live()
    local link = readLink()
    return m, s, link and link[3], { ["X-Zero-Reach-Token"] = link and link[3], ["X-Zero-Reach-Version"] = "1" }
end

local function body(t) return J.encode(t) end
local GOOD = body({ kind = "mail", title = "題", text = "本文" })

local function call(s, method, path, headers, b)
    local text, code, hdrs = s.fn(method, path, headers, b)
    return code, text, hdrs
end

local function logsSince(n)
    local r = {}
    for i = n + 1, #world.logs do r[#r + 1] = world.logs[i] end
    return r
end

------------------------------------------------------------------------
-- handle: 判定表 (method × path × 合言葉 × 版)
------------------------------------------------------------------------
test("notify.handle", "判定表", "method(3) × path(3) × 合言葉(5) × 版(3) の全 135 通り。404→401→409→200 の順に判定", function()
    local m, s, tok = started()
    local methods = { "POST", "post", "GET" }
    local paths = { "/notify", "/notify/", "/other" }
    local wrong = string.rep("0", 32)
    if wrong == tok then wrong = string.rep("1", 32) end
    local tokens = {
        { name = "無し" },
        { name = "違う", key = "X-Zero-Reach-Token", value = wrong },
        { name = "正しい", key = "X-Zero-Reach-Token", value = tok },
        { name = "正しい(名前が小文字)", key = "x-zero-reach-token", value = tok },
        { name = "正しい(名前が大文字)", key = "X-ZERO-REACH-TOKEN", value = tok },
    }
    local versions = { { name = "無し" }, { name = "1", value = "1" }, { name = "2", value = "2" } }
    local combos = 0
    for _, method in ipairs(methods) do
        for _, path in ipairs(paths) do
            for _, tk in ipairs(tokens) do
                for _, v in ipairs(versions) do
                    local h = {}
                    if tk.key then h[tk.key] = tk.value end
                    if v.value then h["X-Zero-Reach-Version"] = v.value end
                    local want
                    if method ~= "POST" or path ~= "/notify" then want = 404
                    elseif tk.value ~= tok then want = 401
                    elseif v.value ~= "1" then want = 409
                    else want = 200 end
                    local before = #world.notices
                    local code = call(s, method, path, h, GOOD)
                    eq(code, want, method .. " " .. path .. " 合言葉:" .. tk.name .. " 版:" .. v.name)
                    eq(#world.notices - before, want == 200 and 1 or 0, "通知を渡した数")
                    combos = combos + 1
                end
            end
        end
    end
    eq(combos, 135)
    m.stop()
end)

------------------------------------------------------------------------
-- handle: 同値分割・境界値
------------------------------------------------------------------------
test("notify.handle", "同値分割", "method は \"POST\" と完全一致の時だけ。小文字・空白付き・PUT・空・nil は 404", function()
    local m, s, _, h = started()
    eq(call(s, "POST", "/notify", h, GOOD), 200)
    for _, method in ipairs({ "post", "Post", "POST ", " POST", "PUT", "GET", "" }) do
        eq(call(s, method, "/notify", h, GOOD), 404, "method " .. string.format("%q", method))
    end
    eq(call(s, nil, "/notify", h, GOOD), 404, "method nil")
    m.stop()
end)

test("notify.handle", "同値分割", "path は \"/notify\" と完全一致の時だけ。末尾 / ・大文字・? 付き・前後の付け足し・空は 404", function()
    local m, s, _, h = started()
    for _, path in ipairs({ "/notify/", "/Notify", "/NOTIFY", "/notify?x=1", "/notify#a", "//notify",
                            "/notifyx", "notify", "/notify ", "", "/events" }) do
        eq(call(s, "POST", path, h, GOOD), 404, "path " .. string.format("%q", path))
    end
    eq(call(s, "POST", nil, h, GOOD), 404, "path nil")
    eq(#world.notices, 0)
    m.stop()
end)

test("notify.handle", "同値分割", "合言葉の頭の名前は大文字小文字を問わない。名前の綴り違い (空白・_・複数形) は無いのと同じ", function()
    local m, s, tok = started()
    local accepted = { "X-Zero-Reach-Token", "x-zero-reach-token", "X-ZERO-REACH-TOKEN", "x-ZeRo-ReAcH-tOkEn" }
    for _, name in ipairs(accepted) do
        eq(call(s, "POST", "/notify", { [name] = tok, ["X-Zero-Reach-Version"] = "1" }, GOOD), 200, name)
    end
    local rejected = { "X-Zero-Reach-Token ", " X-Zero-Reach-Token", "X_Zero_Reach_Token", "X-Zero-Reach-Tokens",
                       "X-Zero-Reach", "Token", "Authorization" }
    for _, name in ipairs(rejected) do
        eq(call(s, "POST", "/notify", { [name] = tok, ["X-Zero-Reach-Version"] = "1" }, GOOD), 401, string.format("%q", name))
    end
    m.stop()
end)

test("notify.handle", "境界値", "合言葉の値: 完全一致だけ通す。1 文字欠け・1 文字足し・大文字・前後の空白・空・数・表は 401", function()
    local m, s, tok = started()
    local function with(v) return { ["X-Zero-Reach-Token"] = v, ["X-Zero-Reach-Version"] = "1" } end
    eq(call(s, "POST", "/notify", with(tok), GOOD), 200, "完全一致")
    local cases = {
        { tok:sub(1, 31), "31 文字 (末尾欠け)" },
        { tok:sub(2), "31 文字 (先頭欠け)" },
        { tok .. "0", "33 文字" },
        { tok:upper(), "大文字" },
        { " " .. tok, "前に空白" },
        { tok .. " ", "後ろに空白" },
        { tok .. "\0", "末尾 NUL" },
        { "", "空" },
        { tok:sub(1, 31) .. (tok:sub(32) == "0" and "1" or "0"), "最後の 1 文字違い" },
    }
    for _, c in ipairs(cases) do eq(call(s, "POST", "/notify", with(c[1]), GOOD), 401, c[2]) end
    eq(call(s, "POST", "/notify", with(tonumber(tok:sub(1, 8), 16)), GOOD), 401, "数")
    eq(call(s, "POST", "/notify", with({ tok }), GOOD), 401, "表")
    eq(call(s, "POST", "/notify", { [1] = tok, ["X-Zero-Reach-Version"] = "1" }, GOOD), 401, "名前が数の頭は見ない")
    eq(#world.notices, 1)
    m.stop()
end)

test("notify.handle", "境界値", "合言葉がまだ無い (start 前) 時は、合言葉の頭が無くても nil 同士で通さず 401", function()
    reset()
    local m = load()
    eq(select(2, m.handle("POST", "/notify", { ["X-Zero-Reach-Version"] = "1" }, GOOD)), 401, "頭なし")
    eq(select(2, m.handle("POST", "/notify", {}, GOOD)), 401, "頭が空")
    eq(select(2, m.handle("POST", "/notify", nil, GOOD)), 401, "頭の表が nil")
    eq(select(2, m.handle("POST", "/notify", { ["X-Zero-Reach-Token"] = "", ["X-Zero-Reach-Version"] = "1" }, GOOD)), 401, "空の合言葉")
    eq(world.decodeCalls, 0, "中身は読まない")
end)

test("notify.handle", "境界値", "版: \"1\" だけ通す。\"2\"・\"01\"・\" 1\"・\"1 \"・\"\"・数の 1・無しは 409。頭の名前は大文字小文字を問わない", function()
    local m, s, tok = started()
    local function with(v, name)
        return { ["X-Zero-Reach-Token"] = tok, [name or "X-Zero-Reach-Version"] = v }
    end
    eq(call(s, "POST", "/notify", with("1"), GOOD), 200)
    eq(call(s, "POST", "/notify", with("1", "x-zero-reach-version"), GOOD), 200, "小文字の名前")
    for _, v in ipairs({ "2", "0", "01", " 1", "1 ", "1.0", "" }) do
        eq(call(s, "POST", "/notify", with(v), GOOD), 409, string.format("%q", v))
    end
    eq(call(s, "POST", "/notify", with(1), GOOD), 409, "数の 1 (頭は文字列で来る前提)")
    eq(call(s, "POST", "/notify", { ["X-Zero-Reach-Token"] = tok }, GOOD), 409, "版の頭なし")
    m.stop()
end)

test("notify.handle", "同値分割", "中身: 物で、kind が 4 種のどれかで、title・text が文字列の時だけ 200。それ以外は 400", function()
    local m, s, _, h = started()
    for _, kind in ipairs({ "schedule", "mail", "mattermost", "claude" }) do
        eq(call(s, "POST", "/notify", h, body({ kind = kind, title = "t", text = "x" })), 200, kind)
    end
    eq(call(s, "POST", "/notify", h, body({ kind = "mail", title = "", text = "" })), 200, "空の題と本文は可")
    eq(call(s, "POST", "/notify", h, '  {"kind":"mail","title":"t","text":"x"}  '), 200, "前後の空白は可")
    local bad = {
        { nil, "中身なし (nil)" }, { "", "空" }, { "not json", "JSON でない" }, { "[]", "配列 (空)" },
        { "[1]", "配列" }, { '"mail"', "文字列" }, { "1", "数" }, { "true", "真偽" }, { "null", "null" },
        { "{}", "空の物" }, { '{"kind":"mail","title":"t","text":"x"} x', "末尾のゴミ" },
        { '{"kind":"mail","title":"t","text":"x"', "閉じ忘れ" },
        { body({ title = "t", text = "x" }), "kind なし" },
        { body({ kind = "Mail", title = "t", text = "x" }), "kind の大文字違い" },
        { body({ kind = "fax", title = "t", text = "x" }), "知らない kind" },
        { body({ kind = "", title = "t", text = "x" }), "kind が空" },
        { body({ kind = 1, title = "t", text = "x" }), "kind が数" },
        { '{"kind":["mail"],"title":"t","text":"x"}', "kind が配列" },
        { '{"kind":"__index","title":"t","text":"x"}', "kind が __index" },
        { body({ kind = "mail", text = "x" }), "title なし" },
        { body({ kind = "mail", title = 1, text = "x" }), "title が数" },
        { body({ kind = "mail", title = false, text = "x" }), "title が false" },
        { '{"kind":"mail","title":{},"text":"x"}', "title が物" },
        { '{"kind":"mail","title":null,"text":"x"}', "title が null" },
        { body({ kind = "mail", title = "t" }), "text なし" },
        { body({ kind = "mail", title = "t", text = 0 }), "text が数" },
    }
    for _, c in ipairs(bad) do
        local code, text = call(s, "POST", "/notify", h, c[1])
        eq(code, 400, c[2]); eq(text, "bad body", c[2])
    end
    eq(#world.notices, 6, "通ったのは 200 の 6 件だけ")
    m.stop()
end)

test("notify.handle", "同値分割", "渡すのは kind・title・text・onClick の 4 つだけ。知らない項目 (id・extra) はそのまま渡さない", function()
    local m, s, _, h = started()
    eq(call(s, "POST", "/notify", h, body({ kind = "claude", title = "題", text = "本文", extra = { 1 }, id = "x", seq = 9 })), 200)
    local n = world.notices[1]
    local keys = {}
    for k in pairs(n) do keys[#keys + 1] = k end
    table.sort(keys)
    eq(keys, { "kind", "onClick", "text", "title" })
    eq(type(n.onClick), "function")
    eq({ n.kind, n.title, n.text }, { "claude", "題", "本文" })
    m.stop()
end)

test("notify.handle", "境界値", "id: 32 バイトの英数字だけ受け取る (31・33・記号入り・多バイト・数・真偽・物は無いのと同じ)", function()
    local m, s, _, h = started()
    local A32 = "0123456789abcdefABCDEF0123456789"
    local cases = {
        { A32, true, "32 英数字" },
        { string.rep("z", 32), true, "32 小文字" },
        { string.rep("9", 32), true, "32 数字" },
        { A32:sub(1, 31), false, "31" },
        { A32 .. "0", false, "33" },
        { A32:sub(1, 31) .. "-", false, "- 入り" },
        { A32:sub(1, 31) .. "_", false, "_ 入り" },
        { A32:sub(1, 31) .. " ", false, "空白入り" },
        { A32:sub(1, 31) .. '"', false, "\" 入り" },
        { A32:sub(1, 31) .. "\\", false, "\\ 入り" },
        { A32:sub(1, 31) .. "\n", false, "改行入り" },
        { string.rep("é", 16), false, "多バイト 16 文字 = 32 バイト" },
        { "", false, "空" },
    }
    for _, c in ipairs(cases) do
        world.events = {}
        eq(call(s, "POST", "/notify", h, body({ id = c[1], kind = "mail", title = "t", text = "x" })), 200, c[3])
        world.notices[#world.notices].onClick()
        if c[2] then
            eq(world.events, { 'send {"type":"click","id":"' .. c[1] .. '"}' }, c[3])
        else
            eq(world.events, {}, c[3] .. " は送らない")
        end
    end
    for _, raw in ipairs({ '12345678901234567890123456789012', 'true', '{"a":1}', '["' .. A32 .. '"]' }) do
        world.events = {}
        eq(call(s, "POST", "/notify", h, '{"id":' .. raw .. ',"kind":"mail","title":"t","text":"x"}'), 200, raw)
        world.notices[#world.notices].onClick()
        eq(world.events, {}, "id が " .. raw .. " は送らない")
    end
    m.stop()
end)

test("notify.handle", "同値分割", "音: 毎回 Glass を引いて 1 回鳴らす。音が見つからなくても 200 で通知は渡す", function()
    local m, s, _, h = started()
    eq(call(s, "POST", "/notify", h, GOOD), 200)
    eq(world.soundNames, { "Glass" }); eq(world.sounds, 1)
    world.noSound = true
    eq(call(s, "POST", "/notify", h, GOOD), 200, "音が無い")
    eq(world.sounds, 1, "鳴らない")
    eq(#world.notices, 2)
    m.stop()
end)

test("notify.handle", "境界値", "【現状仕様として固定】中身の大きさの上限 (16384 バイト) は hs.httpserver 任せ。handle 自体は 16 KB を超える中身も受け取る", function()
    local m, s, _, h = started()
    eq(s.maxBody, 16384, "待ち受けに 16 * 1024 を渡す")
    local big = body({ kind = "mail", title = "t", text = string.rep("x", 20000) })
    ok(#big > 16384)
    eq(call(s, "POST", "/notify", h, big), 200)
    m.stop()
end)

------------------------------------------------------------------------
-- 待ち受けの包み (pcall)・答えの形・ログ
------------------------------------------------------------------------
test("notify.handle", "異常系", "受け取り側 (onNotice) が例外 → 500 \"error\"。ログは決まった 1 行だけで例外の文 (題が混ざり得る) は出さない。音も鳴らさない", function()
    local m, s, _, h = started({ onNotice = function(n) error("boom 秘密の題 " .. n.title) end })
    local n0 = #world.logs
    local code, text, hdrs = call(s, "POST", "/notify", h, body({ kind = "mail", title = "秘密の題", text = "秘密の本文" }))
    eq(code, 500); eq(text, "error"); eq(hdrs, {})
    eq(logsSince(n0), { "[notify] handler failed" })
    eq(world.sounds, 0, "鳴らさない")
    -- 次の頼みは普通に受け付ける (待ち受けは壊れない)
    eq(call(s, "POST", "/notify", h, "x"), 400)
    m.stop()
end)

test("notify.handle", "異常系", "【現状仕様として固定】音を引くところで例外 → 500 だが、通知はもう渡してある (送り手が送り直すと 2 重に出る)", function()
    local m, s, _, h = started()
    world.fail.getByName = true
    eq(call(s, "POST", "/notify", h, GOOD), 500)
    eq(#world.notices, 1, "渡し済み")
    m.stop()
end)

test("notify.handle", "同値分割", "答えの形: 200 は \"ok\"、断った物は番号ごとの文と空の頭。断った時だけ \"[notify] rejected 番号\" を 1 行", function()
    local m, s, _, h = started()
    local cases = {
        { "POST", "/notify", h, GOOD, 200, "ok" },
        { "GET", "/notify", h, GOOD, 404, "not found" },
        { "POST", "/notify", {}, GOOD, 401, "bad token" },
        { "POST", "/notify", { ["X-Zero-Reach-Token"] = h["X-Zero-Reach-Token"] }, GOOD, 409, "bad version" },
        { "POST", "/notify", h, "{", 400, "bad body" },
    }
    for _, c in ipairs(cases) do
        local n0 = #world.logs
        local code, text, hdrs = call(s, c[1], c[2], c[3], c[4])
        eq({ code, text, hdrs }, { c[5], c[6], {} })
        eq(logsSince(n0), c[5] == 200 and {} or { "[notify] rejected " .. c[5] })
    end
    m.stop()
end)

------------------------------------------------------------------------
-- 安全: 合言葉は中身を読む前に確かめる
------------------------------------------------------------------------
test("notify.handle", "安全", "合言葉違い・版違い・行き先違いでは JSON を読まず、通知も音も出さない (中身が正しくても壊れていても)", function()
    local m, s, tok, h = started()
    local wrongTok = { ["X-Zero-Reach-Token"] = "nope", ["X-Zero-Reach-Version"] = "1" }
    local wrongVer = { ["X-Zero-Reach-Token"] = tok, ["X-Zero-Reach-Version"] = "2" }
    for _, b in ipairs({ GOOD, "{", string.rep("[", 10000), nil }) do
        eq(call(s, "POST", "/notify", wrongTok, b), 401)
        eq(call(s, "POST", "/notify", wrongVer, b), 409)
        eq(call(s, "GET", "/notify", h, b), 404)
        eq(call(s, "POST", "/notify", {}, b), 401)
    end
    eq(world.decodeCalls, 0, "JSON を読んでいない")
    eq(#world.notices, 0); eq(world.sounds, 0)
    m.stop()
end)

test("notify.handle", "安全", "ログに題・本文・合言葉・中身を出さない (通った時も断った時も)", function()
    local m, s, tok, h = started()
    call(s, "POST", "/notify", h, body({ kind = "mail", title = "秘密の題", text = "秘密の本文" }))
    call(s, "POST", "/notify", h, '{"kind":"mail","title":"秘密の題"')
    call(s, "POST", "/notify", { ["X-Zero-Reach-Token"] = "秘密の題" }, GOOD)
    call(s, "POST", "/秘密の題", h, GOOD)
    for _, l in ipairs(world.logs) do
        ok(not l:find("秘密") and not l:find(tok, 1, true), "ログ: " .. l)
    end
    m.stop()
end)

------------------------------------------------------------------------
-- ファズ・性質
------------------------------------------------------------------------
local function randString(alphabet, maxLen)
    local n = math.random(0, maxLen)
    local parts = {}
    for i = 1, n do
        local k = math.random(1, #alphabet)
        parts[i] = alphabet[k]
    end
    return table.concat(parts)
end
local CHARS = { "a", "Z", "0", "9", "-", "_", " ", '"', "\\", "/", "{", "}", "[", "]", ":", ",", "\0", "\n", "\r",
                "\t", "é", "あ", "\226\128\168", "%", "." }

-- 中身の候補: 正しい物・少し壊した物・ゴミ
local function randBody(i)
    local r = math.random(1, 10)
    if r == 1 then return nil end
    if r == 2 then return randString(CHARS, 30) end
    local kinds = { "schedule", "mail", "mattermost", "claude", "Mail", "fax", "", 1, true }
    local function val(str)
        local v = math.random(1, 7)
        if v <= 4 then return str end
        if v == 5 then return math.random(-5, 5) end
        if v == 6 then return false end
        return { str }
    end
    local t = J.object({})
    if math.random() < 0.9 then t.kind = kinds[math.random(1, #kinds)] end
    if math.random() < 0.9 then t.title = val("秘密の題" .. i .. randString(CHARS, 5)) end
    if math.random() < 0.9 then t.text = val("秘密の本文" .. i .. randString(CHARS, 5)) end
    if math.random() < 0.5 then t.id = val(randString({ "a", "B", "3", "-", '"', "é" }, 34)) end
    local s = J.encode(t)
    if r == 3 then
        -- 1 バイト切る・足す
        local cut = math.random(0, #s)
        s = s:sub(1, cut) .. (math.random() < 0.5 and "" or CHARS[math.random(1, #CHARS)]) .. s:sub(cut + 2)
    end
    return s
end

-- 期待する番号を仕様 (このファイル冒頭の notify.lua の説明) から独立に出す
local function oracle(method, path, headers, b, tok)
    if method ~= "POST" or path ~= "/notify" then return 404 end
    local function hv(name)
        for k, v in pairs(headers) do
            if type(k) == "string" and k:lower() == name then return v end
        end
    end
    if hv("x-zero-reach-token") ~= tok then return 401 end
    if hv("x-zero-reach-version") ~= "1" then return 409 end
    local okDecode, n = pcall(J.decode, b or "")
    if not okDecode or type(n) ~= "table" then return 400 end
    local kinds = { schedule = true, mail = true, mattermost = true, claude = true }
    if not kinds[n.kind] or type(n.title) ~= "string" or type(n.text) ~= "string" then return 400 end
    return 200
end

local function randHeaders(tok)
    local h, used = {}, {}
    local names = { "X-Zero-Reach-Token", "x-zero-reach-token", "X-ZERO-REACH-TOKEN", "X-Zero-Reach-Version",
                    "x-zero-reach-version", "Content-Type", "X-Zero-Reach-Tokens", "Host" }
    local values = { tok, tok, tok:upper(), "nope", "", "1", "1", "2", " 1", 1, randString(CHARS, 8) }
    for _ = 1, math.random(0, 4) do
        local name = names[math.random(1, #names)]
        -- 同じ名前 (大文字小文字違い) を 2 つ入れると pairs の順で結果が変わるので避ける
        if not used[name:lower()] then
            used[name:lower()] = true
            h[name] = values[math.random(1, #values)]
        end
    end
    if math.random() < 0.05 then h[7] = tok end
    return h
end

test("notify.handle", "ファズ", "乱数の頼み (method・path・頭・中身) で例外が漏れず、番号は仕様どおり、200 の時だけ通知と音", function()
    local m, s, tok = started()
    local N = T.fuzzN(3000)
    local methods = { "POST", "POST", "POST", "GET", "post", "PUT", "" }
    local paths = { "/notify", "/notify", "/notify", "/notify/", "/events", "/", "/" .. randString(CHARS, 6) }
    local allowed = { [200] = true, [400] = true, [401] = true, [404] = true, [409] = true, [500] = true }
    local counts = {}
    for i = 1, N do
        local method = methods[math.random(1, #methods)]
        local path = paths[math.random(1, #paths)]
        local h = randHeaders(tok)
        local b = randBody(i)
        if math.random() < 0.3 then
            -- 3 割は頭まで正しい頼みにして、中身の判定まで届く物を十分に混ぜる
            method, path = "POST", "/notify"
            h = { ["X-Zero-Reach-Token"] = tok, ["X-Zero-Reach-Version"] = "1" }
            if math.random() < 0.3 then h["Content-Type"] = randString(CHARS, 8) end
        end
        local before, sounds = #world.notices, world.sounds
        local okCall, text, code, hdrs = pcall(s.fn, method, path, h, b)
        ok(okCall, "待ち受けのコールバックから例外が漏れた: " .. tostring(text))
        ok(allowed[code], "番号 " .. tostring(code))
        local want = oracle(method, path, h, b, tok)
        if code ~= want then
            error(string.format("%d 回目: 期待 %d / 実際 %d (method=%q path=%q body=%s)", i, want, code,
                tostring(method), tostring(path), string.format("%q", tostring(b))))
        end
        eq(type(text), "string"); eq(hdrs, {})
        eq(#world.notices - before, code == 200 and 1 or 0)
        eq(world.sounds - sounds, code == 200 and 1 or 0)
        counts[code] = (counts[code] or 0) + 1
    end
    for _, l in ipairs(world.logs) do ok(not l:find("秘密") and not l:find(tok, 1, true), "ログ: " .. l) end
    -- 乱数が偏って一部の番号しか出ていないと意味が薄いので、全部の番号が出ていることも確かめる
    for _, c in ipairs({ 200, 400, 401, 404, 409 }) do ok((counts[c] or 0) > 0, c .. " が 1 度も出ていない") end
    m.stop()
end)

test("notify.handle", "性質", "合言葉 (の完全一致) を持たない頼みは、何を送っても 200 にならず、onNotice も JSON の読み取りも起きない", function()
    local m, s, tok = started()
    local N = T.fuzzN(3000)
    for i = 1, N do
        local h = randHeaders(tok)
        for k, v in pairs(h) do
            if type(k) == "string" and k:lower() == "x-zero-reach-token" and v == tok then h[k] = nil end
        end
        -- 合言葉の近くの値 (前後に足す・1 文字変える) を混ぜる
        if math.random() < 0.5 then
            local near = { tok .. "x", "x" .. tok, tok:sub(1, 31), tok:sub(2), tok:upper(), tok:gsub("%x$", "g") }
            h["X-Zero-Reach-Token"] = near[math.random(1, #near)]
        end
        local d = world.decodeCalls
        local _, code = m.handle(math.random() < 0.8 and "POST" or "GET", "/notify", h, randBody(i))
        ok(code == 401 or code == 404, i .. " 回目: " .. tostring(code))
        eq(world.decodeCalls, d, "JSON を読んだ")
    end
    eq(#world.notices, 0)
    m.stop()
end)

test("notify.click", "性質", "click の文: id が 32 バイトの英数字なら常にその id をそのまま持つ正しい JSON、それ以外は送らない", function()
    local m, s, _, h = started()
    local N = T.fuzzN(2000)
    local alpha = { "a", "Z", "0", "9", "-", '"', "\\", "/", "é", " ", "\0", "}", "\n" }
    local sent, skipped = 0, 0
    for i = 1, N do
        local id
        if math.random() < 0.4 then
            local p = {}
            for k = 1, 32 do p[k] = ({ "a", "Z", "0", "9", "q" })[math.random(1, 5)] end
            id = table.concat(p)
            if math.random() < 0.5 then
                local pos = math.random(1, 32)
                id = id:sub(1, pos - 1) .. alpha[math.random(1, #alpha)] .. id:sub(pos + 1)
            end
        else
            id = randString(alpha, 40)
        end
        world.events = {}
        eq(call(s, "POST", "/notify", h, body({ id = id, kind = "mail", title = "t", text = "x" })), 200)
        world.notices[#world.notices].onClick()
        local valid = #id == 32 and id:match("^[%w]+$") ~= nil
        if valid then
            eq(#world.events, 1, i .. " 回目")
            local msg = world.events[1]:match("^send (.*)$")
            local okDecode, v = pcall(J.decode, msg)
            ok(okDecode, "JSON として読めない: " .. tostring(msg))
            eq(v, { id = id, type = "click" })
            sent = sent + 1
        else
            eq(world.events, {}, i .. " 回目 id=" .. string.format("%q", id))
            skipped = skipped + 1
        end
    end
    ok(sent > 0 and skipped > 0, "両方の場合が出ている")
    m.stop()
end)

------------------------------------------------------------------------
-- 待ち受けの開始・張り直し・停止 (check の状態遷移)
------------------------------------------------------------------------
test("notify.check", "同値分割", "アドレスが取れない形 (口なし・false・詳細なし・IPv4 なし・Addresses なし・空) では待ち受けを作らず link.txt も無い", function()
    local shapes = {
        { "口なし (nil)", nil, {} },
        { "口なし (false)", false, {} },
        { "詳細なし", "en0", {} },
        { "IPv4 なし", "en0", { en0 = { IPv6 = { Addresses = { "fe80::1" } } } } },
        { "Addresses なし", "en0", { en0 = { IPv4 = {} } } },
        { "Addresses が空", "en0", { en0 = { IPv4 = { Addresses = {} } } } },
    }
    for _, sh in ipairs(shapes) do
        reset(); cleanDir()
        world.net.primary, world.net.details = sh[2], sh[3]
        local m = load()
        m.start(function() end)
        eq(#world.servers, 0, sh[1] .. ": 待ち受けを作らない")
        eq(readLink(), nil, sh[1] .. ": link.txt なし")
        eq(world.logs, {}, sh[1] .. ": ログなし")
        m.stop()
    end
end)

test("notify.check", "状態遷移", "停止中 → アドレス出現: そのアドレスだけで HTTP/Bonjour なしで待ち受け、上限 16384・ws の行き先・ログ", function()
    reset(); cleanDir()
    local m = load()
    m.start(function() end)
    eq(#world.servers, 0)
    setAddress("10.0.0.7")
    check()
    local s = live()
    ok(s, "待ち受けている")
    eq({ s.ssl, s.bonjour, s.interface, s.maxBody, s.starts }, { false, false, "10.0.0.7", 16384, 1 })
    local link = readLink()
    eq(s.wsPath, "/events?token=" .. link[3])
    eq(world.logs, { "[notify] listening on 10.0.0.7:50123" })
    m.stop()
end)

test("notify.check", "状態遷移", "待ち受け中 + 同じアドレス: 何もしない (作り直さない・link.txt も書き直さない・ログなし)", function()
    local m, s = started()
    local _, before = readLink()
    os.remove(LINK)   -- 書き直されたら現れるので分かる
    local n0 = #world.logs
    for _ = 1, 5 do check() end
    eq(#world.servers, 1); eq(live(), s); eq(s.stops, nil)
    eq(readLink(), nil, "書き直していない")
    eq(logsSince(n0), {})
    ok(before)
    m.stop()
end)

test("notify.check", "状態遷移", "待ち受け中 + アドレス消失: 止めて link.txt を消し、ログ 1 行。停止中 + 消失のままなら何も起きない", function()
    local m, s = started()
    local n0 = #world.logs
    setAddress(nil)
    check()
    eq(s.running, false); eq(live(), nil); eq(readLink(), nil)
    eq(logsSince(n0), { "[notify] address changed or gone; stopped listening" })
    check(); check()
    eq(#world.servers, 1, "作らない")
    eq(logsSince(n0), { "[notify] address changed or gone; stopped listening" }, "増えない")
    m.stop()
end)

test("notify.check", "状態遷移", "待ち受け中 + アドレス変化: 古い方を止め、新しいアドレスで張り直す。合言葉は同じまま、link.txt を書き直す", function()
    local m, s, tok = started()
    local n0 = #world.logs
    setAddress("172.20.10.4")
    check()
    local s2 = live()
    ok(s2 and s2 ~= s)
    eq(s.running, false)
    eq(s2.interface, "172.20.10.4")
    local link = readLink()
    eq(link, { "zero-reach-notify http 1", "50123", tok, "172.20.10.4" })
    eq(s2.wsPath, "/events?token=" .. tok)
    eq(logsSince(n0), { "[notify] address changed or gone; stopped listening", "[notify] listening on 172.20.10.4:50123" })
    m.stop()
end)

for _, badPort in ipairs({ { nil, "nil" }, { 0, "0" } }) do
    test("notify.check", "状態遷移", "待ち受けに失敗 (getPort が " .. badPort[2] .. "): 作った待ち受けは止め、link.txt を書かず、次の見回りで作り直す", function()
        reset(); cleanDir()
        setAddress(ADDR)
        world.port = badPort[1]
        local m = load()
        m.start(function() end)
        eq(#world.servers, 1); eq(world.servers[1].running, false); eq(world.servers[1].stops, 1)
        eq(readLink(), nil)
        eq(world.logs, { "[notify] failed to listen on " .. ADDR })
        world.port = 50124
        check()
        eq(#world.servers, 2, "作り直す")
        ok(live() == world.servers[2])
        eq(readLink()[2], "50124")
        m.stop()
    end)
end

test("notify.check", "状態遷移", "待ち受け中 + アドレス変化 + 新しい方で失敗: 何も待ち受けず link.txt も無い。次の見回りで成功すれば戻る", function()
    local m, s = started()
    setAddress("172.20.10.4")
    world.port = 0
    check()
    eq(s.running, false); eq(live(), nil); eq(readLink(), nil)
    world.port = 50123
    check()
    eq(live().interface, "172.20.10.4")
    eq(readLink()[4], "172.20.10.4")
    m.stop()
end)

test("notify.check", "異常系", "見回り (タイマー) の中で待ち受けの作成が例外でも、次の見回りでやり直して待ち受ける", function()
    reset(); cleanDir()
    local m = load()
    m.start(function() end)
    setAddress(ADDR)
    world.fail.httpserverNew = 1
    check()
    eq(world.timerErrors, 1, "1 回目は例外")
    eq(live(), nil)
    check()
    ok(live(), "2 回目で待ち受ける")
    m.stop()
end)

------------------------------------------------------------------------
-- start / stop
------------------------------------------------------------------------
test("notify.start", "状態遷移", "start → start: 2 回目は無視 (タイマーも合言葉も増えない)。【現状仕様として固定】2 回目の受け取り先も無視", function()
    local m, s, tok, h = started()
    local timers = #world.timers
    local second = {}
    m.start(function(n) second[#second + 1] = n end)
    eq(#world.timers, timers); eq(#world.servers, 1); eq(readLink()[3], tok)
    eq(call(s, "POST", "/notify", h, GOOD), 200)
    eq(#world.notices, 1, "最初の受け取り先に渡る")
    eq(#second, 0)
    m.stop()
end)

test("notify.start", "状態遷移", "stop → stop・start 前の stop は何も壊さない。stop → start で合言葉が新しくなり、古い合言葉は 401", function()
    reset(); cleanDir()
    local m0 = load()
    m0.stop()   -- start 前
    local m, s, tok = started()
    m.stop(); m.stop()
    eq(live(), nil); eq(readLink(), nil)
    for _, t in ipairs(world.timers) do eq(t.active, false) end
    m.start(function(n) world.notices[#world.notices + 1] = n end)
    local s2 = live()
    local tok2 = readLink()[3]
    ok(tok2 ~= tok, "合言葉が変わる")
    ok(#tok2 == 32 and tok2:match("^[0-9a-f]+$"), "32 桁の小文字 16 進")
    eq(s2.wsPath, "/events?token=" .. tok2)
    eq(call(s2, "POST", "/notify", { ["X-Zero-Reach-Token"] = tok, ["X-Zero-Reach-Version"] = "1" }, GOOD), 401)
    eq(call(s2, "POST", "/notify", { ["X-Zero-Reach-Token"] = tok2, ["X-Zero-Reach-Version"] = "1" }, GOOD), 200)
    eq(s.running, false)
    m.stop()
end)

test("notify.start", "状態遷移", "【現状仕様として固定】stop の後も handle (検査用に外に出した関数) は古い合言葉で 200 を返す (待ち受けは止まっているので外からは届かない)", function()
    local m, _, tok = started()
    m.stop()
    local _, code = m.handle("POST", "/notify", { ["X-Zero-Reach-Token"] = tok, ["X-Zero-Reach-Version"] = "1" }, GOOD)
    eq(code, 200)
    eq(#world.notices, 1)
end)

test("notify.start", "境界値", "見回りは 10 秒、ping は 20 秒ごと。stop で両方止まる", function()
    local m = started()
    local secs = {}
    for _, t in ipairs(world.timers) do secs[#secs + 1] = t.sec end
    table.sort(secs)
    eq(secs, { 10, 20 })
    m.stop()
    for _, t in ipairs(world.timers) do eq(t.active, false) end
end)

test("notify.start", "異常系", "start の中で待ち受けの作成が例外でも start は例外を外 (init.lua) へ漏らさず、次の見回りでやり直す", function()
    reset(); cleanDir()
    setAddress(ADDR)
    world.fail.httpserverNew = 1
    local m = load()
    local okStart, err = pcall(m.start, function() end)
    ok(okStart, "start から例外が漏れた: " .. tostring(err))
    check()
    ok(live(), "次の見回りで待ち受ける")
    m.stop()
end)

test("notify.start", "異常系", "start の中で setInterface が例外でも start は例外を漏らさず、次の見回りでやり直す", function()
    reset(); cleanDir()
    setAddress(ADDR)
    world.fail.setInterface = 1
    local m = load()
    local okStart, err = pcall(m.start, function() end)
    ok(okStart, "start から例外が漏れた: " .. tostring(err))
    check()
    ok(live(), "次の見回りで待ち受ける")
    m.stop()
end)

------------------------------------------------------------------------
-- link.txt
------------------------------------------------------------------------
test("notify.link", "同値分割", "link.txt は 4 行ちょうど (末尾改行あり)。書きかけの .tmp は残らない。既存のフォルダの権限も 700 に直す", function()
    reset(); cleanDir()
    os.execute(string.format('/bin/mkdir -p "%s" && /bin/chmod 755 "%s"', DIR, DIR))
    -- 前回落ちた時の書きかけが残っていても上書きして差し替える
    local f = assert(io.open(LINK .. ".tmp", "w")); f:write("old garbage\n"); f:close()
    setAddress(ADDR)
    local m = load()
    m.start(function() end)
    local _, raw = readLink()
    local tok = raw:match("^zero%-reach%-notify http 1\n50123\n(%x+)\n192%.168%.11%.3\n$")
    ok(tok and #tok == 32, "中身: " .. string.format("%q", raw:gsub("%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x%x", "<token>")))
    eq(readFile(LINK .. ".tmp"), nil, ".tmp が残らない")
    local p = io.popen('/usr/bin/stat -f %Lp "' .. DIR .. '"')
    eq(p:read("l"), "700")
    p:close()
    m.stop()
    eq(readLink(), nil)
end)

test("notify.link", "異常系", "link.txt が書けない (.tmp の場所にフォルダがある) → ログを 1 行残し、落ちない。【現状仕様として固定】待ち受けは続き、同じアドレスの間は書き直しを試さない", function()
    reset(); cleanDir()
    os.execute(string.format('/bin/mkdir -p "%s/link.txt.tmp"', DIR))
    setAddress(ADDR)
    local m = load()
    m.start(function() end)
    eq(world.logs, { "[notify] cannot write " .. LINK, "[notify] listening on " .. ADDR .. ":50123" })
    eq(readLink(), nil)
    ok(live(), "待ち受けは続く")
    os.execute(string.format('/bin/rm -rf "%s/link.txt.tmp"', DIR))
    check(); check()
    eq(readLink(), nil, "書けるようになっても同じアドレスの間は書かない")
    m.stop()
    cleanDir()
end)

------------------------------------------------------------------------
-- 小窓を押した時 (Tsuzuri を前に出す)
------------------------------------------------------------------------
local function clickWith(apps)
    local m, s, _, h = started()
    world.apps = apps
    eq(call(s, "POST", "/notify", h, GOOD), 200)
    world.events = {}
    world.notices[1].onClick()
    m.stop()
    return world.events
end

test("notify.click", "判定表", "前に出す窓: bundle (Parallels の Windows アプリか) × 題 (末尾が Tsuzuri か) の判定表", function()
    local W = "com.parallels.winapp.abc"
    local rows = {
        { nil, "Tsuzuri", false, "bundleID nil" },
        { "", "Tsuzuri", false, "bundleID 空" },
        { "com.example.app", "Tsuzuri", false, "Mac のアプリ" },
        { "com.parallels.winappX.abc", "Tsuzuri", false, "winapp の直後が . でない" },
        { "xcom.parallels.winapp.abc", "Tsuzuri", false, "先頭が違う" },
        { "com.parallels.winapp.", "Tsuzuri", true, "prefix ちょうど" },
        { W, "Tsuzuri", true, "題がちょうど Tsuzuri" },
        { W, "セッション — Tsuzuri", true, "末尾が Tsuzuri" },
        { W, "Tsuzuri  \0\0", true, "末尾の空白と NUL は落とす" },
        { W, "Tsuzuri\t\r\n", true, "末尾の制御文字も落とす" },
        { W, "Tsuzuri - メモ", false, "Tsuzuri で終わらない" },
        { W, "tsuzuri", false, "小文字" },
        { W, "TSUZURI", false, "大文字" },
        { W, "Tsuzur", false, "6 文字" },
        { W, "Ｔｓｕｚｕｒｉ", false, "全角" },
        { W, "", false, "題が空" },
        { W, nil, false, "題が nil" },
        { W, "MyTsuzuri", true, "【現状仕様として固定】語の途中から Tsuzuri でも当たる" },
    }
    for _, r in ipairs(rows) do
        local events = clickWith({ fakeApp({ bundle = r[1], wins = { { title = r[2] } } }) })
        if r[3] then
            eq(events, { "focus " .. tostring(r[2]), "raise " .. tostring(r[2]) }, r[4])
        else
            eq(events, {}, r[4])
        end
    end
end)

test("notify.click", "判定表", "hide 中 × 最小化中 の 4 通り: 戻す操作は要る物だけ、順は unhide → unminimize → focus → raise", function()
    local W = "com.parallels.winapp.abc"
    local rows = {
        { false, false, { "focus Tsuzuri", "raise Tsuzuri" } },
        { true, false, { "unhide " .. W, "focus Tsuzuri", "raise Tsuzuri" } },
        { false, true, { "unminimize Tsuzuri", "focus Tsuzuri", "raise Tsuzuri" } },
        { true, true, { "unhide " .. W, "unminimize Tsuzuri", "focus Tsuzuri", "raise Tsuzuri" } },
    }
    for _, r in ipairs(rows) do
        eq(clickWith({ fakeApp({ bundle = W, hidden = r[1], wins = { { title = "Tsuzuri", minimized = r[2] } } }) }), r[3],
            "hidden=" .. tostring(r[1]) .. " minimized=" .. tostring(r[2]))
    end
end)

test("notify.click", "同値分割", "当たる窓が複数あっても前に出すのは最初の 1 枚だけ (アプリの順 → 窓の順)", function()
    local W = "com.parallels.winapp."
    local events = clickWith({
        fakeApp({ bundle = W .. "a", wins = { { title = "メモ" }, { title = "一 Tsuzuri" }, { title = "二 Tsuzuri" } } }),
        fakeApp({ bundle = W .. "b", wins = { { title = "三 Tsuzuri" } } }),
    })
    eq(events, { "focus 一 Tsuzuri", "raise 一 Tsuzuri" })
end)

test("notify.click", "状態遷移", "待ち受けが止まった後に小窓を押すと、前に出すだけで click は送らない", function()
    local m, s, _, h = started()
    world.apps = { fakeApp({ bundle = "com.parallels.winapp.a", wins = { { title = "Tsuzuri" } } }) }
    eq(call(s, "POST", "/notify", h, body({ id = string.rep("a", 32), kind = "mail", title = "t", text = "x" })), 200)
    m.stop()
    world.events = {}
    world.notices[1].onClick()
    eq(world.events, { "focus Tsuzuri", "raise Tsuzuri" })
end)

test("notify.click", "状態遷移", "アドレスが変わって張り直した後に押すと、新しい待ち受けから送る", function()
    local m, s, _, h = started()
    eq(call(s, "POST", "/notify", h, body({ id = string.rep("b", 32), kind = "mail", title = "t", text = "x" })), 200)
    local sent = {}
    setAddress("172.20.10.4")
    check()
    local s2 = live()
    function s2:send(msg) sent[#sent + 1] = msg end
    function s:send() error("古い待ち受けから送った") end
    world.notices[1].onClick()
    eq(sent, { '{"type":"click","id":"' .. string.rep("b", 32) .. '"}' })
    m.stop()
end)

test("notify.timer", "状態遷移", "ping は待ち受け中だけ送る (停止中・アドレス消失中は送らない、戻れば再開)", function()
    local m = started()
    world.events = {}
    tick(20)
    eq(world.events, { 'send {"type":"ping"}' })
    setAddress(nil); check()
    world.events = {}
    tick(20)
    eq(world.events, {})
    setAddress(ADDR); check()
    tick(20)
    eq(world.events, { 'send {"type":"ping"}' })
    m.stop()
end)

------------------------------------------------------------------------
-- ボタン (actions): 形の確かめ・押した後の知らせ・ack 待ち
------------------------------------------------------------------------
local AID = string.rep("c", 32)
local ALLOW = { id = "allow", title = "許可（今回だけ）" }
local DENY = { id = "deny", title = "拒否" }

local function withActions(actions, id)
    return body({ id = id == nil and AID or id or nil, kind = "claude", title = "許可待ち: 会話", text = "Bash", actions = actions })
end

local function buttonTitles(n)
    if not n.actions then return nil end
    local r = {}
    for i, a in ipairs(n.actions) do r[i] = a.title end
    return r
end

test("notify.actions", "同値分割", "正しい actions (1〜2 個) はボタンとして渡す。actions が無い通知は今までどおりボタン無し", function()
    local m, s, _, h = started()
    eq(call(s, "POST", "/notify", h, withActions({ ALLOW, DENY })), 200)
    eq(buttonTitles(world.notices[1]), { "許可（今回だけ）", "拒否" }, "送られた順に、字はそのまま")
    eq(call(s, "POST", "/notify", h, withActions({ DENY })), 200)
    eq(buttonTitles(world.notices[2]), { "拒否" }, "1 個でもよい")
    eq(call(s, "POST", "/notify", h, body({ id = AID, kind = "claude", title = "t", text = "x" })), 200)
    eq(world.notices[3].actions, nil, "actions が無ければボタン無し")
    eq(world.sounds, 3)
    m.stop()
end)

test("notify.actions", "境界値", "形の違う actions は全部捨ててボタン無しで出す (400 にはしない)。id・title の長さは境界で分かれる", function()
    local m, s, _, h = started()
    local function ttl(n) return string.rep("字", n) end
    local cases = {
        -- { 説明, actions, 通知の id (nil なら AID), ボタンが付くか }
        { "id 16 字", { { id = string.rep("a", 16), title = "t" } }, nil, true },
        { "id 1 字", { { id = "a", title = "t" } }, nil, true },
        { "title 10 字 (多バイト)", { { id = "a", title = ttl(10) } }, nil, true },
        { "title 1 字", { { id = "a", title = "x" } }, nil, true },
        { "id 17 字", { { id = string.rep("a", 17), title = "t" } }, nil, false },
        { "id 空", { { id = "", title = "t" } }, nil, false },
        { "id 大文字", { { id = "Allow", title = "t" } }, nil, false },
        { "id 数字入り", { { id = "allow2", title = "t" } }, nil, false },
        { "id 記号入り", { { id = "al_low", title = "t" } }, nil, false },
        { "id が数", { { id = 1, title = "t" } }, nil, false },
        { "id 無し", { { title = "t" } }, nil, false },
        { "id 重複", { { id = "a", title = "t" }, { id = "a", title = "u" } }, nil, false },
        { "title 11 字", { { id = "a", title = ttl(11) } }, nil, false },
        { "title 空", { { id = "a", title = "" } }, nil, false },
        { "title が数", { { id = "a", title = 1 } }, nil, false },
        { "title 無し", { { id = "a" } }, nil, false },
        { "片方だけ正しい", { ALLOW, { id = "DENY", title = "拒否" } }, nil, false },
        { "3 個", { ALLOW, DENY, { id = "later", title = "後で" } }, nil, false },
        { "0 個", {}, nil, false },
        { "物 (配列でない)", { allow = ALLOW }, nil, false },
        { "要素が文字列", { "allow" }, nil, false },
        { "actions が文字列", "allow", nil, false },
        { "actions が数", 2, nil, false },
        { "通知の id 無し", { ALLOW }, false, false },
        { "通知の id 31 字", { ALLOW }, string.rep("c", 31), false },
    }
    for i, cs in ipairs(cases) do
        eq(call(s, "POST", "/notify", h, withActions(cs[2], cs[3])), 200, cs[1] .. ": 答え")
        local n = world.notices[i]
        ok(n, cs[1] .. ": 通知は出す")
        eq(n.actions ~= nil, cs[4], cs[1] .. ": ボタン")
    end
    -- title の 1 字は UTF-8 の文字で数える。壊れた UTF-8 は捨てる
    eq(call(s, "POST", "/notify", h, withActions({ { id = "a", title = "\255" } })), 200)
    eq(world.notices[#world.notices].actions, nil, "壊れた UTF-8 の title")
    m.stop()
end)

test("notify.actions", "状態遷移", "ボタンを押す → action を 1 回送る (窓は前に出さない) → 3 秒のうちに ack → 何も出さない", function()
    local m, s, _, h = started()
    world.apps = { fakeApp({ bundle = "com.parallels.winapp.u.h", wins = { { title = "x — Tsuzuri" } } }) }
    call(s, "POST", "/notify", h, withActions({ ALLOW, DENY }))
    world.events = {}
    world.notices[1].actions[2].fn()
    eq(world.events, { 'send {"type":"action","id":"' .. AID .. '","action":"deny"}' }, "送るだけで、窓には触らない")
    eq(#world.after, 1); eq(world.after[1].sec, 3, "ack を 3 秒待つ")
    eq(s.wsFn('{"type":"ack","id":"' .. AID .. '"}'), "", "答えは空")
    eq(world.after[1].active, false, "ack で待つのをやめる")
    world.after[1].fire()
    eq(#world.notices, 1, "届かなかったは出さない")
    m.stop()
end)

test("notify.actions", "状態遷移", "ack が来ないまま 3 秒 → 「Tsuzuri に届かなかった」を出す。ログは決まった 1 行だけ。押すと Tsuzuri を前に出すだけ", function()
    local m, s, _, h = started()
    call(s, "POST", "/notify", h, withActions({ ALLOW }))
    local before = #world.logs
    world.notices[1].actions[1].fn()
    world.after[1].fire()
    eq(#world.notices, 2)
    local n = world.notices[2]
    eq(n.kind, "claude"); eq(n.title, "Tsuzuri に届かなかった")
    ok(n.text:find("答えていません"), "許可に答えていないと分かる")
    eq(n.actions, nil, "ボタンは付けない")
    eq(logsSince(before), { "[notify] no ack for an action" })
    world.apps = { fakeApp({ bundle = "com.parallels.winapp.u.h", wins = { { title = "x — Tsuzuri" } } }) }
    world.events = {}
    n.onClick()
    eq(world.events, { "focus x — Tsuzuri", "raise x — Tsuzuri" }, "click は送らない")
    m.stop()
end)

test("notify.actions", "異常系", "違う ack (知らない id・形違い・壊れた JSON・ack 以外・2 回目) は読み捨てて空を返す。待ちは続く", function()
    local m, s, _, h = started()
    call(s, "POST", "/notify", h, withActions({ ALLOW }))
    world.notices[1].actions[1].fn()
    local t = world.after[1]
    for _, msg in ipairs({ '{"type":"ack","id":"' .. string.rep("d", 32) .. '"}', '{"type":"ack"}',
                           '{"type":"ack","id":1}', '{"type":"click","id":"' .. AID .. '"}',
                           '["ack"]', '"ack"', "not json", "", '{"type":"ACK","id":"' .. AID .. '"}' }) do
        eq(s.wsFn(msg), "", msg)
        eq(t.active, true, msg .. ": まだ待つ")
    end
    eq(s.wsFn('{"type":"ack","id":"' .. AID .. '"}'), "")
    eq(t.active, false)
    eq(s.wsFn('{"type":"ack","id":"' .. AID .. '"}'), "", "2 回目も落ちない")
    m.stop()
end)

test("notify.actions", "異常系", "待ち受けていない時に押す → 何も送らず (ためない)、3 秒後に届かなかったを出す。後でつながっても送らない", function()
    local m, s, _, h = started()
    call(s, "POST", "/notify", h, withActions({ ALLOW }))
    setAddress(nil); check()
    world.events = {}
    world.notices[1].actions[1].fn()
    eq(world.events, {}, "送らない")
    world.after[1].fire()
    eq(world.notices[2].title, "Tsuzuri に届かなかった")
    setAddress(ADDR); check()
    tick(20)
    eq(world.events, { 'send {"type":"ping"}' }, "つながり直しても action は送らない")
    m.stop()
end)

test("notify.actions", "状態遷移", "stop で ack 待ちも止める (止めた後に届かなかったは出ない)", function()
    local m, s, _, h = started()
    call(s, "POST", "/notify", h, withActions({ ALLOW }))
    world.notices[1].actions[1].fn()
    m.stop()
    eq(world.after[1].active, false)
end)

test("notify.actions", "安全", "ボタン付きの通知でも、ログに題・本文・ボタンの字を出さない", function()
    local m, s, _, h = started()
    local before = #world.logs
    call(s, "POST", "/notify", h, withActions({ ALLOW, DENY }))
    world.notices[1].actions[1].fn()
    world.after[1].fire()
    for _, l in ipairs(logsSince(before)) do
        ok(not l:find("許可") and not l:find("拒否") and not l:find("Bash") and not l:find(AID), "ログ: " .. l)
    end
    m.stop()
end)

T.run("notify (防御)")
