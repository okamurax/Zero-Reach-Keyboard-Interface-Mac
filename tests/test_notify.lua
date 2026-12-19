-- 通知の受け口 (hammerspoon/notify.lua) の検査。小さな偽 hs の上で本物の notify.lua を動かす。
-- link.txt を HOME の下に書くので、tests/run.sh が HOME を一時フォルダにして回す。
--
--   HOME=$(mktemp -d) /opt/homebrew/opt/lua@5.4/bin/lua5.4 tests/test_notify.lua

local here = arg[0]:match("^(.*)/[^/]*$") or "."
local HOME = os.getenv("HOME")
assert(HOME and HOME:find("^/var/folders/") or HOME:find("^/tmp/") or HOME:find("^/private/"),
    "本物の HOME で回さない (tests/run.sh から回す)")
local LINK = HOME .. "/Library/Application Support/ZeroReachNotify/link.txt"

------------------------------------------------------------------------
-- 偽 hs
------------------------------------------------------------------------
local world
local function reset()
    world = { address = nil, servers = {}, timers = {}, logs = {}, sounds = 0, notices = {}, apps = {}, events = {} }
end

-- 偽のアプリと窓。前に出した・送ったの順を world.events に残す
local function fakeApp(bundle, titles, hidden)
    local a = { hidden = hidden }
    a.wins = {}
    for _, t in ipairs(titles) do
        local w = { name = t, minimized = true }
        a.wins[#a.wins + 1] = setmetatable(w, { __index = {
            title = function(self) return self.name end,
            isMinimized = function(self) return self.minimized end,
            unminimize = function(self) self.minimized = false end,
            focus = function(self) world.events[#world.events + 1] = "focus " .. self.name end,
            raise = function() end,
        } })
    end
    return setmetatable(a, { __index = {
        bundleID = function() return bundle end,
        allWindows = function(self) return self.wins end,
        isHidden = function(self) return self.hidden end,
        unhide = function(self) self.hidden = false end,
    } })
end

-- JSON は決まった文字列だけ読める偽物 (読めない物は本物と同じく例外)
local JSON = {
    ['{"id":"1","kind":"mail","title":"件名","text":"本文","extra":1}'] =
        { id = "1", kind = "mail", title = "件名", text = "本文", extra = 1 },
    ['{"kind":"fax","title":"t","text":"x"}'] = { kind = "fax", title = "t", text = "x" },
    ['{"kind":"mail","title":"t"}'] = { kind = "mail", title = "t" },
    ['[1]'] = { 1 },
    ['{"id":"0123456789abcdefABCDEF0123456789","kind":"mail","title":"t","text":"x"}'] =
        { id = "0123456789abcdefABCDEF0123456789", kind = "mail", title = "t", text = "x" },
    ['{"id":"0123456789abcdef0123456789abcde\\"","kind":"mail","title":"t","text":"x"}'] =
        { id = '0123456789abcdef0123456789abcde"', kind = "mail", title = "t", text = "x" },
    ['{"kind":"claude","title":"許可待ち: 会話","text":"Claude needs your permission to use Bash"}'] =
        { kind = "claude", title = "許可待ち: 会話", text = "Claude needs your permission to use Bash" },
}

