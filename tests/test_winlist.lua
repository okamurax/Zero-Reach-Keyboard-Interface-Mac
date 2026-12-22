-- hammerspoon/winlist.lua (F13+R の Tsuzuri の窓一覧) の検査。偽 hs (tests/hs_fake.lua) の上で本物を動かす。
--
--   /opt/homebrew/opt/lua@5.4/bin/lua5.4 tests/test_winlist.lua

local here = arg[0]:match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local F = require("hs_fake")
local T = require("lua_test")
local test, eq, ok = T.test, T.eq, T.ok
local HS_DIR = os.getenv("ZR_HS_DIR") or (here .. "/../hammerspoon")

local MAIN = { x = 0, y = 25, w = 1696, h = 1096 }   -- 並べる範囲は余白 48 を除いた 1600 x 1000
local OTHER = { x = 1696, y = 0, w = 1920, h = 1080 }

-- 毎回まっさらな世界と winlist を作る
local function fresh(opts)
    opts = opts or {}
    F.reset()
    F.addScreen(1, MAIN)
    if opts.twoScreens then F.addScreen(2, OTHER) end
    F.world().mouseScreen = opts.mouseScreen == nil and 1 or opts.mouseScreen or nil
    _G.hs = F.hs
    package.loaded.winlist = nil
    package.path = HS_DIR .. "/?.lua;" .. package.path
    return require("winlist")
end

local TSU = F.newApp({ bundle = "com.parallels.winapp.vm.tsu", name = "Tsuzuri" })
local function isTsu(app) return app:name() == "Tsuzuri" end

-- Tsuzuri の窓を足す。frame は 800x500、撮影できる (snapshot あり) が既定
local function tsuWin(id, title, extra)
    local spec = { app = TSU, id = id, title = title or ("w" .. id .. " - Tsuzuri"), screen = 1,
                   frame = { x = 0, y = 0, w = 800, h = 500 } }
    for k, v in pairs(extra or {}) do spec[k] = v end
    local w = F.addWindow(spec)
    if not (extra and extra.noSnap) then F.world().snapshots[id] = "snap" .. id end
    return w
end

