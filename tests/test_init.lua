-- hammerspoon/init.lua の検査。偽 hs (tests/hs_fake.lua) の上で本物の init.lua を読み込み、
-- 登録されたホットキー・eventtap・タイマーのコールバックを直接動かして結果を見る。
-- taskbar / notify は既定で作り物に差し替える (package.preload)。本物と組み合わせる検査はその旨を書く。
-- notify の本物を読む検査があるので HOME は一時フォルダにして回す:
--
--   HOME=$(mktemp -d) /opt/homebrew/opt/lua@5.4/bin/lua5.4 tests/test_init.lua

local here = arg[0]:match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local F = require("hs_fake")
local T = require("lua_test")
local test, eq, ok = T.test, T.eq, T.ok
local HS_DIR = os.getenv("ZR_HS_DIR") or (here .. "/../hammerspoon")
local HOME = os.getenv("HOME")
assert(HOME and (HOME:find("^/var/folders/") or HOME:find("^/tmp/") or HOME:find("^/private/")),
    "本物の HOME で回さない (HOME=$(mktemp -d) を付ける)")

------------------------------------------------------------------------
-- 作り物の taskbar / notify
------------------------------------------------------------------------
local function stubTaskbar()
    local tb = { BAR_H = 43, starts = 0, stops = 0, refreshes = 0, age = 0, pushed = {} }
    function tb.start() tb.starts = tb.starts + 1; if tb.failStart then error("stub start failed") end end
    function tb.stop() tb.stops = tb.stops + 1; if tb.failStop then error("stub stop failed") end end
    function tb.requestRefresh() tb.refreshes = tb.refreshes + 1 end
    function tb.secondsSinceRefresh() return tb.age end
    function tb.pushNotice(n) tb.pushed[#tb.pushed + 1] = n end
    function tb.windows() return tb.wins or {} end   -- バーに出している窓 (検査ごとに wins で与える)
    return tb
end

local function stubNotify()
    local nt = { starts = {}, stops = 0 }
    function nt.start(fn) nt.starts[#nt.starts + 1] = fn end
    function nt.stop() nt.stops = nt.stops + 1 end
    return nt
end

-- 画面: 主画面 (id 1) はメニューバー 25px
local PRIMARY = { id = 1, full = { x = 0, y = 0, w = 1920, h = 1080 }, vis = { x = 0, y = 25, w = 1920, h = 1055 } }

-- init.lua を読み込む。opts.screens = { {id=, full=, vis=}, ... } (省略時は主画面 1 枚)
local function boot(opts)
    opts = opts or {}
    F.reset()
    local w = F.world()
    for _, s in ipairs(opts.screens or { PRIMARY }) do F.addScreen(s.id, s.full, s.vis) end
    w.primary = opts.primary or 1
    if opts.before then opts.before(w) end
    local tb, nt
    if not opts.realTaskbar then tb = stubTaskbar() end
    if not opts.realNotify then nt = stubNotify() end
    local okLoad, err = F.loadInit(HS_DIR, { taskbar = tb, notify = nt })
    return tb, nt, okLoad, err
end

local function actions(kind)
    local r = {}
    for _, a in ipairs(F.world().actions) do if not kind or a[1] == kind then r[#r + 1] = a end end
    return r
end

-- 移動先の枠 (メニューバーとタスクバー 43 + 余白 8 を除く)
local function target(full, vis, dockw)
    local mb = vis.y - full.y
    return { x = full.x, y = full.y + mb, w = full.w - (dockw or 0), h = full.h - mb - 43 - 8 }
end

local function focusWindow(frame, extra)
    local spec = { app = F.newApp({ bundle = "com.example.a", name = "A" }), id = 77, title = "w", screen = 1, frame = frame }
    for k, v in pairs(extra or {}) do spec[k] = v end
    local win = F.addWindow(spec)
    F.world().focused = win
    return win
end

------------------------------------------------------------------------
-- 読み込み
------------------------------------------------------------------------
test("init.load", "同値分割", "読み込むと: アニメーション 0、reload の URL、taskbar → notify の順に開始、ホットキー 7 個、eventtap、監視 2 本、終了処理", function()
    local tb, nt, okLoad, err = boot()
    ok(okLoad, tostring(err))
    local w = F.world()
    eq(hs.window.animationDuration, 0)
    eq(tb.starts, 1)
    eq(#nt.starts, 1); ok(nt.starts[1] == tb.pushNotice, "notify には taskbar.pushNotice を渡す")
    local names = {}
    for _, hk in ipairs(w.hotkeys) do names[#names + 1] = hk.name end
    eq(names, { "f17", "f18", "f19", "f20", "ctrl+alt+cmd+f17", "ctrl+alt+cmd+f19", "ctrl+alt+cmd+f18" })
    eq(#triggerHotkeys, 7)
    eq(#w.taps, 1); eq(w.taps[1].enabled, true)
    eq(w.taps[1].types, { "otherMouseDown", "otherMouseUp", "rightMouseDown", "rightMouseUp" })
    local secs = {}
    for _, t in ipairs(w.timers) do if t.active then secs[#secs + 1] = t.every end end
    table.sort(secs)
    eq(secs, { 1, 30 }, "eventtap の監視 1 秒・タスクバーの監視 30 秒")
    eq(type(hs.shutdownCallback), "function")
    eq(w.logs, {})
    w.urlEvents.reload()
    eq(w.reloads, 1, "hammerspoon://reload で hs.reload")
end)

test("init.load", "異常系", "hs.window.timeout(1) が false → 既定のままだとログに残し、読み込みは続ける", function()
    local _, _, okLoad = boot({ before = function(w) w.windowTimeoutResult = false end })
    ok(okLoad)
    eq(F.world().logs, { "[init] hs.window.timeout(1) failed; AX timeout stays at the system default (~6s)" })
    eq(#triggerHotkeys, 7)
end)

test("init.load", "異常系", "ホットキー 1 個の登録に失敗 → その 1 個だけログに残し、残りは登録して動く", function()
    local tb, _, okLoad = boot({ before = function(w) w.hotkeyFail = { f20 = true } end })
    ok(okLoad)
    eq(F.world().logs, { "[trigger] failed to bind f20 (F13+X 1200x750)" })
    eq(#triggerHotkeys, 6)
    focusWindow({ x = 5, y = 5, w = 100, h = 100 })
    F.pressHotkey("f19")
    eq(tb.refreshes, 1, "ほかのホットキーは動く")
end)

test("init.load", "同値分割", "DownloadsShelf・DragTray: 動いていない方だけ open -g -b で裏で起動、両方動いていれば何もしない", function()
    local SHELF, TRAY = "local.zero-reach.downloads-shelf", "local.zero-reach.drag-tray"
    for _, c in ipairs({ { {}, { SHELF, TRAY } }, { { SHELF }, { TRAY } }, { { TRAY }, { SHELF } }, { { SHELF, TRAY }, {} } }) do
        boot({ before = function(w) for _, id in ipairs(c[1]) do w.running[id] = F.newApp({ bundle = "x" }) end end })
        local got = {}
        for _, t in ipairs(F.world().tasks) do
            eq({ t.path, t.args[1], t.args[2], t.started }, { "/usr/bin/open", "-g", "-b", true })
            got[#got + 1] = t.args[3]
        end
        eq(got, c[2])
    end
end)

test("init.load", "異常系", "notify.start の中の例外 (待ち受けを作れない) で init.lua の残り (ホットキー・中クリック入替・監視) が登録されなくなってはいけない", function()
    -- 本物の notify.lua を読む。待ち受けは作れない (例外) ので link.txt は書かれない
    F.hs.network = {
        primaryInterfaces = function() return "en0", false end,
        interfaceDetails = function() return { IPv4 = { Addresses = { "192.168.11.3" } } } end,
    }
    F.hs.httpserver = { new = function() error("fake: cannot create server") end }
    local _, _, okLoad, err = boot({ realNotify = true })
    F.hs.network, F.hs.httpserver = nil, nil
    ok(okLoad, "init.lua が途中で止まった: " .. tostring(err))
    eq(triggerHotkeys and #triggerHotkeys, 7, "ホットキー")
    ok(mouseSwapWatcher and mouseSwapWatcher:isEnabled(), "中クリック入替")
    ok(taskbarWatchdog, "タスクバーの監視")
end)

test("init.load", "異常系", "taskbar.start の中の例外 (起動時に画面の一覧が取れない) で init.lua の残りが登録されなくなってはいけない", function()
    -- 本物の taskbar.lua を読む。taskbar.lua 自身も「start で例外を出すと init.lua の読み込みが止まる」と書いている
    local _, _, okLoad, err = boot({ realTaskbar = true, before = function(w) w.fail.allScreens = 1 end })
    ok(okLoad, "init.lua が途中で止まった: " .. tostring(err))
    eq(triggerHotkeys and #triggerHotkeys, 7, "ホットキー")
end)

------------------------------------------------------------------------
-- 移動先の画面の選び方 (screenFor) と移動 (moveToDisplay)
------------------------------------------------------------------------
-- 画面の並びごとに、役割 (キー) → 移った先の枠
local L = { id = 2, full = { x = -1920, y = 0, w = 1920, h = 1080 } }
local R = { id = 3, full = { x = 1920, y = 0, w = 2560, h = 1440 } }
local TOP = { id = 4, full = { x = -200, y = -1440, w = 2560, h = 1440 } }
local TOP0 = { id = 5, full = { x = 0, y = -1080, w = 1920, h = 1080 } }   -- 主画面の真上 (x が同じ)
local BELOW = { id = 6, full = { x = 0, y = 1080, w = 1920, h = 1080 } }
local function vis(s) return s.vis or s.full end
local function frameFor(s, dockw) return target(s.full, vis(s), dockw) end

test("init.screenFor", "判定表", "役割 (left/right/center/top) × 画面の並び (1 枚・左・右・上・左右上・下) の判定表", function()
    local layouts = {
        { "主画面だけ", { PRIMARY }, { f17 = PRIMARY, f18 = PRIMARY, f19 = PRIMARY, top = nil } },
        { "左 + 主", { L, PRIMARY }, { f17 = L, f18 = PRIMARY, f19 = PRIMARY, top = nil } },
        { "主 + 右 (背が高い)", { PRIMARY, R }, { f17 = PRIMARY, f18 = R, f19 = PRIMARY, top = nil } },
        { "主 + 上", { PRIMARY, TOP }, { f17 = TOP, f18 = TOP, f19 = PRIMARY, top = TOP } },
        { "左 + 主 + 上 + 右", { L, PRIMARY, TOP, R }, { f17 = L, f18 = R, f19 = PRIMARY, top = TOP } },
        { "主 + 下 (主が一番上)", { PRIMARY, BELOW }, { f17 = PRIMARY, f18 = PRIMARY, f19 = PRIMARY, top = nil } },
    }
    for _, lay in ipairs(layouts) do
        for _, key in ipairs({ "f17", "f18", "f19", "top" }) do
            local tb = boot({ screens = lay[2] })
            local win = focusWindow({ x = 1, y = 1, w = 10, h = 10 })
            F.pressHotkey(key == "top" and "ctrl+alt+cmd+f19" or key)
            local want = lay[3][key]
            local what = lay[1] .. " / " .. key
            if want then
                local f = frameFor(want, key == "f19" and 61 or 0)
                eq(actions("setFrame"), { { "setFrame", 77, f, 0 } }, what)
                eq(tb.refreshes, 1, what .. " requestRefresh")
            else
                eq(actions(), {}, what .. " は何もしない")
                eq(tb.refreshes, 0, what)
            end
            ok(win)
        end
    end
end)

test("init.screenFor", "境界値", "上の画面: 主画面より 1px でも上なら上の画面、同じ高さ (y=0) なら無し", function()
    local up1 = { id = 7, full = { x = 1920, y = -1, w = 1920, h = 1080 } }
    local same = { id = 8, full = { x = 1920, y = 0, w = 1920, h = 1080 } }
    boot({ screens = { PRIMARY, up1 } })
    focusWindow({ x = 1, y = 1, w = 10, h = 10 })
    F.pressHotkey("ctrl+alt+cmd+f19")
    eq(actions("setFrame")[1][3], frameFor(up1), "y=-1 は上")
    boot({ screens = { PRIMARY, same } })
    focusWindow({ x = 1, y = 1, w = 10, h = 10 })
    F.pressHotkey("ctrl+alt+cmd+f19")
    eq(actions(), {}, "y=0 は上ではない")
end)

test("init.screenFor", "判定表", "【現状仕様として固定】左端・右端・上端が同じ画面が 2 枚ある時は allScreens の順で先の物", function()
    -- 主画面の真上 (x も幅も同じ) の画面: 左も右も主画面と同点
    for _, order in ipairs({ { PRIMARY, TOP0 }, { TOP0, PRIMARY } }) do
        for _, key in ipairs({ "f17", "f18" }) do
            boot({ screens = order, primary = 1 })
            focusWindow({ x = 1, y = 1, w = 10, h = 10 })
            F.pressHotkey(key)
            eq(actions("setFrame")[1][3], frameFor(order[1]), key .. " は先に並んだ画面 (id " .. order[1].id .. ")")
        end
    end
    -- 上端が同じ 2 枚
    local t1 = { id = 9, full = { x = -1920, y = -1080, w = 1920, h = 1080 } }
    local t2 = { id = 10, full = { x = 0, y = -1080, w = 1920, h = 1080 } }
    for _, order in ipairs({ { PRIMARY, t1, t2 }, { PRIMARY, t2, t1 } }) do
        boot({ screens = order, primary = 1 })
        focusWindow({ x = 1, y = 1, w = 10, h = 10 })
        F.pressHotkey("ctrl+alt+cmd+f19")
        eq(actions("setFrame")[1][3], frameFor(order[2]))
    end
end)

test("init.screenFor", "境界値", "画面が 1 枚も取れない時はどのキーでも何もしない", function()
    for _, key in ipairs({ "f17", "f18", "f19", "ctrl+alt+cmd+f19" }) do
        local tb = boot({ screens = {} })
        focusWindow({ x = 1, y = 1, w = 10, h = 10 })
        F.pressHotkey(key)
        eq(actions(), {}, key)
        eq(tb.refreshes, 0)
    end
end)

test("init.move", "同値分割", "F13+C (中央) は主画面の幅から Dock 分 61px を引き、メニューバーの下・タスクバー 43 + 8 の上に合わせる", function()
    local tb = boot()
    focusWindow({ x = 100, y = 100, w = 800, h = 600 })
    F.pressHotkey("f19")
    eq(actions("setFrame"), { { "setFrame", 77, { x = 0, y = 25, w = 1859, h = 1004 }, 0 } })
    eq(tb.refreshes, 1)
end)

test("init.move", "境界値", "無駄打ち防止: x・y・w・h のどれも 4px 未満のずれなら動かさない。どれか 1 つでも 4px ずれていれば動かす", function()
    local want = { x = 0, y = 25, w = 1859, h = 1004 }
    for _, dim in ipairs({ "x", "y", "w", "h" }) do
        for _, d in ipairs({ -3.99, 3.99, -4, 4 }) do
            local tb = boot()
            local f = { x = want.x, y = want.y, w = want.w, h = want.h }
            f[dim] = f[dim] + d
            focusWindow(f)
            F.pressHotkey("f19")
            local moved = math.abs(d) >= 4
            eq(#actions("setFrame"), moved and 1 or 0, dim .. " " .. d)
            eq(tb.refreshes, moved and 1 or 0, dim .. " " .. d .. " requestRefresh")
        end
    end
    -- 全部 3.99 ずつずれていても動かさない
    local tb = boot()
    focusWindow({ x = 3.99, y = 28.99, w = 1862.99, h = 1007.99 })
    F.pressHotkey("f19")
    eq(#actions("setFrame"), 0); eq(tb.refreshes, 0)
end)

test("init.move", "境界値", "窓の枠が取れない (nil) 時は比べずに動かす", function()
    local tb = boot()
    focusWindow(nil)
    F.pressHotkey("f19")
    eq(#actions("setFrame"), 1); eq(tb.refreshes, 1)
end)

------------------------------------------------------------------------
-- 前面の対象の選び方 (focusedTarget)
------------------------------------------------------------------------
local function axApp(children)
    local w = F.world()
    local app = F.newApp({ bundle = "com.adobe.bridge", name = "Bridge" })
    w.frontmost = app
    if children ~= false then
        w.axApps[app] = F.newAX({ children = children })
    end
    return app
end

test("init.focusedTarget", "判定表", "前面の窓が無い時の AX の代わり: アプリ無し・AX 無し・子無し・子が空・AXLayoutArea 無しは何もしない、あれば最初の 1 つ", function()
    local rows = {
        { "前面アプリ無し", function() end, nil },
        { "AX 要素が取れない", function() axApp(false) end, nil },
        { "AXChildren が nil", function() axApp(nil) end, nil },
        { "AXChildren が空", function() axApp({}) end, nil },
        { "AXLayoutArea が無い", function() axApp({ F.newAX({ role = "AXGroup", label = "g" }), F.newAX({ role = "AXWindow", label = "w" }) }) end, nil },
        { "2 つ目が AXLayoutArea", function()
            axApp({ F.newAX({ role = "AXGroup", label = "g" }), F.newAX({ role = "AXLayoutArea", label = "la1" }),
                    F.newAX({ role = "AXLayoutArea", label = "la2" }) })
        end, "la1" },
    }
    for _, r in ipairs(rows) do
        local tb = boot()
        r[2]()
        F.pressHotkey("f19")
        if r[3] then
            eq(actions(), {
                { "ax", r[3], "AXPosition", { x = 0, y = 25 } },
                { "ax", r[3], "AXSize", { w = 1859, h = 1004 } },
            }, r[1])
            eq(tb.refreshes, 1, r[1])
        else
            eq(actions(), {}, r[1])
            eq(tb.refreshes, 0, r[1])
        end
    end
end)

test("init.focusedTarget", "同値分割", "前面の窓があれば AX は見ない (窓が先)", function()
    boot()
    axApp({ F.newAX({ role = "AXLayoutArea", label = "la" }) })
    focusWindow({ x = 1, y = 1, w = 1, h = 1 })
    F.pressHotkey("f19")
    eq(actions(), { { "setFrame", 77, { x = 0, y = 25, w = 1859, h = 1004 }, 0 } })
end)

test("init.focusedTarget", "境界値", "【現状仕様として固定】AX の対象には無駄打ち防止が無く、もう目的地にあっても毎回書く", function()
    local tb = boot()
    axApp({ F.newAX({ role = "AXLayoutArea", label = "la", attrs = { AXPosition = { x = 0, y = 25 }, AXSize = { w = 1859, h = 1004 } } }) })
    F.pressHotkey("f19")
    F.pressHotkey("f19")
    eq(#actions("ax"), 4)
    eq(tb.refreshes, 2)
end)

------------------------------------------------------------------------
-- F13+X (1200x750)
------------------------------------------------------------------------
test("init.resize", "同値分割", "窓: 1200x750 にして、位置は変えず、タイトルバーの中央 (x + 600, y + 12) にカーソルを置く", function()
    boot()
    focusWindow({ x = 100, y = 200, w = 800, h = 600 })
    F.pressHotkey("f20")
    eq(actions(), { { "setSize", 77, { w = 1200, h = 750 } } })
    eq(F.world().mouseMoves, { { x = 700, y = 212 } })
end)

test("init.resize", "境界値", "【現状仕様として固定】窓が 1200 まで広がらなくても (最大幅 900)、カーソルは x + 600 (実際の中央 x + 450 ではない)", function()
    boot()
    focusWindow({ x = 100, y = 200, w = 800, h = 600 }, { maxW = 900 })
    F.pressHotkey("f20")
    eq(F.world().focused:frame().w, 900)
    eq(F.world().mouseMoves, { { x = 700, y = 212 } })
end)

test("init.resize", "判定表", "AX の対象: AXSize を書き、AXPosition が取れればそこから (+600, +12)、取れなければカーソルは動かさない。対象が無ければ何もしない", function()
    boot()
    axApp({ F.newAX({ role = "AXLayoutArea", label = "la", attrs = { AXPosition = { x = 10, y = 20 } } }) })
    F.pressHotkey("f20")
    eq(actions(), { { "ax", "la", "AXSize", { w = 1200, h = 750 } } })
    eq(F.world().mouseMoves, { { x = 610, y = 32 } })

    boot()
    axApp({ F.newAX({ role = "AXLayoutArea", label = "la" }) })
    F.pressHotkey("f20")
    eq(#actions("ax"), 1)
    eq(F.world().mouseMoves, {}, "位置が取れない")

    boot()
    F.pressHotkey("f20")
    eq(actions(), {}); eq(F.world().mouseMoves, {}, "対象なし")
end)

------------------------------------------------------------------------
-- F13+C 2 回 (上の画面へ、0.3 秒後にもう 1 度)
------------------------------------------------------------------------
test("init.moveToTop", "状態遷移", "上へ移した後 0.3 秒で合わせ直す。窓が従っていれば 2 回目は無駄打ち防止で動かさない", function()
    local tb = boot({ screens = { PRIMARY, TOP } })
    focusWindow({ x = 1, y = 1, w = 10, h = 10 })
    F.pressHotkey("ctrl+alt+cmd+f19")
    eq(#actions("setFrame"), 1)
    F.advance(0.3)
    eq(#actions("setFrame"), 1, "合っているので 2 回目は無し")
    eq(tb.refreshes, 1)
end)

test("init.moveToTop", "境界値", "窓が従わない (Windows の最大化窓など) 時は 0.3 秒ちょうどで 2 回目を打つ。0.29 秒ではまだ", function()
    local tb = boot({ screens = { PRIMARY, TOP } })
    focusWindow({ x = 1, y = 1, w = 10, h = 10 }, { refuse = true })
    F.pressHotkey("ctrl+alt+cmd+f19")
    F.advance(0.29)
    eq(#actions("setFrame"), 1)
    F.advance(0.01)
    eq(#actions("setFrame"), 2)
    eq(actions("setFrame")[2][3], frameFor(TOP))
    eq(tb.refreshes, 2)
end)

test("init.moveToTop", "状態遷移", "上の画面が無ければ、すぐも 0.3 秒後も何もしない", function()
    local tb = boot()
    focusWindow({ x = 1, y = 1, w = 10, h = 10 })
    F.pressHotkey("ctrl+alt+cmd+f19")
    F.advance(1)
    eq(actions(), {}); eq(tb.refreshes, 0)
end)

------------------------------------------------------------------------
-- F13+¥ (範囲を選んで撮影)
------------------------------------------------------------------------
local function mktempDir()
    local p = io.popen("/usr/bin/mktemp -d")
    local d = p:read("l")
    p:close()
    return d .. "/"
end

local function fakeImage()
    local img = { saved = {} }
    function img:saveToFile(path) self.saved[#self.saved + 1] = path; return true end
    return img
end

test("init.winlist", "判定表", "F13+R (⌃⌥⌘F18): 1 回目は「コヒーレンスの Windows アプリ」かつ「名前が Tsuzuri」の窓だけ。2 回目はタスクバーの窓から Tsuzuri と ID の無い窓を除いた物 (バーの並びのまま)。3 回目で閉じる", function()
    local tb = boot()
    local w = F.world()
    w.mouseScreen = 1
    local function app(bundle, name) return F.newApp({ bundle = bundle, name = name }) end
    F.addWindow({ app = app("com.parallels.winapp.vm.aaa", "Tsuzuri"), id = 1, title = "メイン - Tsuzuri", screen = 1 })
    F.addWindow({ app = app("com.parallels.winapp.vm.bbb", "メモ帳"), id = 2, title = "無題 - メモ帳", screen = 1 })
    F.addWindow({ app = app("local.tsuzuri.capture", "Tsuzuri"), id = 3, title = "Tsuzuri", screen = 1 })
    F.addWindow({ app = app("com.microsoft.VSCode", "Code"), id = 4, title = "x - Tsuzuri", screen = 1 })
    local noId = F.addWindow({ app = app("com.example.x", "X"), id = nil, title = "ID なし", screen = 1 })
    tb.wins = {}
    for _, i in ipairs({ 4, 1, 3, 2 }) do tb.wins[#tb.wins + 1] = w.windows[i] end   -- バーの並び (作り物)
    tb.wins[#tb.wins + 1] = noId
    F.pressHotkey("ctrl+alt+cmd+f18")
    local live = {}
    for _, c in ipairs(w.canvases) do if c._shown then live[#live + 1] = c end end
    eq(#live, 1, "画面 1 枚")
    local texts = {}
    for _, e in ipairs(F.elements(live[1], "text")) do texts[#texts + 1] = e.text end
    eq(texts, { "メイン - Tsuzuri" })
    F.pressHotkey("ctrl+alt+cmd+f18")
    eq(live[1]._deleted, true, "2 回目で 1 段目は片付ける")
    live = {}
    for _, c in ipairs(w.canvases) do if c._shown then live[#live + 1] = c end end
    eq(#live, 1)
    texts = {}
    for _, e in ipairs(F.elements(live[1], "text")) do texts[#texts + 1] = e.text end
    eq(texts, { "x - Tsuzuri", "Tsuzuri", "無題 - メモ帳" }, "Tsuzuri 以外をバーの並びのまま (名前が Tsuzuri でも Windows アプリでなければ入る)")
    F.pressHotkey("ctrl+alt+cmd+f18")
    eq(live[1]._deleted, true, "3 回目で閉じる")
    live = {}
    for _, c in ipairs(w.canvases) do if c._shown then live[#live + 1] = c end end
    eq(#live, 0)
end)

test("init.capture", "状態遷移", "撮影: screencapture -i を一時ファイルへ。取り消し (画像なし) なら一時ファイルを消してメニューは出さない", function()
    boot()
    local w = F.world()
    w.tmpDir = mktempDir()
    F.pressHotkey("ctrl+alt+cmd+f17")
    local task = w.tasks[#w.tasks]
    eq(task.path, "/usr/sbin/screencapture")
    eq(task.args[1], "-i")
    local tmp = task.args[2]
    ok(tmp:find("^" .. w.tmpDir:gsub("%p", "%%%0") .. "zr%-capture%-%d+%.png$"), "一時ファイルの名前: " .. tmp)
    eq(task.started, true)
    local f = assert(io.open(tmp, "w")); f:write("x"); f:close()
    task.cb()
    eq(io.open(tmp, "r"), nil, "一時ファイルは消す")
    eq(#w.menus, 0, "メニューは出さない")
    os.execute('/bin/rm -rf "' .. w.tmpDir .. '"')
end)

test("init.capture", "状態遷移", "撮影: 画像があれば一時ファイルを消し、マウス位置に 2 行のメニューを出して閉じる。選ぶとクリップボード / ~/Downloads", function()
    boot()
    local w = F.world()
    w.tmpDir = mktempDir()
    w.mousePos = { x = 300, y = 400 }
    F.pressHotkey("ctrl+alt+cmd+f17")
    local task = w.tasks[#w.tasks]
    local tmp = task.args[2]
    local img = fakeImage()
    w.images[tmp] = img
    local f = assert(io.open(tmp, "w")); f:write("x"); f:close()
    task.cb()
    eq(io.open(tmp, "r"), nil, "一時ファイルは消す")
    eq(#w.menus, 1)
    local menu = w.menus[1]
    eq(menu.inMenuBar, false)
    eq({ menu.items[1].title, menu.items[2].title }, { "クリップボード", "ファイル" })
    eq(menu.popupAt, { x = 300, y = 400 })
    eq(menu.deleted, true)
    menu.items[1].fn()
    ok(w.pasteboard[1] == img, "クリップボードに画像")
    menu.items[2].fn()
    eq(#img.saved, 1)
    local prefix = os.getenv("HOME") .. "/Downloads/スクリーンショット "
    eq(img.saved[1]:sub(1, #prefix), prefix)
    ok(img.saved[1]:sub(#prefix + 1):match("^%d%d%d%d%-%d%d%-%d%d %d%d%.%d%d%.%d%d%.png$"), "日時の名前: " .. img.saved[1])
    os.execute('/bin/rm -rf "' .. w.tmpDir .. '"')
end)

test("init.capture", "境界値", "【現状仕様として固定】同じ秒に 2 回撮ると一時ファイルの名前が同じになる (秒単位の名前)", function()
    boot()
    local realTime = os.time
    os.time = function() return 1800000000 end   -- luacheck: ignore
    local okRun, err = pcall(function()
        F.pressHotkey("ctrl+alt+cmd+f17")
        F.pressHotkey("ctrl+alt+cmd+f17")
    end)
    os.time = realTime
    ok(okRun, tostring(err))
    local tasks = F.world().tasks
    eq(tasks[#tasks].args[2], tasks[#tasks - 1].args[2])
end)

------------------------------------------------------------------------
-- Chrome の中クリック ⇔ 右クリック
------------------------------------------------------------------------
local CHROME = "com.google.Chrome"
local function front(bundle)
    F.world().frontmost = bundle and F.newApp({ bundle = bundle, name = bundle }) or nil
end
local function tap() return F.world().taps[1] end
local function send(spec)
    return table.pack(tap().fn(F.newEvent(spec)))
end
local LOC = { x = 50, y = 60 }

local function swapped(r, wantType, wantButton, wantFlags)
    eq(r.n, 2, "返り値は 2 つ")
    eq(r[1], true)
    eq(#r[2], 1)
    local e = r[2][1]
    eq(e:getType(), wantType)
    eq(e:location(), LOC)
    eq(e:getProperty("mouseEventButtonNumber"), wantButton)
    eq(e:getFlags(), wantFlags or {})
end
local function passed(r, what)
    eq(r.n, 1, (what or "") .. " 返り値は 1 つ")
    eq(r[1], false, what)
end

test("init.mouseSwap", "判定表", "押した時: 種類 × ボタン × 前面アプリ (Chrome / 他 / 無し) の判定表", function()
    local rows = {
        { "otherMouseDown", 2, CHROME, "rightMouseDown", nil },
        { "otherMouseDown", 2, "com.apple.Safari", nil },
        { "otherMouseDown", 2, nil, nil },
        { "otherMouseDown", 3, CHROME, nil },
        { "otherMouseDown", 0, CHROME, nil },
        { "rightMouseDown", nil, CHROME, "otherMouseDown", 2 },
        { "rightMouseDown", nil, "com.apple.Safari", nil },
        { "rightMouseDown", nil, nil, nil },
        { "leftMouseDown", 0, CHROME, nil },
    }
    for _, r in ipairs(rows) do
        boot()
        front(r[3])
        local res = send({ type = r[1], button = r[2], loc = LOC })
        local what = r[1] .. "/" .. tostring(r[2]) .. "/" .. tostring(r[3])
        if r[4] then swapped(res, r[4], r[5]) else passed(res, what) end
    end
end)

test("init.mouseSwap", "状態遷移", "中ボタン: 押した時に Chrome なら、離すまでに前面が変わっても離すのも変換する (対で扱う)", function()
    boot()
    front(CHROME)
    swapped(send({ type = "otherMouseDown", button = 2, loc = LOC }), "rightMouseDown")
    front("com.apple.finder")
    swapped(send({ type = "otherMouseUp", button = 2, loc = LOC }), "rightMouseUp")
    passed(send({ type = "otherMouseUp", button = 2, loc = LOC }), "2 回目の離すは素通し")
end)

test("init.mouseSwap", "状態遷移", "中ボタン: 押した時に Chrome でなければ、離すまでに Chrome が前に来ても離すは素通し", function()
    boot()
    front("com.apple.finder")
    passed(send({ type = "otherMouseDown", button = 2, loc = LOC }))
    front(CHROME)
    passed(send({ type = "otherMouseUp", button = 2, loc = LOC }))
end)

test("init.mouseSwap", "状態遷移", "押していないのに離すが来ても素通し (中・右とも)", function()
    boot()
    front(CHROME)
    passed(send({ type = "otherMouseUp", button = 2, loc = LOC }), "中")
    passed(send({ type = "rightMouseUp", loc = LOC }), "右")
end)

test("init.mouseSwap", "状態遷移", "右ボタン: 押す・離すとも中ボタン (2) に変え、修飾キーはそれぞれの元のイベントから写す。前面が変わっても離すは対で変換", function()
    boot()
    front(CHROME)
    swapped(send({ type = "rightMouseDown", loc = LOC, flags = { cmd = true, shift = true } }), "otherMouseDown", 2, { cmd = true, shift = true })
    front(nil)
    swapped(send({ type = "rightMouseUp", loc = LOC, flags = { cmd = true } }), "otherMouseUp", 2, { cmd = true })
    passed(send({ type = "rightMouseUp", loc = LOC }))
end)

test("init.mouseSwap", "状態遷移", "中と右の状態は別々: 中押す → 右押す → 中離す → 右離す の入れ子でも、それぞれ対で変換", function()
    boot()
    front(CHROME)
    swapped(send({ type = "otherMouseDown", button = 2, loc = LOC }), "rightMouseDown")
    swapped(send({ type = "rightMouseDown", loc = LOC }), "otherMouseDown", 2)
    swapped(send({ type = "otherMouseUp", button = 2, loc = LOC }), "rightMouseUp")
    swapped(send({ type = "rightMouseUp", loc = LOC }), "otherMouseUp", 2)
end)

test("init.mouseSwap", "状態遷移", "【現状仕様として固定】中ボタンを変換中にボタン 3 の離すが来ても素通しで、変換中のまま (次のボタン 2 の離すを変換)", function()
    boot()
    front(CHROME)
    swapped(send({ type = "otherMouseDown", button = 2, loc = LOC }), "rightMouseDown")
    passed(send({ type = "otherMouseUp", button = 3, loc = LOC }))
    swapped(send({ type = "otherMouseUp", button = 2, loc = LOC }), "rightMouseUp")
end)

test("init.mouseSwap", "異常系", "コールバック内の例外: イベントは素通し (false)、ログを残し、タップは生きたまま次のイベントを変換する", function()
    boot()
    front(CHROME)
    local res = send({ type = "otherMouseDown", button = 2, loc = LOC, fail = { getProperty = "AX dead" } })
    passed(res)
    local logs = F.world().logs
    eq(#logs, 1)
    ok(logs[1]:find("^%[mouseSwap%] callback failed: .*AX dead"), logs[1])
    eq(tap().enabled, true)
    swapped(send({ type = "otherMouseDown", button = 2, loc = LOC }), "rightMouseDown")
end)

test("init.mouseSwap", "異常系", "【現状仕様として固定】変換中の離すで例外 → 素通しになり、変換中のまま残る (次のボタン 2 の離すを変換する)", function()
    boot()
    front(CHROME)
    swapped(send({ type = "otherMouseDown", button = 2, loc = LOC }), "rightMouseDown")
    passed(send({ type = "otherMouseUp", button = 2, loc = LOC, fail = { getProperty = "x" } }))
    swapped(send({ type = "otherMouseUp", button = 2, loc = LOC }), "rightMouseUp")
end)

test("init.mouseSwap", "異常系", "新しいイベントの修飾キー設定で例外 → 素通し。【現状仕様として固定】右の変換中フラグは立ったまま (次の右の離すを変換する)", function()
    boot()
    front(CHROME)
    passed(send({ type = "rightMouseDown", loc = LOC, fail = { getFlags = "x" } }))
    swapped(send({ type = "rightMouseUp", loc = LOC }), "otherMouseUp", 2)
end)

------------------------------------------------------------------------
-- 監視 (eventtap・タスクバー) と終了処理
------------------------------------------------------------------------
test("init.watchdog", "状態遷移", "eventtap の監視: 1 秒ごとに見て、OS に無効化されていたら start し直してログ。生きていれば何もしない", function()
    boot()
    local t = tap()
    F.advance(3)
    eq(t.starts, 1, "生きている間は触らない")
    t.enabled = false
    F.advance(0.99 - (F.world().now % 1))   -- 次の監視の直前
    eq(t.starts, 1)
    F.advance(0.02)
    eq(t.starts, 2); eq(t.enabled, true)
    eq(F.world().logs, { "[mouseSwap] tap was disabled by the OS; re-enabling" })
end)

test("init.watchdog", "境界値", "タスクバーの監視: 30 秒ごと。経過 nil (スリープ中)・30 ちょうどは見送り、30 を超えたら stop → start してログ", function()
    local rows = { { nil, false }, { 0, false }, { 30, false }, { 30.001, true }, { 31, true }, { 1e9, true } }
    for _, r in ipairs(rows) do
        local tb = boot()
        tb.age = r[1]
        F.advance(29.99)
        eq(tb.stops, 0, "30 秒より前には見ない")
        F.advance(0.01)
        eq({ tb.stops, tb.starts }, r[2] and { 1, 2 } or { 0, 1 }, "経過 " .. tostring(r[1]))
        if r[2] then
            eq(F.world().logs, { string.format("[taskbar] no refresh for %.0fs; restarting watchers", r[1]) })
        else
            eq(F.world().logs, {})
        end
    end
end)

test("init.watchdog", "異常系", "タスクバーの監視: stop が例外でも start は呼ぶ。start が例外でも監視は止まらず次の 30 秒でまた試す", function()
    local tb = boot()
    F.world().catchTimerErrors = true
    tb.age = 100
    tb.failStop = true
    tb.failStart = true
    F.advance(30)
    eq({ tb.stops, tb.starts }, { 1, 2 })
    F.advance(30)
    eq({ tb.stops, tb.starts }, { 2, 3 })
    eq(F.world().timerErrors, {}, "例外は監視の外へ出ない")
end)

test("init.watchdog", "状態遷移", "本物の taskbar: 監視が作り直した start が一時的な失敗で止まっても、そのまま永久に凍らず、いずれ描画が戻る", function()
    boot({ realTaskbar = true, before = function(w) w.catchTimerErrors = true end })
    local w = F.world()
    local tb = package.loaded.taskbar
    F.advance(0.2)
    eq(#F.bars(), 1)
    eq(tb.secondsSinceRefresh(), 0)
    -- 窓の列挙が詰まり続け、描画が 30 秒を超えて止まる
    w.fail.allWindows = true
    F.advance(59.7)   -- 監視 (30 秒ごと) の 2 回目の直前
    ok(tb.secondsSinceRefresh() > 30, "止まっている")
    -- 2 回目の監視の作り直しの最中に画面の一覧が 1 回だけ取れない
    w.fail.allScreens = 1
    F.advance(0.2)
    local restarted = false
    for _, l in ipairs(w.logs) do if l:find("^%[taskbar%] no refresh for") then restarted = true end end
    ok(restarted, "監視が作り直しを試みた")
    eq(w.fail.allScreens, 0, "作り直しの start で 1 回失敗した")
    -- その後は全部治る
    w.fail.allWindows = nil
    F.advance(300)
    local age = tb.secondsSinceRefresh()
    ok(age ~= nil and age <= 30, "5 分経っても描画が戻らない (経過 " .. tostring(age) .. ")")
end)

test("init.shutdown", "状態遷移", "終了処理: 監視 2 本・eventtap を止め、ホットキーを全部消し、notify → taskbar の順に止める。2 回呼んでも落ちない", function()
    local tb, nt = boot()
    local w = F.world()
    local hks = {}
    for _, hk in ipairs(w.hotkeys) do hks[#hks + 1] = hk end
    local t = tap()
    hs.shutdownCallback()
    eq(F.activeTimers(), 0, "タイマーが残らない")
    eq(t.enabled, false)
    for _, hk in ipairs(hks) do eq(hk.deleted, true, hk.name) end
    eq({ mouseSwapWatchdog, mouseSwapWatcher, taskbarWatchdog, triggerHotkeys }, {})
    eq({ nt.stops, tb.stops }, { 1, 1 })
    hs.shutdownCallback()
    eq({ nt.stops, tb.stops }, { 2, 2 })
end)

T.run("init")