local Server = {}
Server.__index = Server
function Server:setInterface(a) self.interface = a; return self end
function Server:maxBodySize(n) self.maxBody = n; return self end
function Server:setCallback(fn) self.fn = fn; return self end
function Server:start() self.running = true; return self end
function Server:stop() self.running = false; return self end
function Server:getPort() return world.failListen and 0 or 50123 end
function Server:websocket(path, fn) self.wsPath = path; self.wsFn = fn; return self end
function Server:send(msg)
    world.events[#world.events + 1] = "send " .. msg
    return self
end

hs = {
    printf = function(fmt, ...) world.logs[#world.logs + 1] = string.format(fmt, ...) end,
    json = { decode = function(s)
        local v = JSON[s]
        if not v then error("bad json: " .. s) end
        return v
    end },
    sound = { getByName = function(name)
        assert(name == "Glass")
        return { play = function() world.sounds = world.sounds + 1 end }
    end },
    -- 主な口は en0 として、world.address がそのアドレス (nil ならネットワークが無い)
    network = {
        primaryInterfaces = function() return world.address and "en0" or false, false end,
        interfaceDetails = function(name)
            assert(name == "en0")
            return { IPv4 = { Addresses = { world.address } } }
        end,
    },
    httpserver = { new = function(ssl, bonjour)
        assert(ssl == false and bonjour == false, "HTTPS も Bonjour も使わない")
        local s = setmetatable({}, Server)
        world.servers[#world.servers + 1] = s
        return s
    end },
    application = { runningApplications = function() return world.apps end },
    timer = { doEvery = function(sec, fn)
        local t = { sec = sec, fn = fn, active = true }
        function t.stop() t.active = false end
        world.timers[#world.timers + 1] = t
        return t
    end },
}

local function load()
    package.loaded.notify = nil
    -- ZR_HS_DIR: 変異検査 (tests/mutate_hs.py) が写しのフォルダを指す。普段は未設定
    package.path = (os.getenv("ZR_HS_DIR") or (here .. "/../hammerspoon")) .. "/?.lua;" .. package.path
    return require("notify")
end

local function tick() for _, t in ipairs(world.timers) do if t.active then t.fn() end end end

local function readLink()
    local f = io.open(LINK, "r")
    if not f then return nil end
    local lines = {}
    for l in f:lines() do lines[#lines + 1] = l end
    f:close()
    return lines
end

local function live()
    for _, s in ipairs(world.servers) do if s.running then return s end end
end

local function post(s, headers, body, path)
    local text, code = s.fn("POST", path or "/notify", headers, body)
    return code, text
end

------------------------------------------------------------------------
-- 検査の道具
------------------------------------------------------------------------
local tests, failures = {}, 0
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end
local function eq(got, want, what)
    if got ~= want then
        error(string.format("%s: 期待 %s / 実際 %s", what or "値", tostring(want), tostring(got)), 2)
    end
end
local function ok(cond, what) if not cond then error((what or "条件") .. " が成り立たない", 2) end end

local GOOD = '{"id":"1","kind":"mail","title":"件名","text":"本文","extra":1}'

local function started()
    reset()
    os.remove(LINK)
    world.address = "192.168.11.3"
    local m = load()
    m.start(function(n) world.notices[#world.notices + 1] = n end)
    local s = live()
    local link = readLink()
    return m, s, link, { ["x-zero-reach-token"] = link[3], ["X-Zero-Reach-Version"] = "1" }
end

------------------------------------------------------------------------
-- 検査
------------------------------------------------------------------------
test("Mac の今の主なアドレスだけで待ち受け、link.txt にポート・合言葉・アドレスを書く", function()
    local m, s, link = started()
    ok(s, "待ち受けている")
    eq(s.interface, "192.168.11.3", "全部の口では待ち受けない")
    eq(#link, 4)
    eq(link[1], "zero-reach-notify http 1")
    eq(link[2], "50123")
    ok(link[3]:match("^%x+$") and #link[3] == 32, "合言葉は 32 桁の 16 進")
    eq(link[4], "192.168.11.3")
    local p = io.popen('/usr/bin/stat -f %Lp "' .. HOME .. '/Library/Application Support/ZeroReachNotify"')
    eq(p:read("l"), "700", "フォルダは利用者だけ")
    p:close()
    m.stop()
end)

test("正しい頼みは 200 ok、タスクバーに渡して Glass を鳴らす。知らない項目は読み飛ばす", function()
    local m, s, _, h = started()
    local code, text = post(s, h, GOOD)
    eq(code, 200); eq(text, "ok")
    eq(#world.notices, 1)
    local n = world.notices[1]
    eq(n.kind, "mail"); eq(n.title, "件名"); eq(n.text, "本文")
    eq(n.extra, nil, "知らない項目は渡さない")
    eq(world.sounds, 1)
    eq(post(s, h, '{"kind":"claude","title":"許可待ち: 会話","text":"Claude needs your permission to use Bash"}'), 200,
        "AI ターミナルの許可待ち (claude) も受け取る")
    eq(world.notices[2].kind, "claude")
    m.stop()
end)

test("合言葉違い 401・版違い 409・中身の誤り 400・行き先違い 404。どれも渡さず鳴らさない", function()
    local m, s, link, h = started()
    eq(post(s, { ["X-Zero-Reach-Token"] = "nope", ["X-Zero-Reach-Version"] = "1" }, GOOD), 401)
    eq(post(s, { ["X-Zero-Reach-Version"] = "1" }, GOOD), 401, "合言葉なし")
    eq(post(s, { ["X-Zero-Reach-Token"] = link[3], ["X-Zero-Reach-Version"] = "2" }, GOOD), 409)
    eq(post(s, h, "not json"), 400)
    eq(post(s, h, '{"kind":"fax","title":"t","text":"x"}'), 400, "知らない種類")
    eq(post(s, h, '{"kind":"mail","title":"t"}'), 400, "本文なし")
    eq(post(s, h, "[1]"), 400, "表でない")
    eq(post(s, h, GOOD, "/other"), 404)
    eq(select(1, s.fn("GET", "/notify", h, "")), "not found")
    eq(#world.notices, 0); eq(world.sounds, 0)
    m.stop()
end)

test("ログに題・本文・合言葉を出さない", function()
    local m, s, link, h = started()
    post(s, h, GOOD)
    post(s, { ["X-Zero-Reach-Token"] = "nope", ["X-Zero-Reach-Version"] = "1" }, GOOD)
    post(s, h, "not json")
    for _, l in ipairs(world.logs) do
        ok(not l:find("件名") and not l:find("本文") and not l:find(link[3], 1, true)
            and not l:find("not json"), "ログ: " .. l)
    end
    ok(#world.logs > 0, "断ったことは残す")
    m.stop()
end)

test("アドレスが無い間は待ち受けず link.txt も無い。現れたら始め、消えたら止めて消す", function()
    reset()
    os.remove(LINK)
    local m = load()
    m.start(function() end)
    eq(live(), nil, "ネットワークが無い")
    eq(readLink(), nil)
    world.address = "192.168.11.3"
    tick()
    ok(live(), "現れたら待ち受ける")
    ok(readLink(), "link.txt を書く")
    world.address = nil
    tick()
    eq(live(), nil, "消えたら止める")
    eq(readLink(), nil, "link.txt も消す")
    m.stop()
end)

test("アドレスが変わったら古い待ち受けを止め、新しいアドレスで張り直して link.txt を書き直す", function()
    local m, s = started()
    world.address = "172.20.10.4"
    tick()
    eq(s.running, false, "古い待ち受けは止める")
    local now = live()
    ok(now and now ~= s, "張り直す")
    eq(now.interface, "172.20.10.4")
    eq(readLink()[4], "172.20.10.4")
    tick()
    eq(live(), now, "変わらなければ張り直さない")
    m.stop()
end)

test("待ち受けに失敗したら link.txt を書かず、次の見回りで試し直す", function()
    reset()
    os.remove(LINK)
    world.address = "192.168.11.3"
    world.failListen = true
    local m = load()
    m.start(function() end)
    eq(live(), nil)
    eq(readLink(), nil)
    world.failListen = false
    tick()
    ok(live(), "試し直して待ち受ける")
    m.stop()
end)

local ID = "0123456789abcdefABCDEF0123456789"
local WITH_ID = '{"id":"' .. ID .. '","kind":"mail","title":"t","text":"x"}'
local CLICK = 'send {"type":"click","id":"' .. ID .. '"}'
local TSUZURI_TITLE = "セッション — Tsuzuri \0"

test("WebSocket の行き先は /events?token=合言葉。普通の GET /events は 404", function()
    local m, s, link, h = started()
    eq(s.wsPath, "/events?token=" .. link[3])
    eq(s.wsFn("anything"), "", "Tsuzuri から何か来ても答えは空")
    eq(select(2, s.fn("GET", "/events", h, "")), 404)
    m.stop()
end)

test("小窓を押すと Tsuzuri の窓を前に出してから click を送る。ほかの窓には触らない", function()
    local m, s, _, h = started()
    local tsuzuri = fakeApp("com.parallels.winapp.uuid.hash1", { "ログ", TSUZURI_TITLE }, true)
    world.apps = {
        fakeApp("com.example.browser", { "Tsuzuri" }),                 -- Mac のアプリは対象外
        fakeApp("com.parallels.winapp.uuid.hash2", { "Tsuzuri メモ" }), -- 題が Tsuzuri で終わらない
        tsuzuri,
    }
    eq(post(s, h, WITH_ID), 200)
    world.notices[1].onClick()
    eq(#world.events, 2)
    eq(world.events[1], "focus " .. TSUZURI_TITLE, "先に前に出す")
    eq(world.events[2], CLICK, "そのあと id だけ送る")
    eq(tsuzuri.hidden, false, "隠れていたら戻す")
    eq(tsuzuri.wins[2].minimized, false, "しまわれていたら戻す")
    m.stop()
end)

test("Tsuzuri の窓が無くても click は送る。id が無い・形が違う通知は前に出すだけ", function()
    local m, s, _, h = started()
    eq(post(s, h, WITH_ID), 200)
    world.notices[1].onClick()
    eq(world.events[1], CLICK)
    world.apps = { fakeApp("com.parallels.winapp.uuid.hash1", { TSUZURI_TITLE }) }
    world.events = {}
    post(s, h, GOOD)   -- id が 1 文字
    post(s, h, '{"id":"0123456789abcdef0123456789abcde\\"","kind":"mail","title":"t","text":"x"}')   -- 32 文字だが英数字でない
    world.notices[2].onClick()
    world.notices[3].onClick()
    eq(#world.events, 2)
    eq(world.events[1], "focus " .. TSUZURI_TITLE)
    eq(world.events[2], "focus " .. TSUZURI_TITLE)
    m.stop()
end)

test("待ち受けている間だけ 20 秒ごとに ping を送る", function()
    local m, s = started()
    local ping
    for _, t in ipairs(world.timers) do if t.sec == 20 then ping = t end end
    ok(ping, "20 秒の見回りがある")
    ping.fn()
    eq(world.events[1], 'send {"type":"ping"}')
    world.address = nil
    tick()
    eq(live(), nil)
    world.events = {}
    ping.fn()
    eq(#world.events, 0, "待ち受けていなければ送らない")
    m.stop()
    eq(ping.active, false, "stop で止める")
end)

test("stop で待ち受けと見回りを止め、link.txt を消す", function()
    local m = started()
    m.stop()
    eq(live(), nil)
    eq(readLink(), nil)
    for _, t in ipairs(world.timers) do ok(not t.active, "見回りが残らない") end
end)

------------------------------------------------------------------------
-- 実行
------------------------------------------------------------------------
for _, t in ipairs(tests) do
    local okRun, err = xpcall(t.fn, debug.traceback)
    if okRun then
        io.write("ok   ", t.name, "\n")
    else
        failures = failures + 1
        io.write("FAIL ", t.name, "\n     ", tostring(err):gsub("\n", "\n     "), "\n")
    end
end
io.write(string.format("notify: %d 件中 %d 件失敗\n", #tests, failures))
os.exit(failures == 0 and 0 or 1)