local function shownCanvases()
    local r = {}
    for _, c in ipairs(F.world().canvases) do if c._shown then r[#r + 1] = c end end
    return r
end

local function escKeys()
    local r = {}
    for _, hk in ipairs(F.world().hotkeys) do if hk.name == "escape" and not hk.deleted then r[#r + 1] = hk end end
    return r
end

local function center(r) return r.x + r.w / 2, r.y + r.h / 2 end

-- 押して離す (選ぶ・閉じるのは離した時)
local function click(c, x, y)
    c._mouse(c, "mouseDown", "_canvas_", x, y)
    c._mouse(c, "mouseUp", "_canvas_", x, y)
end

-- 表示中の窓 i の絵の枠 (要素の並び: 1 = 背景、窓ごとに 絵 (または灰色の板)・枠線・題・× の丸・× の線 2 本)
local K = 6
local function thumb(c, i) return c[2 + (i - 1) * K].frame end
local function border(c, i) return c[3 + (i - 1) * K] end
local function title(c, i) return c[4 + (i - 1) * K].text end
local function closeActions(c, i)
    local b = 5 + (i - 1) * K
    return { c[b].action, c[b + 1].action, c[b + 2].action }
end
local function closeCenter(c, i) local e = c[5 + (i - 1) * K]; return e.center.x, e.center.y end

------------------------------------------------------------------------
-- 窓の集め方
------------------------------------------------------------------------
test("winlist.windowsOf", "同値分割", "match のアプリの、題のある窓だけを窓 ID 順に返す (題の末尾の空白・NUL は無いものとして見る)", function()
    local W = fresh()
    local other = F.newApp({ bundle = "com.parallels.winapp.vm.memo", name = "メモ帳" })
    tsuWin(30, "c - Tsuzuri")
    F.addWindow({ app = other, id = 5, title = "無題 - メモ帳", screen = 1 })
    tsuWin(10, "a - Tsuzuri")
    tsuWin(20, " \0\t")            -- 空白と NUL だけ = 題なし
    tsuWin(25, "")
    tsuWin(15, "b - Tsuzuri\0 ")    -- 末尾の NUL と空白は付いていてよい
    local ids = {}
    for _, w in ipairs(W.windowsOf(isTsu)) do ids[#ids + 1] = w:id() end
    eq(ids, { 10, 15, 30 })
end)

test("winlist.windowsOf", "異常系", "窓 ID が取れない窓は並べない (押しても出せないため)", function()
    local W = fresh()
    tsuWin(1)
    F.addWindow({ app = TSU, id = nil, title = "x - Tsuzuri", screen = 1 })
    eq(#W.windowsOf(isTsu), 1)
end)

------------------------------------------------------------------------
-- 並べ方
------------------------------------------------------------------------
local AREA = { x = 48, y = 48, w = 1600, h = 1000 }

test("winlist.layout", "境界値", "1 つなら範囲いっぱい (題の 24 を下に空ける)", function()
    local W = fresh()
    eq(W.layout(1, AREA), { { x = 48, y = 48, w = 1600, h = 976 } })
end)

test("winlist.layout", "同値分割", "2 つは横に 2 列、4 つは 2 x 2 (16:10 の絵が一番大きくなる列の数)", function()
    local W = fresh()
    local cw = (1600 - 28) / 2
    eq(W.layout(2, AREA), { { x = 48, y = 48, w = cw, h = 976 }, { x = 48 + cw + 28, y = 48, w = cw, h = 976 } })
    local ch = (1000 - 28) / 2 - 24
    eq(W.layout(4, AREA), {
        { x = 48, y = 48, w = cw, h = ch }, { x = 48 + cw + 28, y = 48, w = cw, h = ch },
        { x = 48, y = 48 + ch + 24 + 28, w = cw, h = ch }, { x = 48 + cw + 28, y = 48 + ch + 24 + 28, w = cw, h = ch },
    })
end)

test("winlist.layout", "境界値", "最後の行が埋まらない時 (3 つを 2 列) は、その行を真ん中に寄せる", function()
    local W = fresh()
    local cells = W.layout(3, AREA)
    local cw = (1600 - 28) / 2
    eq(cells[1].x, 48); eq(cells[2].x, 48 + cw + 28)
    eq(cells[3].x, 48 + (cw + 28) / 2, "最後の 1 つは 2 列の真ん中")
    eq(cells[3].y, cells[1].y + cells[1].h + 24 + 28)
end)

test("winlist.layout", "性質", "1〜30 個のどれでも、枠は範囲からはみ出さず、互いに重ならず、題の分も重ならない", function()
    local W = fresh()
    for _, area in ipairs({ AREA, { x = 48, y = 48, w = 1000, h = 1600 }, { x = 0, y = 0, w = 3000, h = 800 } }) do
        for n = 1, 30 do
            local cells = W.layout(n, area)
            eq(#cells, n)
            for i, a in ipairs(cells) do
                ok(a.w > 0 and a.h > 0, n .. " 個の " .. i .. " の大きさ")
                ok(a.x >= area.x - 1e-9 and a.x + a.w <= area.x + area.w + 1e-9, n .. " 個の " .. i .. " が横にはみ出す")
                ok(a.y >= area.y - 1e-9 and a.y + a.h + 24 <= area.y + area.h + 1e-9, n .. " 個の " .. i .. " が縦にはみ出す")
                for j = i + 1, n do
                    local b = cells[j]
                    local apart = a.x + a.w <= b.x + 1e-9 or b.x + b.w <= a.x + 1e-9
                        or a.y + a.h + 24 <= b.y + 1e-9 or b.y + b.h + 24 <= a.y + 1e-9
                    ok(apart, n .. " 個の " .. i .. " と " .. j .. " が重なる")
                end
            end
        end
    end
end)

test("winlist.fit", "境界値", "枠より小さい窓は元の大きさのまま真ん中に、大きい窓は縦横比のまま縮める、大きさの分からない窓は 16:10", function()
    local W = fresh()
    local cell = { x = 0, y = 0, w = 1000, h = 800 }
    eq(W.fit(cell, 400, 300), { x = 300, y = 250, w = 400, h = 300 })
    eq(W.fit(cell, 1000, 800), { x = 0, y = 0, w = 1000, h = 800 }, "ちょうどの大きさはそのまま")
    eq(W.fit(cell, 2000, 1000), { x = 0, y = 150, w = 1000, h = 500 })
    eq(W.fit(cell, 1000, 4000), { x = 400, y = 0, w = 200, h = 800 })
    eq(W.fit(cell, nil, nil), { x = 0, y = 87.5, w = 1000, h = 625 })
    eq(W.fit(cell, 0, 500), { x = 0, y = 87.5, w = 1000, h = 625 })
end)

------------------------------------------------------------------------
-- 出す・選ぶ・閉じる
------------------------------------------------------------------------
test("winlist.toggle", "境界値", "窓が 1 つも無ければ何も出さず、Esc も取らない", function()
    local W = fresh()
    W.toggle(isTsu)
    eq(#F.world().canvases, 0)
    eq(#escKeys(), 0)
    eq(W.isShown(), false)
end)

test("winlist.toggle", "状態遷移", "出す: 窓のある画面に、暗い背景・窓ごとに絵と枠線と題。窓の無い画面は暗くするだけ。最前面・押しても HS を前に出さない・Esc を取る", function()
    local W = fresh({ twoScreens = true })
    tsuWin(1, "a - Tsuzuri"); tsuWin(2, "b - Tsuzuri", { noSnap = true })
    W.toggle(isTsu)
    eq(W.isShown(), true)
    local cs = shownCanvases()
    eq(#cs, 2)
    local main, other = cs[1], cs[2]
    eq(main._frame, MAIN); eq(other._frame, OTHER)
    for _, c in ipairs(cs) do
        eq(c._level, 102, "overlay"); eq(c._clickActivating, false)
        eq(c._mouseEvents, { true, true, false, true }, "押した時・離した時・動いた時を受ける")
        eq({ c[1].type, c[1].action }, { "rectangle", "fill" })
    end
    eq(#other, 1, "窓の無い画面は背景だけ")
    eq(#main, 1 + 2 * K)
    eq({ main[2].type, main[2 + K].type }, { "rectangle", "rectangle" }, "出した時はまだ灰色の板 (絵は後から)")
    eq(F.world().snapshotCalls, {}, "出す前には撮らない")
    F.advance(0)
    eq({ main[2].type, main[2].image }, { "image", "snap1" }, "撮れた窓は絵に差し替える")
    eq({ main[2 + K].type, main[2 + K].action }, { "rectangle", "fill" }, "撮れない窓は灰色の板のまま")
    eq(F.world().snapshotCalls, { 1, 2 }, "並べた順に 1 枚ずつ")
    eq({ border(main, 1).action, border(main, 1).strokeWidth }, { "stroke", 1 })
    eq({ title(main, 1), title(main, 2) }, { "a - Tsuzuri", "b - Tsuzuri" })
    eq(closeActions(main, 1), { "skip", "skip", "skip" }, "× は載るまで描かない")
    eq(#escKeys(), 1)
end)

test("winlist.toggle", "状態遷移", "窓をクリック: 全部閉じて Esc を返し、その窓を出す (隠れていれば unhide、最小化なら戻す、focus、raise の順)", function()
    local W = fresh({ twoScreens = true })
    TSU.hidden = true
    tsuWin(1); tsuWin(2, nil, { minimized = true })
    W.toggle(isTsu)
    local cs = shownCanvases()
    local x, y = center(thumb(cs[1], 2))
    click(cs[1], x, y)
    TSU.hidden = false
    eq(W.isShown(), false)
    eq(#shownCanvases(), 0); eq(cs[1]._deleted, true); eq(cs[2]._deleted, true)
    eq(#escKeys(), 0)
    eq(F.world().actions, { { "unhide", TSU.bundle }, { "unminimize", 2 }, { "focus", 2 }, { "raise", 2 } })
end)

test("winlist.toggle", "判定表", "窓以外をクリック (絵の外・題の上・ほかの画面) は何も出さずに閉じる", function()
    for _, case in ipairs({
        { "絵の外", 1, function(c) return 5, 5 end },
        { "題の上", 1, function(c) local t = thumb(c, 1); return t.x + t.w / 2, t.y + t.h + 10 end },
        { "ほかの画面 (絵と同じ座標でも)", 2, function(c, main) return center(thumb(main, 1)) end },
    }) do
        local W = fresh({ twoScreens = true })
        tsuWin(1)
        W.toggle(isTsu)
        local cs = shownCanvases()
        local c = cs[case[2]]
        click(c, case[3](c, cs[1]))
        eq(W.isShown(), false, case[1])
        eq(#shownCanvases(), 0, case[1])
        eq(F.world().actions, {}, case[1])
    end
end)

test("winlist.toggle", "状態遷移", "Esc で閉じる / もう一度 toggle で閉じる / 閉じた後にまた出せる", function()
    local W = fresh()
    tsuWin(1)
    W.toggle(isTsu)
    escKeys()[1].fn()
    eq({ W.isShown(), #shownCanvases(), #escKeys() }, { false, 0, 0 })
    W.toggle(isTsu)
    eq({ W.isShown(), #shownCanvases(), #escKeys() }, { true, 1, 1 })
    W.toggle(isTsu)
    eq({ W.isShown(), #shownCanvases(), #escKeys() }, { false, 0, 0 })
    W.toggle(isTsu)
    eq(#shownCanvases(), 1, "3 回目でまた出る")
    eq(F.world().actions, {})
end)

test("winlist.toggle", "状態遷移", "マウスの載った窓だけ枠を青く太く。別の窓へ移れば前の枠は戻り、外へ出れば全部戻る", function()
    local W = fresh()
    tsuWin(1); tsuWin(2)
    W.toggle(isTsu)
    local c = shownCanvases()[1]
    local function widths() return { border(c, 1).strokeWidth, border(c, 2).strokeWidth } end
    c._mouse(c, "mouseMove", "_canvas_", center(thumb(c, 1)))
    eq(widths(), { 4, 1 })
    eq(border(c, 1).strokeColor.blue, 1)
    eq({ closeActions(c, 1), closeActions(c, 2) }, { { "strokeAndFill", "stroke", "stroke" }, { "skip", "skip", "skip" } }, "載った窓だけ × を出す")
    c._mouse(c, "mouseMove", "_canvas_", center(thumb(c, 2)))
    eq(widths(), { 1, 4 })
    eq(border(c, 1).strokeColor.white, 1, "前の枠は元の色")
    c._mouse(c, "mouseMove", "_canvas_", 2, 2)
    eq(widths(), { 1, 1 })
    eq(W.isShown(), true, "動かすだけでは閉じない")
    eq({ closeActions(c, 1), closeActions(c, 2) }, { { "skip", "skip", "skip" }, { "skip", "skip", "skip" } }, "外へ出れば × も消える")
end)

test("winlist.toggle", "同値分割", "窓はそれぞれ今いる画面に並べる。どちらの画面の窓も押せば出せ、枠の強調もその画面で効く", function()
    local W = fresh({ twoScreens = true })
    tsuWin(1, "a - Tsuzuri", { screen = 2 }); tsuWin(2, "b - Tsuzuri"); tsuWin(3, "c - Tsuzuri", { screen = 2 })
    W.toggle(isTsu)
    local cs = shownCanvases()
    eq({ cs[1]._frame, cs[2]._frame }, { MAIN, OTHER })
    eq({ #cs[1], #cs[2] }, { 1 + K, 1 + 2 * K })
    eq(title(cs[1], 1), "b - Tsuzuri")
    eq({ title(cs[2], 1), title(cs[2], 2) }, { "a - Tsuzuri", "c - Tsuzuri" }, "画面の中でも窓 ID 順")
    eq(thumb(cs[2], 1).x < thumb(cs[2], 2).x, true, "2 つは横に並ぶ (その画面の広さで並べる)")
    cs[2]._mouse(cs[2], "mouseMove", "_canvas_", center(thumb(cs[2], 2)))
    eq({ border(cs[2], 1).strokeWidth, border(cs[2], 2).strokeWidth, border(cs[1], 1).strokeWidth }, { 1, 4, 1 })
    cs[1]._mouse(cs[1], "mouseMove", "_canvas_", center(thumb(cs[1], 1)))
    eq({ border(cs[2], 2).strokeWidth, border(cs[1], 1).strokeWidth }, { 1, 4 }, "画面をまたいで移っても前の枠は戻る")
    click(cs[2], center(thumb(cs[2], 2)))
    eq(W.isShown(), false)
    eq(F.world().actions, { { "focus", 3 }, { "raise", 3 } })
end)

test("winlist.toggle", "異常系", "どの画面か分からない窓はマウスのある画面に、マウスの画面も分からなければ主画面に並べる", function()
    for _, case in ipairs({
        { "マウスのある画面", { mouseScreen = 2 }, nil, 2 },
        { "主画面", { mouseScreen = false }, 2, 2 },
        { "主画面 (1)", { mouseScreen = false }, 1, 1 },
    }) do
        local W = fresh({ twoScreens = true, mouseScreen = case[2].mouseScreen })
        if case[3] then F.world().primary = case[3] end
        tsuWin(1, nil, { screen = false })
        W.toggle(isTsu)
        local cs = shownCanvases()
        eq(#cs[case[4]], 1 + K, case[1])
        eq(#cs[3 - case[4]], 1, case[1])
    end
end)

test("winlist.toggle", "異常系", "出した後で窓が閉じられていても、クリックで落ちない (前に出そうとするだけ)", function()
    local W = fresh()
    local w = tsuWin(1)
    W.toggle(isTsu)
    w.gone = true   -- application() が nil を返す
    local c = shownCanvases()[1]
    click(c, center(thumb(c, 1)))
    eq(W.isShown(), false)
    eq(F.world().actions, { { "focus", 1 }, { "raise", 1 } })
end)

test("winlist.close", "状態遷移", "× を押すとその窓を閉じ、一覧は出したまま残りで並べ直す (Esc もそのまま)。最後の 1 つを閉じたら一覧も閉じる", function()
    local W = fresh({ twoScreens = true })
    tsuWin(1, "a - Tsuzuri"); tsuWin(2, "b - Tsuzuri"); tsuWin(3, "c - Tsuzuri", { screen = 2 })
    W.toggle(isTsu)
    local c = shownCanvases()[1]
    c._mouse(c, "mouseMove", "_canvas_", closeCenter(c, 1))
    click(c, closeCenter(c, 1))
    eq(F.world().actions, { { "close", 1 } }, "閉じるだけで、ほかの窓は前に出さない")
    eq(W.isShown(), true)
    eq(c._deleted, true, "古い canvas は捨てて描き直す")
    local cs = shownCanvases()
    eq(#cs, 2)
    eq({ #cs[1], title(cs[1], 1) }, { 1 + K, "b - Tsuzuri" }, "残った 1 つを範囲いっぱいに")
    eq(thumb(cs[1], 1).x, 48 + (1600 - 800) / 2, "並べ直した位置")
    eq(title(cs[2], 1), "c - Tsuzuri", "ほかの画面の窓も残る")
    eq(closeActions(cs[1], 1), { "skip", "skip", "skip" }, "描き直した直後は載っていない")
    eq(#escKeys(), 1)

    cs[1]._mouse(cs[1], "mouseMove", "_canvas_", closeCenter(cs[1], 1))
    click(cs[1], closeCenter(cs[1], 1))
    cs = shownCanvases()
    eq({ #cs[1], #cs[2] }, { 1, 1 + K }, "窓が無くなった画面は暗いだけ")
    click(cs[2], closeCenter(cs[2], 1))
    eq(F.world().actions, { { "close", 1 }, { "close", 2 }, { "close", 3 } })
    eq({ W.isShown(), #shownCanvases(), #escKeys() }, { false, 0, 0 }, "最後の 1 つで一覧も閉じる")
end)

test("winlist.close", "判定表", "× の範囲 (丸の外接四角) とその外、閉じるボタンの無い窓", function()
    for _, case in ipairs({
        -- 名前, 窓の追加の指定, 丸の中心からのずれ, 期待する操作
        { "× の真ん中", {}, 0, 0, { { "close", 1 } } },
        { "× の左上の端 (-11, -11)", {}, -11, -11, { { "close", 1 } } },
        { "× の右下の境 (+11) は外 = 前に出す", {}, 11, 0, { { "focus", 1 }, { "raise", 1 } } },
        { "閉じるボタンの無い窓は × の位置でも前に出す", { noClose = true }, 0, 0, { { "focus", 1 }, { "raise", 1 } } },
    }) do
        local W = fresh()
        tsuWin(1, nil, case[2])
        W.toggle(isTsu)
        local c = shownCanvases()[1]
        local x, y = closeCenter(c, 1)
        c._mouse(c, "mouseMove", "_canvas_", x + case[3], y + case[4])
        if case[2].noClose then eq(closeActions(c, 1), { "skip", "skip", "skip" }, "閉じられない窓には × を出さない") end
        click(c, x + case[3], y + case[4])
        eq(F.world().actions, case[5], case[1])
    end
end)

test("winlist.cycle", "状態遷移", "押すたびに 1 段目 → 2 段目 → 閉じる → また 1 段目。段を移る時は前の canvas を捨て、Esc は 1 つだけ", function()
    local W = fresh()
    local A = F.newApp({ bundle = "com.example.a", name = "A" })
    tsuWin(1, "t - Tsuzuri")
    F.addWindow({ app = A, id = 2, title = "a", screen = 1, frame = { x = 0, y = 0, w = 800, h = 500 } })
    local stages = {
        function() return W.windowsOf(isTsu) end,
        function() return W.windowsOf(function(app) return app:name() == "A" end) end,
    }
    W.cycle(stages)
    local c1 = shownCanvases()[1]
    eq({ #shownCanvases(), title(c1, 1), #escKeys() }, { 1, "t - Tsuzuri", 1 }, "1 段目")
    W.cycle(stages)
    local c2 = shownCanvases()[1]
    eq({ c1._deleted, #shownCanvases(), title(c2, 1), #escKeys() }, { true, 1, "a", 1 }, "2 段目")
    W.cycle(stages)
    eq({ W.isShown(), #shownCanvases(), #escKeys() }, { false, 0, 0 }, "3 回目で閉じる")
    W.cycle(stages)
    eq(title(shownCanvases()[1], 1), "t - Tsuzuri", "閉じた後はまた 1 段目")
    eq(F.world().actions, {})
end)

test("winlist.cycle", "判定表", "窓の無い段は飛ばす。途中で閉じたら (Esc・クリック・× で最後の窓) 次は 1 段目から", function()
    local function stagesOf(W, a, b)
        return { function() return a and W.windowsOf(isTsu) or {} end,
                 function() return b and W.windowsOf(function(app) return app:name() == "A" end) or {} end }
    end
    local A = F.newApp({ bundle = "com.example.a", name = "A" })
    local function world()
        local W = fresh()
        tsuWin(1, "t - Tsuzuri")
        F.addWindow({ app = A, id = 2, title = "a", screen = 1, frame = { x = 0, y = 0, w = 800, h = 500 } })
        return W
    end
    -- 1 段目が空: 1 回目で 2 段目、2 回目で閉じる
    local W = world()
    local st = stagesOf(W, false, true)
    W.cycle(st); eq(title(shownCanvases()[1], 1), "a", "1 段目が空なら 2 段目")
    W.cycle(st); eq(W.isShown(), false, "その次は閉じる")
    -- 2 段目が空: 2 回目で閉じる
    W = world(); st = stagesOf(W, true, false)
    W.cycle(st); W.cycle(st); eq(W.isShown(), false, "2 段目が空なら 2 回目で閉じる")
    -- どちらも空: 何も出さない
    W = world(); st = stagesOf(W, false, false)
    W.cycle(st); eq({ W.isShown(), #F.world().canvases }, { false, 0 }, "どちらも空なら何も出さない")
    -- 2 段目を Esc で閉じたら次は 1 段目
    W = world(); st = stagesOf(W, true, true)
    W.cycle(st); W.cycle(st); escKeys()[1].fn()
    W.cycle(st); eq(title(shownCanvases()[1], 1), "t - Tsuzuri", "Esc の後は 1 段目")
    -- 1 段目の最後の窓を × で閉じたら、次は 1 段目から (2 段目へは進まない)
    W = world(); st = stagesOf(W, true, true)
    W.cycle(st)
    local c = shownCanvases()[1]
    c._mouse(c, "mouseMove", "_canvas_", closeCenter(c, 1))
    click(c, closeCenter(c, 1))
    eq(W.isShown(), false)
    W.cycle(st); eq(title(shownCanvases()[1], 1), "t - Tsuzuri", "× で閉じた後も 1 段目")
end)

-- Hammerspoon は 1 本で動くので、撮っている最中に押された Esc やクリックは、その 1 枚を撮り終えた後に届く。
-- 撮る時に doAfter(0) で積むと、次の 1 枚より先に届く (同じ時刻なら先に積んだ方が先)
test("winlist.snapshot", "状態遷移", "絵を撮っている途中で閉じたら (Esc)、残りは撮らず、タイマーも残さない", function()
    local W = fresh()
    tsuWin(1); tsuWin(2); tsuWin(3)
    W.toggle(isTsu)
    F.world().onSnapshot = function(id) if id == 2 then hs.timer.doAfter(0, escKeys()[1].fn) end end
    F.advance(0)
    eq(F.world().snapshotCalls, { 1, 2 }, "2 枚目を撮っている時に閉じた")
    eq(W.isShown(), false)
    eq(F.activeTimers(), 0)
    F.world().onSnapshot = nil
    W.toggle(isTsu); F.advance(0)
    eq(F.world().snapshotCalls, { 1, 2, 1, 2, 3 }, "次に出せば最初から撮る")
end)

test("winlist.snapshot", "状態遷移", "撮っている途中で × で並べ直したら、撮った窓はその絵ですぐ出し (撮り直さない)、まだの窓だけ新しい枠で撮る", function()
    local W = fresh()
    tsuWin(1); tsuWin(2); tsuWin(3)
    W.toggle(isTsu)
    F.world().onSnapshot = function(id)
        if id == 2 then
            hs.timer.doAfter(0, function()   -- 2 を撮っている最中に 1 の × を押した
                local cc = shownCanvases()[1]
                cc._mouse(cc, "mouseMove", "_canvas_", closeCenter(cc, 1))
                click(cc, closeCenter(cc, 1))
            end)
        end
    end
    F.advance(0)
    local c = shownCanvases()[1]
    eq({ #c, title(c, 1), title(c, 2) }, { 1 + 2 * K, "w2 - Tsuzuri", "w3 - Tsuzuri" })
    eq({ c[2].type, c[2].image }, { "image", "snap2" }, "撮った 2 はその絵")
    eq({ c[2 + K].type, c[2 + K].image }, { "image", "snap3" }, "3 は新しい並びで撮った")
    eq(F.world().snapshotCalls, { 1, 2, 3 }, "同じ窓を 2 度撮らない")
    eq(F.world().actions, { { "close", 1 } })
    eq(F.activeTimers(), 0)
end)

test("winlist.snapshot", "状態遷移", "前に撮った絵: 次に出した瞬間は縮めて覚えておいた絵を見せ、撮り直して差し替える。初めての窓は灰色の板", function()
    local W = fresh()
    tsuWin(1); tsuWin(2, nil, { frame = { x = 0, y = 0, w = 1000, h = 1000 } })
    W.toggle(isTsu); F.advance(0); W.toggle(isTsu)
    tsuWin(3)
    F.world().snapshots[1] = "snap1b"
    W.toggle(isTsu)
    local c = shownCanvases()[1]
    eq({ c[2].type, c[2].image }, { "image", "small:snap1@640x400" }, "前の絵を 640x400 に収めて覚えていた")
    eq(c[2].frame, thumb(c, 1), "見せる枠は今の並びの物")
    eq(c[2 + K].image, "small:snap2@400x400", "縦横比のまま縮める")
    eq(c[2 + 2 * K].type, "rectangle", "初めての窓は灰色の板")
    F.advance(0)
    eq({ c[2].image, c[2 + K].image, c[2 + 2 * K].image }, { "snap1b", "snap2", "snap3" }, "撮り直して差し替える")
end)

test("winlist.snapshot", "境界値", "覚えておく絵は 60 枚まで。超えたら一番長く使っていない物から捨てる。× で閉じた窓の絵も捨てる", function()
    local W = fresh()
    for id = 1, 61 do tsuWin(id) end
    W.toggle(isTsu); F.advance(0); W.toggle(isTsu)
    W.toggle(isTsu)
    local c = shownCanvases()[1]
    eq(c[2].type, "rectangle", "最初に撮った 1 は捨てた")
    eq(c[2 + K].type, "image", "2 は残る")
    eq(c[2 + 60 * K].type, "image", "61 は残る")
    -- 出した時に見せた物は使ったことになる。1 を撮り直すと、使っていない物 (どれも見せたので、見せた順の最初 = 2) を捨てる
    F.advance(0); W.toggle(isTsu)
    W.toggle(isTsu)
    c = shownCanvases()[1]
    local images = 0
    for i = 1, 61 do if c[2 + (i - 1) * K].type == "image" then images = images + 1 end end
    eq(images, 60, "60 枚まで")
    -- × で閉じた窓は覚えておかない
    W = fresh()
    tsuWin(1); tsuWin(2)
    W.toggle(isTsu); F.advance(0)
    c = shownCanvases()[1]
    c._mouse(c, "mouseMove", "_canvas_", closeCenter(c, 1))
    click(c, closeCenter(c, 1))
    W.toggle(isTsu)
    eq(W.isShown(), false)
    W.toggle(isTsu)   -- 偽の close は窓を消さないので、1 はまだ並ぶ
    c = shownCanvases()[1]
    eq({ title(c, 1), c[2].type }, { "w1 - Tsuzuri", "rectangle" }, "閉じた窓の絵は覚えていない")
    eq(c[2 + K].type, "image", "ほかの窓の絵は覚えている")
end)

test("winlist.cycle", "状態遷移", "段を撮り終えたら次の段を準備する (集めて撮る)。次に押すと集め直さず、撮った絵ですぐ出す。撮り直さない", function()
    local W = fresh()
    local A = F.newApp({ bundle = "com.example.a", name = "A" })
    tsuWin(1, "t - Tsuzuri")
    F.addWindow({ app = A, id = 2, title = "a", screen = 1, frame = { x = 0, y = 0, w = 800, h = 500 } })
    F.addWindow({ app = A, id = 3, title = "b", screen = 1, frame = { x = 0, y = 0, w = 800, h = 500 } })
    F.world().snapshots[2], F.world().snapshots[3] = "snap2", "snap3"
    local calls = 0
    local stages = {
        function() return W.windowsOf(isTsu) end,
        function() calls = calls + 1; return W.windowsOf(function(app) return app:name() == "A" end) end,
    }
    W.cycle(stages)
    eq(calls, 0, "出した時はまだ集めない")
    F.advance(0)
    eq(calls, 1, "1 段目を撮り終えたら集める")
    eq(F.world().snapshotCalls, { 1, 2, 3 }, "続けて 2 段目も撮っておく")
    eq(W.isShown(), true); eq(#shownCanvases(), 1, "準備の間も 1 段目を出したまま")
    W.cycle(stages)
    eq(calls, 1, "2 段目は集め直さない")
    local c = shownCanvases()[1]
    eq({ title(c, 1), c[2].image, c[2 + K].image }, { "a", "snap2", "snap3" }, "出した瞬間から撮った絵")
    F.advance(0)
    eq(F.world().snapshotCalls, { 1, 2, 3 }, "撮り直さない")
    eq(F.activeTimers(), 0, "最後の段の後は準備しない")
    W.cycle(stages)
    eq(W.isShown(), false)
    -- 閉じたら準備は捨てる。また 1 段目から集め直す
    W.cycle(stages); F.advance(0)
    eq(calls, 2)
end)

test("winlist.cycle", "状態遷移", "準備の途中で押したら、準備できた分はその絵、残りは前の絵か灰色の板で出して続きを撮る。準備前に押したら今までどおり集める", function()
    local W = fresh()
    local A = F.newApp({ bundle = "com.example.a", name = "A" })
    tsuWin(1, "t - Tsuzuri")
    for id = 2, 4 do
        F.addWindow({ app = A, id = id, title = "a" .. id, screen = 1, frame = { x = 0, y = 0, w = 800, h = 500 } })
        F.world().snapshots[id] = "snap" .. id
    end
    local calls = 0
    local stages = {
        function() return W.windowsOf(isTsu) end,
        function() calls = calls + 1; return W.windowsOf(function(app) return app:name() == "A" end) end,
    }
    W.cycle(stages)
    F.world().onSnapshot = function(id) if id == 2 then hs.timer.doAfter(0, function() W.cycle(stages) end) end end
    F.advance(0)
    F.world().onSnapshot = nil
    eq(calls, 1, "準備した窓をそのまま使う")
    local c = shownCanvases()[1]
    eq({ title(c, 1), title(c, 2), title(c, 3) }, { "a2", "a3", "a4" })
    eq(F.world().snapshotCalls, { 1, 2, 3, 4 }, "2 は準備で撮った。残りは出した後で撮る")
    eq({ c[2].image, c[2 + K].image, c[2 + 2 * K].image }, { "snap2", "snap3", "snap4" })
    -- 準備の前 (1 段目の絵を撮る前) に押した
    W = fresh()
    tsuWin(1, "t - Tsuzuri")
    F.addWindow({ app = A, id = 2, title = "a2", screen = 1, frame = { x = 0, y = 0, w = 800, h = 500 } })
    calls = 0
    W.cycle(stages); W.cycle(stages)
    eq(calls, 1, "準備が無ければ押した時に集める")
    eq(title(shownCanvases()[1], 1), "a2")
end)

test("winlist.cycle", "状態遷移", "1 段目で × で閉じた窓は、準備した次の段からも外す", function()
    local W = fresh()
    tsuWin(1); tsuWin(2)
    local stages = { function() return W.windowsOf(isTsu) end, function() return W.windowsOf(isTsu) end }
    W.cycle(stages); F.advance(0)
    local c = shownCanvases()[1]
    c._mouse(c, "mouseMove", "_canvas_", closeCenter(c, 1))
    click(c, closeCenter(c, 1))
    W.cycle(stages)
    c = shownCanvases()[1]
    eq({ #c, title(c, 1) }, { 1 + K, "w2 - Tsuzuri" }, "閉じた 1 は出さない")
end)

test("winlist.cycle", "状態遷移", "次の段の窓を集める間は前の段を出したまま (一瞬元の画面に戻らない)", function()
    local W = fresh()
    tsuWin(1)
    local seen
    local stages = {
        function() return W.windowsOf(isTsu) end,
        function() seen = #shownCanvases(); return W.windowsOf(isTsu) end,
    }
    W.cycle(stages)
    local first = shownCanvases()[1]
    W.cycle(stages)
    eq(seen, 1, "集めている時は 1 段目が出ている")
    eq(first._deleted, true, "集め終わってから 1 段目を捨てる")
    eq(#shownCanvases(), 1)
end)

test("winlist.click", "状態遷移", "押しただけでは何もしない (離した時に選ぶ)。一覧を出す前から押していたボタンを離しても何もしない。× で並べ直した後の離す方も効かない", function()
    local W = fresh()
    tsuWin(1); tsuWin(2)
    W.toggle(isTsu)
    local c = shownCanvases()[1]
    c._mouse(c, "mouseDown", "_canvas_", center(thumb(c, 1)))
    eq({ W.isShown(), c._deleted or false, F.world().actions }, { true, false, {} }, "押しただけでは閉じない")
    c._mouse(c, "mouseUp", "_canvas_", center(thumb(c, 1)))
    eq({ W.isShown(), F.world().actions }, { false, { { "focus", 1 }, { "raise", 1 } } }, "離した時に選ぶ")

    W = fresh(); tsuWin(1)
    W.toggle(isTsu)
    c = shownCanvases()[1]
    c._mouse(c, "mouseUp", "_canvas_", center(thumb(c, 1)))
    eq({ W.isShown(), F.world().actions }, { true, {} }, "押していないボタンを離しただけ")

    W = fresh(); tsuWin(1); tsuWin(2)
    W.toggle(isTsu)
    c = shownCanvases()[1]
    c._mouse(c, "mouseMove", "_canvas_", closeCenter(c, 1))
    click(c, closeCenter(c, 1))
    local c2 = shownCanvases()[1]
    c2._mouse(c2, "mouseUp", "_canvas_", center(thumb(c2, 1)))
    eq({ W.isShown(), F.world().actions }, { true, { { "close", 1 } } }, "並べ直した新しい一覧は、押されていない")
end)

T.run("winlist")
