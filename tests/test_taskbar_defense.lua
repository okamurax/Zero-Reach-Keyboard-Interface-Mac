-- 自作タスクバー (hammerspoon/taskbar.lua) の防御的な検査。test_taskbar.lua の続き。
-- 判定表 (出す窓・出さない窓)・境界値 (ボタン幅・クリック位置・debounce の締切・小窓の高さ)・
-- 状態遷移 (通知の積み下ろし)・異常系・性質 (ラベルの正規化)・負荷 (通知 1000 件) を見る。
--
--   /opt/homebrew/opt/lua@5.4/bin/lua5.4 tests/test_taskbar_defense.lua
--
-- 内部の関数 (normalize・labelFor など) は debug.getupvalue で取り出して直接たたく (本体は変えない)。

local here = arg[0]:match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local F = require("hs_fake")
local T = require("lua_test")
local test, eq, ok = T.test, T.eq, T.ok
local HS_DIR = os.getenv("ZR_HS_DIR") or (here .. "/../hammerspoon")

------------------------------------------------------------------------
-- 道具
------------------------------------------------------------------------
local function boot(opts)
    opts = opts or {}
    F.reset()
    local w = F.world()
    if opts.now then w.now = opts.now end
    if opts.screens then
        for i, s in ipairs(opts.screens) do F.addScreen(s.id or i, s.full, s.vis) end
    elseif not opts.noScreen then
        F.addScreen(1, { x = 0, y = 0, w = opts.w or 1920, h = opts.h or 1080 }, opts.vis)
    end
    local tb = F.loadTaskbar(HS_DIR)
    if opts.before then opts.before(w) end
    tb.start()
    F.advance(opts.first or 0.2)
    return tb
end

local function app(bundle, name, extra)
    local spec = { bundle = bundle, name = name }
    for k, v in pairs(extra or {}) do spec[k] = v end
    return F.newApp(spec)
end

local function refreshCount() return F.world().allWindowsCalls end

local function hasLog(pattern)
    for _, l in ipairs(F.world().logs) do if l:find(pattern) then return true end end
    return false
end
local function countLogs(pattern)
    local n = 0
    for _, l in ipairs(F.world().logs) do if l:find(pattern) then n = n + 1 end end
    return n
end

local function upvalue(fn, name)
    for i = 1, 255 do
        local n, v = debug.getupvalue(fn, i)
        if not n then break end
        if n == name then return v end
    end
    error("upvalue " .. name .. " が見つからない")
end

-- taskbar.lua の内部の関数を取り出す (読み込み直すたびに別物なので毎回引く)
local function internals(tb)
    local schedule = upvalue(tb.requestRefresh, "scheduleRefresh")
    local refresh = upvalue(schedule, "refresh")
    local renderBar = upvalue(refresh, "renderBar")
    local renderToasts = upvalue(refresh, "renderToasts")
    local labelFor = upvalue(renderBar, "labelFor")
    return {
        refresh = refresh,
        labelFor = labelFor,
        normalize = upvalue(labelFor, "normalize"),
        strip = upvalue(labelFor, "stripAppSegment"),
        clockText = upvalue(renderBar, "clockText"),
        wrappedLines = upvalue(renderToasts, "wrappedLines"),
        dismissNotice = upvalue(upvalue(renderToasts, "onToastMouse"), "dismissNotice"),
        notices = function() return upvalue(tb.pushNotice, "notices") end,
    }
end

-- 小窓 1 枚ずつ { y, h, texts } を、canvas に描いた順 (= 新しい順) に
local function cards(c)
    local r = {}
    for i = 1, #c do
        local e = c[i]
        if e.type == "rectangle" then
            r[#r + 1] = { y = e.frame.y - 0.5, h = e.frame.h + 1, texts = {}, frames = {} }
        elseif e.type == "text" then
            local card = r[#r]
            card.texts[#card.texts + 1] = e.text
            card.frames[#card.frames + 1] = e.frame
        end
    end
    return r
end

local function titlesOf(c)
    local r = {}
    for _, card in ipairs(cards(c)) do r[#r + 1] = card.texts[3] end
    return r
end

-- 全画面の小窓の題 (画面が 1 枚の前提)。小窓が無ければ {}
local function shownTitles()
    local cs = F.toastCanvases()
    if #cs == 0 then return {} end
    return titlesOf(cs[1])
end

local function clickAt(c, y, right)
    F.world().mouse = { left = not right, right = right or false }
    F.click(c, 100, y)
    F.world().mouse = { left = true, right = false }
end

local function clickCard(c, k, right)
    clickAt(c, cards(c)[k].y + 5, right)
end

------------------------------------------------------------------------
-- debounce と締切
------------------------------------------------------------------------
-- 2 進で割り切れる時刻から始め、締切の計算に丸めが入らないようにする
local function bootExact()
    local tb = boot({ now = 1024, first = 0.25 })
    return tb
end

test("taskbar.debounce", "境界値", "イベントから 0.2 秒ちょうどで refresh。0.199 秒ではまだ", function()
    bootExact()
    local n0 = refreshCount()
    F.fireWindow("windowCreated")
    F.advance(0.199)
    eq(refreshCount(), n0)
    F.advance(0.001)
    eq(refreshCount(), n0 + 1)
end)

test("taskbar.debounce", "境界値", "0.125 秒おきに 8 回来ると、締切 (最初から 1.0 秒) ちょうどで 1 回。0.9375 秒ではまだ", function()
    bootExact()
    local n0 = refreshCount()
    for i = 1, 8 do
        F.fireWindow("windowTitleChanged")
        if i < 8 then F.advance(0.125) end
    end
    -- 最後のイベントは 0.875 秒。純粋な trailing なら 1.075 秒だが、締切で 1.0 秒に丸める
    F.advance(0.0625)
    eq(refreshCount(), n0, "0.9375 秒")
    F.advance(0.0625)
    eq(refreshCount(), n0 + 1, "1.0 秒")
    F.advance(0.5)
    eq(refreshCount(), n0 + 1, "その後は走らない")
end)

test("taskbar.debounce", "状態遷移", "締切で flush した後の次のイベントは新しいバースト (締切を引き継がず 0.2 秒の trailing)", function()
    bootExact()
    for _ = 1, 8 do F.fireWindow("windowTitleChanged"); F.advance(0.125) end
    local n0 = refreshCount()
    F.fireWindow("windowTitleChanged")
    F.advance(0.125)
    eq(refreshCount(), n0, "締切が残っていれば即時になるはずが、まだ")
    F.advance(0.075)
    eq(refreshCount(), n0 + 1)
end)

------------------------------------------------------------------------
-- 出す窓・出さない窓 (snapshotWindow の判定表)
------------------------------------------------------------------------
local WINAPP = "com.parallels.winapp.abc"
local FILTER_ROWS = {
    -- { 名前, app の指定, 窓の指定, 出るか }
    { "標準窓", { bundle = "com.a" }, { standard = true, title = "t" }, true },
    { "標準窓 (題が空)", { bundle = "com.a" }, { standard = true, title = "" }, true },
    { "標準窓 (題が nil)", { bundle = "com.a" }, { standard = true, titleNil = true }, true },
    { "標準窓 (bundleID nil)", { bundle = nil }, { standard = true, title = "t" }, true },
    { "アプリが取れない", { bundle = "com.a" }, { standard = true, title = "t", gone = true }, false },
    { "Hammerspoon", { bundle = "org.hammerspoon.Hammerspoon" }, { standard = true, title = "t" }, false },
    { "DownloadsShelf", { bundle = "local.zero-reach.downloads-shelf" }, { standard = true, title = "t" }, false },
    { "画面が取れない", { bundle = "com.a" }, { standard = true, title = "t", screen = false }, false },
    { "最小化中の標準窓", { bundle = "com.a" }, { standard = true, title = "t", minimized = true }, true },
    { "非標準 AXWindow (パレット)", { bundle = "com.a" }, { standard = false, title = "t", role = "AXWindow" }, false },
    { "非標準 AXLayoutArea (Bridge)", { bundle = "com.a" }, { standard = false, title = "t", role = "AXLayoutArea" }, true },
    { "非標準 AXLayoutArea 無題", { bundle = "com.a" }, { standard = false, title = "", role = "AXLayoutArea" }, false },
    { "非標準 role nil", { bundle = "com.a" }, { standard = false, title = "t", roleNil = true }, false },
    { "非標準 bundleID nil AXWindow", { bundle = nil }, { standard = false, title = "t", role = "AXWindow" }, false },
    { "Finder hide 中・非標準・題あり", { bundle = "com.apple.finder", hidden = true }, { standard = false, title = "D", role = "AXWindow" }, true },
    { "Finder hide 中・非標準・無題", { bundle = "com.apple.finder", hidden = true }, { standard = false, title = "", role = "AXWindow" }, false },
    { "Finder 表示中・非標準・題あり", { bundle = "com.apple.finder" }, { standard = false, title = "D", role = "AXWindow" }, false },
    { "Finder hide 中・標準", { bundle = "com.apple.finder", hidden = true }, { standard = true, title = "" }, true },
    { "ほかのアプリ hide 中・非標準", { bundle = "com.a", hidden = true }, { standard = false, title = "D", role = "AXWindow" }, false },
    { "Parallels AXUnknown 題あり", { bundle = WINAPP }, { standard = false, title = "t", subrole = "AXUnknown" }, true },
    { "Parallels AXUnknown 無題", { bundle = WINAPP }, { standard = false, title = "", subrole = "AXUnknown" }, false },
    { "Parallels AXDialog", { bundle = WINAPP }, { standard = false, title = "t", subrole = "AXDialog" }, false },
    { "Parallels もどき (winappX)", { bundle = "com.parallels.winappX.a" }, { standard = false, title = "t", subrole = "AXUnknown" }, false },
    { "Parallels もどき (前に付け足し)", { bundle = "x.com.parallels.winapp.a" }, { standard = false, title = "t", subrole = "AXUnknown" }, false },
    { "Parallels の AXLayoutArea (Bridge 特例が先)", { bundle = WINAPP }, { standard = false, title = "t", role = "AXLayoutArea", subrole = "AXDialog" }, true },
}

test("taskbar.filter", "判定表", "出す窓の判定表 (アプリ・除外 bundle・標準・Finder 特例・role・Parallels 特例・画面 の 25 通り)", function()
    for _, r in ipairs(FILTER_ROWS) do
        boot({ before = function()
            local a = app(r[2].bundle, "App", { hidden = r[2].hidden })
            local spec = { app = a, id = 1, title = r[3].title, screen = (r[3].screen ~= false) and 1 or nil,
                           standard = r[3].standard, role = r[3].role, subrole = r[3].subrole,
                           minimized = r[3].minimized, gone = r[3].gone }
            local win = F.addWindow(spec)
            if r[3].titleNil then win._title = nil end
            if r[3].roleNil then win._role = nil end
        end })
        eq(#F.labels(F.bars()[1]), r[4] and 1 or 0, r[1])
    end
end)

test("taskbar.filter", "境界値", "app:isHidden() が nil・app:name() が nil・win:isMinimized() が nil でも落ちずに出す (nil は偽・名前は空)", function()
    boot({ before = function()
        local a = app("com.a", nil)
        a.hidden = nil
        a.appName = nil
        local win = F.addWindow({ app = a, id = 1, title = "t", screen = 1 })
        win.minimized = nil
    end })
    eq(F.labels(F.bars()[1]), { "t" })
    eq(F.elements(F.bars()[1], "text")[1].textColor, { white = 0.83 }, "通常の色")
end)

------------------------------------------------------------------------
-- 並び
------------------------------------------------------------------------
test("taskbar.sort", "同値分割", "【現状仕様として固定】アプリ名の並びはバイト順 (大文字が先、多バイトは後ろ)。同じアプリ内は ID の数の順 (2 < 10)", function()
    boot({ before = function()
        F.addWindow({ app = app("z", "ärger"), id = 1, title = "u", screen = 1 })
        F.addWindow({ app = app("a", "alpha"), id = 10, title = "a10", screen = 1 })
        F.addWindow({ app = app("a", "alpha"), id = 2, title = "a2", screen = 1 })
        F.addWindow({ app = app("b", "Beta"), id = 3, title = "b", screen = 1 })
        F.addWindow({ app = app("c", "Zeta"), id = 4, title = "z", screen = 1 })
    end })
    eq(F.labels(F.bars()[1]), { "Beta  b", "Zeta  z", "alpha  a2", "alpha  a10", "ärger  u" })
end)

test("taskbar.sort", "境界値", "【現状仕様として固定】ID が取れない (nil) 窓は 0 として先頭へ。同じアプリで 2 枚とも nil なら 2 枚の前後は決まらない (table.sort は安定でない)", function()
    local w1, w2
    boot({ before = function()
        local a = app("a", "A")
        F.addWindow({ app = a, id = 5, title = "five", screen = 1 })
        w1 = F.addWindow({ app = a, id = nil, title = "one", screen = 1 })
        w2 = F.addWindow({ app = a, id = nil, title = "two", screen = 1 })
    end })
    local function check()
        local l = F.labels(F.bars()[1])
        eq(#l, 3)
        local firstTwo = { l[1], l[2] }
        table.sort(firstTwo)
        eq(firstTwo, { "A  one", "A  two" }, "nil の 2 枚が先頭")
        eq(l[3], "A  five")
    end
    check()
    local w = F.world()
    w.windows = { w2, w1, w.windows[1] }
    F.fireWindow("windowTitleChanged"); F.advance(0.2)
    check()
end)

------------------------------------------------------------------------
-- ラベル (normalize / stripAppSegment / labelFor)
------------------------------------------------------------------------
local NBSP, IDSP, ZWSP, BOM = "\194\160", "\227\128\128", "\226\128\139", "\239\187\191"
local KV, KSV = "\227\130\153", "\227\130\154"

test("taskbar.label", "同値分割", "normalize: NBSP・全角空白は空白に、U+200B・BOM・制御文字は消し、前後の空白を落とし、NFD の仮名を合成する", function()
    local I = internals(boot())
    local cases = {
        { "a" .. NBSP .. "b", "a b" },
        { "a" .. IDSP .. "b", "a b" },
        { "a" .. ZWSP .. "b", "ab" },
        { BOM .. "ab", "ab" },
        { "a\0b\tc\rd\ne\127f", "abcdef" },
        { "  \t a b \t ", "a b" },
        { NBSP .. IDSP .. " x " .. IDSP .. NBSP, "x" },
        { "テ" .. KV .. "スクトッフ" .. KSV, "デスクトップ" },
        { "あ" .. KV, "あ" .. KV, "表に無い組は合成しない" },
        { KV .. "テ", KV .. "テ", "記号が先なら合成しない" },
        { "", "" },
        { IDSP, "" },
    }
    for _, c in ipairs(cases) do eq(I.normalize(c[1]), c[2], c[3] or string.format("%q", c[1])) end
end)

test("taskbar.label", "同値分割", "stripAppSegment: アプリ名が空なら題をそのまま返す。空の段は捨てる", function()
    local I = internals(boot())
    eq(I.strip("a - b", ""), "a - b")
    eq(I.strip(" - x - ", ""), " - x - ", "アプリ名が空なら正規化もしない")
    eq(I.strip("a -  - b", "App"), "a - b")
    eq(I.strip("App - App", "App"), "")
end)

test("taskbar.label", "境界値", "前方一致で落とす段の長さは 4 バイトから (3 バイトは残す)。【現状仕様として固定】数えるのは文字でなくバイト (日本語 2 文字 = 6 バイトでも落ちる)", function()
    local I = internals(boot())
    eq(I.strip("doc - Adob", "Adobe Bridge 2026"), "doc", "4 バイト")
    eq(I.strip("doc - Ado", "Adobe Bridge 2026"), "doc - Ado", "3 バイト")
    eq(I.strip("文書 - 日本", "日本語アプリ"), "文書", "日本語 2 文字")
    eq(I.strip("文書 - 日", "日本語アプリ"), "文書 - 日", "日本語 1 文字 = 3 バイト")
end)

test("taskbar.label", "境界値", "版番号の段: アプリ名 (4 バイト以上) + 空白 + v? + 数字と点 だけ。【現状仕様として固定】\" .\" だけでも版番号扱い", function()
    local I = internals(boot())
    eq(I.strip("n - Obsidian 1", "Obsidian"), "n")
    eq(I.strip("n - Obsidian v1.2.3", "Obsidian"), "n")
    eq(I.strip("n - Obsidian .", "Obsidian"), "n", "点だけ")
    eq(I.strip("n - Obsidian 1.2a", "Obsidian"), "n - Obsidian 1.2a", "英字入り")
    eq(I.strip("n - Obsidian  1.2", "Obsidian"), "n - Obsidian  1.2", "空白 2 つ")
    eq(I.strip("n - Obsidian V1", "Obsidian"), "n - Obsidian V1", "大文字 V")
    eq(I.strip("n - Arc 1.0", "Arc"), "n - Arc 1.0", "アプリ名 3 バイトは版番号の規則を使わない")
end)

test("taskbar.label", "同値分割", "labelFor: アプリ名が空なら題だけ、題も空なら空。題が空白と NUL だけならアプリ名だけ。別名は正規化の後に引く", function()
    local I = internals(boot())
    eq(I.labelFor({ appName = "", title = "a - b" }), "a - b")
    eq(I.labelFor({ appName = "", title = "" }), "")
    eq(I.labelFor({ appName = "TextEdit", title = " \0 " }), "TextEdit")
    eq(I.labelFor({ appName = "Google" .. NBSP .. "Chrome", title = "x" }), "Chrome  x", "NBSP 入りのアプリ名も別名に当たる")
    eq(I.labelFor({ appName = "Arc", title = "Arc 1.0" }), "Arc  1.0", "【現状仕様として固定】段に割れない題は先頭のアプリ名だけ削る")
    eq(I.labelFor({ appName = "Arc", title = "Arc " }), "Arc", "削った残りが空なら題はアプリ名だけ扱い")
end)

-- 正規化で消える文字 (ゼロ幅・制御文字) が仮名の基底と結合記号の間にあると、1 回目は合成されず 2 回目で合成される。
-- これは仕様が決まっていない所なので下で現状を固定し、性質の検査からはこの形だけを除く
local function splitsKana(s)
    for _, mark in ipairs({ KV, KSV }) do
        local from = 1
        while true do
            local p = s:find(mark, from, true)
            if not p then break end
            local before3 = s:sub(math.max(1, p - 3), p - 1)
            if s:sub(p - 1, p - 1):find("%c") or before3 == ZWSP or before3 == BOM then return true end
            from = p + 1
        end
    end
    return false
end

test("taskbar.label", "性質", "normalize は冪等 (2 回かけても同じ)、制御文字を残さず、前後に ASCII の空白を残さない。labelFor も制御文字を残さず落ちない", function()
    local I = internals(boot())
    local alphabet = { "a", "Z", "1", " ", "-", " - ", NBSP, IDSP, ZWSP, BOM, "\0", "\t", "\r", "\n", "\127", "\31",
                       "テ", "ハ", "あ", KV, KSV, "é", "Code", "Obsidian", "Google Chrome", "1.2", "v" }
    local N = T.fuzzN(5000)
    local exempt = 0
    for i = 1, N do
        local parts = {}
        for k = 1, math.random(0, 12) do parts[k] = alphabet[math.random(1, #alphabet)] end
        local s = table.concat(parts)
        local n1 = I.normalize(s)
        ok(not n1:find("%c"), i .. ": 制御文字が残る " .. string.format("%q", s))
        ok(not n1:find("^%s") and not n1:find("%s$"), i .. ": 前後の空白 " .. string.format("%q", s))
        if splitsKana(s) then
            exempt = exempt + 1
        else
            eq(I.normalize(n1), n1, i .. ": 冪等でない " .. string.format("%q", s))
        end
        local parts2 = {}
        for k = 1, math.random(0, 6) do parts2[k] = alphabet[math.random(1, #alphabet)] end
        local okLabel, label = pcall(I.labelFor, { appName = table.concat(parts2), title = s })
        ok(okLabel, i .. ": labelFor が落ちた " .. tostring(label))
        ok(not label:find("%c"), i .. ": ラベルに制御文字")
    end
    ok(exempt < N / 2, "除外が多すぎる (" .. exempt .. ")")
end)

test("taskbar.label", "性質", "【現状仕様として固定】ゼロ幅・制御文字が仮名と結合記号の間にあると normalize は冪等でない (2 回目で合成される)", function()
    local I = internals(boot())
    local s = "テ" .. ZWSP .. KV
    eq(I.normalize(s), "テ" .. KV)
    eq(I.normalize(I.normalize(s)), "デ")
end)

------------------------------------------------------------------------
-- アイコン
------------------------------------------------------------------------
test("taskbar.icon", "判定表", "アイコンの引き先: 登録あり → bundle、登録なし+パスあり → パス、登録なし+パス nil/空 → bundle、bundleID nil/空 → 引かない", function()
    local rows = {
        { "登録あり", "com.reg", "/Applications/R.app", "/x.app", { bundle = 1, file = 0 }, "img-reg" },
        { "登録なし パスあり", "com.tmp", nil, "/tmp/t.app", { bundle = 0, file = 1 }, "icon:/tmp/t.app" },
        { "登録なし パス nil", "com.tmp", nil, nil, { bundle = 1, file = 0 }, nil },
        { "登録なし パス空", "com.tmp", nil, "", { bundle = 1, file = 0 }, nil },
    }
    for _, r in ipairs(rows) do
        boot({ before = function(w)
            w.icons["com.reg"] = "img-reg"
            if r[3] then w.appPaths[r[2]] = r[3] end
            F.addWindow({ app = app(r[2], "A", { path = r[4] }), id = 1, title = "t", screen = 1 })
        end })
        local w = F.world()
        local bundleCalls = w.iconCalls.bundle[r[2]] or 0
        local fileCalls = 0
        for _, n in pairs(w.iconCalls.file) do fileCalls = fileCalls + n end
        eq({ bundle = bundleCalls, file = fileCalls }, r[5], r[1])
        local imgs = F.elements(F.bars()[1], "image")
        eq(imgs[1] and imgs[1].image, r[6], r[1] .. " の画像")
    end
    for _, bid in ipairs({ "", false }) do
        boot({ before = function()
            local a = app(bid or nil, "A")
            F.addWindow({ app = a, id = 1, title = "t", screen = 1 })
        end })
        local w = F.world()
        eq(next(w.iconCalls.bundle), nil, "bundleID " .. tostring(bid) .. " は引かない")
        eq(next(w.iconCalls.file), nil)
    end
end)

test("taskbar.icon", "状態遷移", "取れたアイコンは覚えて二度と引かない。取れない間は refresh ごとに引き直す", function()
    boot({ before = function(w)
        w.icons["com.ok"] = "img"
        F.addWindow({ app = app("com.ok", "A"), id = 1, title = "t", screen = 1 })
        F.addWindow({ app = app("com.none", "B"), id = 2, title = "u", screen = 1 })
    end })
    for _ = 1, 3 do F.fireWindow("windowTitleChanged"); F.advance(0.2) end
    local calls = F.world().iconCalls.bundle
    eq(calls["com.ok"], 1, "覚えている")
    eq(calls["com.none"], 4, "毎回引き直す")
end)

------------------------------------------------------------------------
-- ボタン幅と溢れ
------------------------------------------------------------------------
local function buttonsOf(bar)
    local r = F.elements(bar, "rectangle")
    table.remove(r, 1)   -- 背景
    return r
end

test("taskbar.layout", "境界値", "ボタン幅の上限 210: 1 枚で floor(幅 - 167) が 209 / 210 / 211 の 3 点", function()
    for _, c in ipairs({ { 376, 209 }, { 377, 210 }, { 378, 210 } }) do
        boot({ w = c[1], before = function()
            F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1 })
        end })
        eq(buttonsOf(F.bars()[1])[1].frame.w, c[2], "幅 " .. c[1])
    end
end)

test("taskbar.layout", "境界値", "ボタン幅の下限 60 と溢れ: 10 枚で計算上 59 / 60 / 61 の 3 点。59 は 60 に丸めて 1 枚溢れる", function()
    for _, c in ipairs({ { 793, 60, 9 }, { 803, 60, 10 }, { 813, 61, 10 } }) do
        boot({ w = c[1], before = function()
            for i = 1, 10 do F.addWindow({ app = app("a", "A"), id = i, title = "x", screen = 1 }) end
        end })
        local b = buttonsOf(F.bars()[1])
        eq(b[1].frame.w, c[2], "幅 " .. c[1])
        eq(#b, c[3], "幅 " .. c[1] .. " の枚数")
        eq(hasLog("1 window%(s%) hidden"), c[3] == 9, "溢れのログ")
        local last = b[#b].frame
        ok(last.x + last.w <= c[1] - 6 - 143 - 12, "時計の手前に収まる")
    end
end)

test("taskbar.layout", "状態遷移", "【現状仕様として固定】見えるボタン (ID と題) が前と同じなら、窓の数が変わってもボタン幅を描き直さず、溢れのログも出ない (signature にボタン幅と溢れ数が入っていない)", function()
    local wins = {}
    boot({ w = 793, before = function()
        for i = 1, 10 do wins[i] = F.addWindow({ app = app("a", "A"), id = i, title = "x", screen = 1 }) end
    end })
    local function width() return buttonsOf(F.bars()[1])[1].frame.w end
    local function nButtons() return #buttonsOf(F.bars()[1]) end
    eq({ countLogs("window%(s%) hidden"), width(), nButtons() }, { 1, 60, 9 }, "10 枚: 幅 60 で 9 枚、1 枚溢れてログ")
    -- 9 枚に減ると計算上は幅 66 で全部入るが、見えるボタンは同じ 9 枚なので描き直さない
    F.removeWindow(wins[10])
    F.fireWindow("windowDestroyed"); F.advance(0.2)
    eq({ countLogs("window%(s%) hidden"), width(), nButtons() }, { 1, 60, 9 }, "9 枚: 幅 60 のまま")
    -- 題が変われば描き直して幅 66 になる。溢れは 0 (0 に戻る時はログを出さない)
    wins[1]._title = "y"
    F.fireWindow("windowTitleChanged"); F.advance(0.2)
    eq({ countLogs("window%(s%) hidden"), width(), nButtons() }, { 1, 66, 9 }, "描き直し")
    -- また 10 枚にすると 1 枚溢れるが、見えるボタンは同じ 9 枚なので描き直さず、溢れのログも出ない
    wins[10] = F.addWindow({ app = app("a", "A"), id = 10, title = "x", screen = 1 })
    F.fireWindow("windowCreated"); F.advance(0.2)
    eq({ countLogs("window%(s%) hidden"), width(), nButtons() }, { 1, 66, 9 }, "黙って溢れる")
    -- 次に見た目が変わった時にやっと溢れのログが出る
    wins[1]._title = "z"
    F.fireWindow("windowTitleChanged"); F.advance(0.2)
    eq({ countLogs("window%(s%) hidden"), width(), nButtons() }, { 2, 60, 9 })
end)

test("taskbar.layout", "境界値", "窓が 0 枚: 背景と時計だけ、クリック領域なし", function()
    boot()
    local b = F.bars()[1]
    eq(#b, 2)
    eq(b[1].type, "rectangle"); eq(b[2].id, "clock")
end)

------------------------------------------------------------------------
-- クリック
------------------------------------------------------------------------
local function twoButtons()
    boot({ before = function()
        F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1 })
        F.addWindow({ app = app("b", "B"), id = 2, title = "y", screen = 1 })
    end })
    return F.bars()[1]
end

test("taskbar.click", "境界値", "ボタンの当たり判定は x1..x2 の両端を含む (1 枚目 6..216、2 枚目 220..430)。隙間・左端の外は空き領域", function()
    local rows = {
        { 5.9, nil }, { 6, 1 }, { 216, 1 }, { 216.1, nil }, { 219.9, nil }, { 220, 2 }, { 430, 2 }, { 430.1, nil },
    }
    for _, r in ipairs(rows) do
        local b = twoButtons()
        F.click(b, r[1])
        if r[2] then
            eq(F.world().actions, { { "focus", r[2] }, { "raise", r[2] } }, "x=" .. r[1])
        else
            eq(F.world().actions, {}, "x=" .. r[1] .. " は空き領域")
        end
    end
end)

test("taskbar.click", "境界値", "上端の透明帯: y < 4 は無視、y = 4 から受け付ける", function()
    local b = twoButtons()
    F.click(b, 100, 3.999)
    eq(F.world().actions, {})
    F.click(b, 100, 4)
    eq(F.world().actions, { { "focus", 1 }, { "raise", 1 } })
end)

test("taskbar.click", "同値分割", "時計の上のクリックは空き領域扱い (2 回でデスクトップ表示)。mouseDown 以外は無視", function()
    local b = twoButtons()
    local x = F.clock(b).frame.x + 10
    b._mouse(b, "mouseUp", 1, x, 20)
    b._mouse(b, "mouseUp", 1, x, 20)
    eq(F.world().spaces.showDesktop, 0, "mouseUp は無視")
    F.click(b, x); F.click(b, x)
    eq(F.world().spaces.showDesktop, 1)
end)

test("taskbar.click", "境界値", "空き領域のダブルクリック: 間が 0.5 秒ちょうどは別々、0.4999 秒なら成立", function()
    for _, c in ipairs({ { 0.5, 0 }, { 0.4999, 1 } }) do
        local b = twoButtons()
        local w = F.world()
        w.now = 4096
        F.click(b, 1000)
        w.now = 4096 + c[1]
        F.click(b, 1000)
        eq(w.spaces.showDesktop, c[2], "間 " .. c[1])
    end
end)

test("taskbar.click", "状態遷移", "空き領域のダブルクリックは同じバーの上だけ: 画面 A → B では成立せず、続けて B なら成立", function()
    boot({ screens = {
        { id = 1, full = { x = 0, y = 0, w = 1920, h = 1080 } },
        { id = 2, full = { x = 1920, y = 0, w = 1920, h = 1080 } },
    } })
    local byX = {}
    for _, b in ipairs(F.bars()) do byX[b._frame.x] = b end
    local s = F.world().spaces
    F.click(byX[0], 1000)
    F.advance(0.1)
    F.click(byX[1920], 1000)
    eq(s.showDesktop, 0, "別のバー")
    F.advance(0.1)
    F.click(byX[1920], 1000)
    eq(s.showDesktop, 1, "同じバーの 2 回目")
end)

test("taskbar.click", "状態遷移", "【現状仕様として固定】空き領域で 左 → 右 → 左 (0.5 秒以内) は、右 (Mission Control) を挟んでも 2 回目の左でデスクトップ表示", function()
    local b = twoButtons()
    local w = F.world()
    F.click(b, 1000)
    w.mouse = { left = false, right = true }
    F.click(b, 1000)
    w.mouse = { left = true, right = false }
    F.click(b, 1000)
    eq({ w.spaces.missionControl, w.spaces.showDesktop }, { 1, 1 })
end)

------------------------------------------------------------------------
-- 時計
------------------------------------------------------------------------
test("taskbar.clock", "境界値", "時計の書式: 年の頭は 西暦 - 2018 を 2 桁。【現状仕様として固定】2018 年は 00、2019 年 1 月 (まだ平成) も 01、2118 年は 3 桁", function()
    local I = internals(boot())
    local function at(y, mo, d, h, mi, s) return os.time({ year = y, month = mo, day = d, hour = h, min = mi, sec = s }) end
    eq(I.clockText(at(2026, 12, 20, 0, 0, 0)), "08/2026年12月20日(日)\n00:00:00")
    eq(I.clockText(at(2026, 12, 19, 23, 59, 59) + 0.999), "08/2026年12月19日(土)\n23:59:59", "端数は切り捨て")
    eq(I.clockText(at(2018, 6, 1, 12, 0, 0)), "00/2018年06月01日(金)\n12:00:00")
    eq(I.clockText(at(2019, 1, 1, 0, 0, 0)), "01/2019年01月01日(火)\n00:00:00")
    eq(I.clockText(at(2118, 1, 1, 0, 0, 0)), "100/2118年01月01日(土)\n00:00:00")
end)

test("taskbar.clock", "境界値", "次の書き換えは秒の頭 + 0.01: x.99 秒なら 0.02 秒後、x.00 秒なら 1.01 秒後", function()
    local tb = boot({ now = 2000.99, first = 0 })
    ok(tb)
    -- start の中の tickClock が 2000.99 で 1 回書き、次は 2001.01
    local w = F.world()
    local nextAt
    for _, t in ipairs(w.timers) do
        if t.active and not t.every and t.fn == upvalue(upvalue(tb.start, "startClock"), "tickClock") then nextAt = t.at end
    end
    ok(nextAt, "時計のタイマー")
    ok(math.abs(nextAt - 2001.01) < 1e-9, "次は 2001.01 (実際 " .. tostring(nextAt) .. ")")
end)

test("taskbar.clock", "異常系", "描画が途中で 1 回失敗しても (時計の要素番号が古いまま)、時計が永久に止まってはいけない", function()
    local win
    local tb = boot({ now = os.time({ year = 2026, month = 12, day = 19, hour = 10, min = 0, sec = 0 }) + 0.5, before = function(w)
        w.catchTimerErrors = true
        win = F.addWindow({ app = app("a", "A"), id = 1, title = "ok", screen = 1 })
    end })
    ok(tb)
    local w = F.world()
    local b = F.bars()[1]
    -- タイトルが変わった回の描画が、文字の測定で 1 回だけ失敗する (replaceElements の後)
    win._title = "boom"
    w.measureFail = function(text) return text == "A  boom" end
    F.fireWindow("windowTitleChanged"); F.advance(0.2)
    ok(#w.timerErrors >= 1, "描画が失敗した")
    w.measureFail = nil
    F.advance(2)   -- 時計の書き換えがここで要素を見失う
    F.fireWindow("windowTitleChanged"); F.advance(0.2)   -- 描画は治る
    eq(F.labels(b), { "A  boom" }, "描画は治っている")
    F.advance(5)
    local I = internals(tb)
    eq(F.clock(b).text, I.clockText(w.now), "時計が今の時刻を指している")
end)

------------------------------------------------------------------------
-- 通知の小窓
------------------------------------------------------------------------
local function lines(n)
    local t = {}
    for i = 1, n do t[i] = "行" .. i end
    return table.concat(t, "\n")
end

test("taskbar.toast", "異常系", "普通の通知の後に画面より高い通知 (70 行) が来ても、小窓が 1 枚も無くなってはいけない (古い方は出し、右クリックの全消しができる)", function()
    local tb = boot()
    tb.pushNotice({ kind = "mail", title = "普通", text = "本文" })
    tb.pushNotice({ kind = "mail", title = "高い", text = lines(70) })
    local cs = F.toastCanvases()
    ok(#cs >= 1, "小窓が 1 枚も無い (右クリックで全消しできない)")
    local titles = titlesOf(cs[1])
    local found = false
    for _, t in ipairs(titles) do if t == "普通" then found = true end end
    ok(found, "収まる古い通知が、新しい方が高いだけで隠れる")
    clickCard(cs[1], 1, true)
    eq(#F.toastCanvases(), 0, "右クリックで全部消える")
    eq(#internals(tb).notices(), 0)
end)

test("taskbar.toast", "異常系", "画面より高い通知 1 件だけでも、小窓が 1 枚も無くなってはいけない (右クリックで消せるように)", function()
    local tb = boot()
    tb.pushNotice({ kind = "mail", title = "高い", text = lines(70) })
    ok(#F.toastCanvases() >= 1, "通知があるのに小窓が無い")
end)

local SEPARATORS = {
    { "\r", "CR (\\r)" },
    { "\226\128\168", "U+2028 LINE SEPARATOR" },
    { "\226\128\169", "U+2029 PARAGRAPH SEPARATOR" },
}
for _, sep in ipairs(SEPARATORS) do
    test("taskbar.toast", "異常系", "本文の改行が " .. sep[2] .. " でも、描かれる 4 行ぶんの高さを取る (最後の行が切れない)", function()
        local tb = boot()
        local text = table.concat({ "a", "b", "c", "d" }, sep[1])
        tb.pushNotice({ kind = "mail", title = "t", text = text })
        local card = cards(F.toastCanvases()[1])[1]
        eq(card.texts[4], text)
        ok(card.frames[4].h >= 15 * 4, "本文の枠の高さ " .. card.frames[4].h .. " < 4 行 (60)")
    end)
end

test("taskbar.toast", "同値分割", "改行が \\r\\n なら 2 行として数える (\\n で割るので CR は 1 行目の端に残るだけ)", function()
    local tb = boot()
    tb.pushNotice({ kind = "mail", title = "t", text = "a\r\nb" })
    eq(cards(F.toastCanvases()[1])[1].frames[4].h, 30)
end)

test("taskbar.toast", "境界値", "【現状仕様として固定】題も本文も空の小窓は 40px (題の行を取らない)", function()
    local tb = boot()
    tb.pushNotice({ kind = "mail", title = "", text = "" })
    local c = F.toastCanvases()[1]
    eq(c._frame.h, 40)
    eq(#cards(c)[1].texts, 3, "種類・時刻・題 (空) の 3 つ")
    eq(cards(c)[1].frames[3].h, 0)
end)

test("taskbar.toast", "境界値", "使える高さちょうど: 2 枚 (70+8+70=148) は 画面の高さ 199 で両方、198 で新しい 1 枚だけ", function()
    for _, c in ipairs({ { 199, { "二", "一" } }, { 198, { "二" } } }) do
        local tb = boot({ h = c[1] })
        tb.pushNotice({ kind = "mail", title = "一", text = "x" })
        tb.pushNotice({ kind = "mail", title = "二", text = "x" })
        eq(shownTitles(), c[2], "高さ " .. c[1])
        eq(F.toastCanvases()[1]._frame.y, c[1] - 43 - 8 - (#c[2] * 70 + (#c[2] - 1) * 8), "下端はタスクバーの 8 上")
    end
end)

test("taskbar.toast", "境界値", "使える高さはメニューバー (画面の使える上端) から。上端 25 なら 13 枚の積み (1006) は 1032 以上で入る", function()
    -- 高さ H、上端 25 → 使える高さ = (H - 43) - 8 - 25。13 枚 = 1006 → H >= 1082
    for _, c in ipairs({ { 1082, 13 }, { 1081, 12 } }) do
        local tb = boot({ h = c[1], vis = { x = 0, y = 25, w = 1920, h = c[1] - 25 } })
        for i = 1, 13 do tb.pushNotice({ kind = "mail", title = "n" .. i, text = "x" }) end
        eq(#shownTitles(), c[2], "高さ " .. c[1])
        ok(F.toastCanvases()[1]._frame.y >= 25, "メニューバーに掛からない")
    end
end)

test("taskbar.toast", "境界値", "小窓の当たり判定: 小窓の上端・下端ちょうどは含み、小窓の間 (8px) は何もしない", function()
    local tb = boot()
    tb.pushNotice({ kind = "mail", title = "一", text = "x" })
    tb.pushNotice({ kind = "mail", title = "二", text = "x" })
    local c = F.toastCanvases()[1]
    -- 新しい「二」が下 (y 78..148)、「一」が上 (0..70)、間が 70..78
    clickAt(c, 74)
    eq(titlesOf(c), { "二", "一" }, "間は何もしない")
    clickAt(c, 78)
    eq(titlesOf(c), { "一" }, "下の小窓の上端")
    clickAt(c, 70)
    eq(#F.toastCanvases(), 0, "残った小窓の下端 (y=70) でも当たる")
end)

test("taskbar.toast", "同値分割", "【現状仕様として固定】知らない種類はその文字のまま出す。届いた時刻は HH:MM", function()
    local tb = boot({ now = os.time({ year = 2026, month = 12, day = 19, hour = 7, min = 5, sec = 59 }) + 0.7 })
    tb.pushNotice({ kind = "fax", title = "t", text = "" })
    local t = cards(F.toastCanvases()[1])[1].texts
    eq({ t[1], t[2] }, { "fax", "07:05" })
end)

test("taskbar.toast", "状態遷移", "左クリックで消す時、onClick を呼ぶ時点でその通知はもう一覧から抜けている。【現状仕様として固定】onClick の中で次の通知を積むとそれも出る", function()
    local tb = boot()
    local I = internals(tb)
    local seen
    tb.pushNotice({ kind = "mail", title = "一", text = "", onClick = function()
        seen = #I.notices()
        tb.pushNotice({ kind = "mail", title = "中から", text = "" })
    end })
    tb.pushNotice({ kind = "mail", title = "二", text = "" })
    clickCard(F.toastCanvases()[1], 2)
    eq(seen, 1, "押した通知は先に抜く")
    eq(shownTitles(), { "中から", "二" })
end)

test("taskbar.toast", "状態遷移", "通知が無い時の右クリック・存在しない番号の dismiss は何も壊さない。全消しの後また積める", function()
    local tb = boot()
    tb.pushNotice({ kind = "mail", title = "一", text = "" })
    local c = F.toastCanvases()[1]
    clickCard(c, 1, true)
    eq(#F.toastCanvases(), 0)
    -- 存在しない番号
    internals(tb).dismissNotice(12345)
    eq(#F.toastCanvases(), 0)
    tb.pushNotice({ kind = "mail", title = "二", text = "" })
    eq(shownTitles(), { "二" })
end)

test("taskbar.toast", "状態遷移", "通知の積み下ろしを乱数で 600 回 (積む・左で 1 枚消す・右で全消し)、毎回 画面の小窓 = 手元の模型 (新しい順に 13 枚まで)", function()
    local tb = boot()
    local model, seq = {}, 0
    local N = T.fuzzN(600)
    for i = 1, N do
        local r = math.random()
        local cs = F.toastCanvases()
        if r < 0.55 or #cs == 0 then
            seq = seq + 1
            tb.pushNotice({ kind = "mail", title = "n" .. seq, text = "x" })
            model[#model + 1] = "n" .. seq
            if #model > 100 then table.remove(model, 1) end
        elseif r < 0.95 then
            local shown = cards(cs[1])
            local k = math.random(1, #shown)
            local title = shown[k].texts[3]
            clickCard(cs[1], k)
            for j, t in ipairs(model) do if t == title then table.remove(model, j); break end end
        else
            clickCard(cs[1], 1, true)
            model = {}
        end
        local want = {}
        for j = #model, math.max(1, #model - 12), -1 do want[#want + 1] = model[j] end
        eq(shownTitles(), want, i .. " 回目")
        local c = F.toastCanvases()[1]
        if #want > 0 then
            eq(c._frame.h, 70 * #want + 8 * (#want - 1), i .. " 回目の高さ")
            eq(c._frame.y + c._frame.h, 1037 - 8, i .. " 回目の下端")
        else
            eq(c, nil, "通知が無ければ小窓も無い")
        end
    end
end)

test("taskbar.toast", "負荷", "通知 1000 件: 残るのは新しい 100 件 (901〜1000)、捨てるたびにログ 1 行 (900 行)、小窓は 13 枚、canvas は 1 枚のまま", function()
    local tb = boot()
    local I = internals(tb)
    local before = #F.world().canvases
    for i = 1, 1000 do tb.pushNotice({ kind = "mail", title = "n" .. i, text = "秘密" .. i }) end
    local ns = I.notices()
    eq(#ns, 100)
    eq({ ns[1].title, ns[100].title }, { "n901", "n1000" })
    eq(countLogs("dropped the oldest"), 900)
    for _, l in ipairs(F.world().logs) do ok(not l:find("秘密"), "ログに本文") end
    eq(#shownTitles(), 13)
    eq(shownTitles()[1], "n1000")
    eq(#F.world().canvases - before, 1, "小窓の canvas は 1 枚だけ作る")
end)

test("taskbar.toast", "境界値", "上限ちょうど: 100 件目では捨てず、101 件目で 1 件 (一番古い物) 捨てる", function()
    local tb = boot()
    local I = internals(tb)
    for i = 1, 100 do tb.pushNotice({ kind = "mail", title = "n" .. i, text = "" }) end
    eq(#I.notices(), 100); eq(countLogs("dropped"), 0)
    tb.pushNotice({ kind = "mail", title = "n101", text = "" })
    eq(#I.notices(), 100); eq(countLogs("dropped"), 1)
    eq(I.notices()[1].title, "n2")
end)

test("taskbar.toast", "同値分割", "左 Dock の画面: 小窓の右端はタスクバー (可視領域) の右端に揃う", function()
    local tb = boot({ vis = { x = 80, y = 0, w = 1840, h = 1080 } })
    tb.pushNotice({ kind = "mail", title = "t", text = "x" })
    local c = F.toastCanvases()[1]
    eq(c._frame.x + c._frame.w, 80 + 1840)
end)

------------------------------------------------------------------------
-- 生存監視の値 (secondsSinceRefresh)
------------------------------------------------------------------------
test("taskbar.watchdog", "状態遷移", "経過秒: 描画が失敗し続ける間は増え続け (例外の回は進めない)、治れば 0 に戻る。stop 後も nil にしない (HS-S8 の修正: nil で見送るのはディスプレイスリープ中だけ)", function()
    local tb = boot({ before = function(w) w.catchTimerErrors = true end })
    local w = F.world()
    eq(tb.secondsSinceRefresh(), 0)
    w.fail.allWindows = true
    F.advance(40)
    ok(tb.secondsSinceRefresh() >= 40, "増え続ける")
    ok(#w.timerErrors >= 1)
    w.fail.allWindows = nil
    F.advance(8)
    ok(tb.secondsSinceRefresh() < 8.5, "治れば戻る")
    tb.stop()
    local age = tb.secondsSinceRefresh()
    ok(age ~= nil, "止めた後も経過秒を返す (監視が作り直せるように)")
    F.advance(31)
    ok(tb.secondsSinceRefresh() > 30, "止まっている間は増え続ける")
end)

test("taskbar.watchdog", "状態遷移", "start が windowFilter を作った直後に失敗すると、start だけでは作り直せないが、経過秒は増え続けるので監視の stop → start で戻る (HS-S8 の修正)", function()
    F.reset()
    F.addScreen(1, { x = 0, y = 0, w = 1920, h = 1080 })
    local tb = F.loadTaskbar(HS_DIR)
    -- subscribe だけ失敗させる
    local realNew = F.hs.window.filter.new
    F.hs.window.filter.new = function(...)
        local wf = realNew(...)
        function wf:subscribe() error("fake subscribe failure") end
        return wf
    end
    local okStart = pcall(tb.start)
    F.hs.window.filter.new = realNew
    eq(okStart, false)
    tb.start()
    F.advance(10)
    eq(#F.bars(), 0, "2 回目の start は windowFilter があるので何もしない")
    ok(tb.secondsSinceRefresh() > 30, "経過秒が増え続け、監視 (30 秒) が作り直しを始める")
    tb.stop(); tb.start()   -- 監視 (init.lua) がすること
    F.advance(0.3)
    eq(#F.bars(), 1, "stop → start で戻る")
    ok(tb.secondsSinceRefresh() < 1, "描き直した (0.2 秒後の描画から 0.1 秒)")
end)

------------------------------------------------------------------------
-- 網羅の穴埋め (測定・画面の消え方・古い canvas・関係ないイベント)
------------------------------------------------------------------------
test("taskbar.layout", "異常系", "文字を測る canvas が作れない環境: 時計は幅 160・高さ 30、タイトルは長くても 1 行、小窓は 1 行 = 字の大きさ + 4 で見積もる", function()
    local realNew = F.hs.canvas.new
    F.hs.canvas.new = function(frame) if frame.w == 1 then return nil end return realNew(frame) end
    local okRun, err = pcall(function()
        local tb = boot({ before = function()
            F.addWindow({ app = app("a", "A"), id = 1, title = string.rep("x", 80), screen = 1 })
        end })
        local b = F.bars()[1]
        eq(F.clock(b).frame, { x = 1920 - 6 - 160, y = 6, w = 160, h = 30 })
        local t = F.elements(b, "text")[1]
        eq({ t.frame.y, t.frame.h }, { 14, 15 }, "長くても 1 行")
        tb.pushNotice({ kind = "mail", title = "t", text = string.rep("本", 30) })
        local card = cards(F.toastCanvases()[1])[1]
        -- 題 1 行 17、本文 = 90 バイト × 13 = 1170 → ceil(1174 / 299) = 4 行 × 17
        eq({ card.frames[1].h, card.frames[3].h, card.frames[4].h }, { 15, 17, 68 })
        eq(card.h, 11 + 15 + 3 + 17 + 68 + 11)
    end)
    F.hs.canvas.new = realNew
    ok(okRun, tostring(err))
end)

test("taskbar.toast", "同値分割", "小窓の上で、押さずに離しただけ (mouseUp) や、押す・離す以外は無視", function()
    local tb = boot()
    tb.pushNotice({ kind = "mail", title = "一", text = "x" })
    local c = F.toastCanvases()[1]
    c._mouse(c, "mouseUp", 1, 100, 10)
    c._mouse(c, "mouseEnter", 1, 100, 10)
    c._mouse(c, "mouseDown", 1, 100, -5)   -- 小窓の外で押して中で離す
    c._mouse(c, "mouseUp", 1, 100, 10)
    eq(hasLog("toast click failed"), false, "エラーにもならない")
    eq(#internals(tb).notices(), 1, "消えていない")
    eq(#F.toastCanvases(), 1)
    eq(c._deleted, false)
end)

test("taskbar.toast", "同値分割", "小窓 1 枚の形: 板 (半画素内側・縁 1)・種類と時刻 (11 下)・題 (その 18 下、2 行)・本文 (題の下、1 行) の枠がちょうど", function()
    local tb = boot()
    -- 題 2 行 (30×7 + 8×12 = 306px: ceil(310/299) = 2)、本文 1 行
    tb.pushNotice({ kind = "mail", title = string.rep("x", 30) .. string.rep("題", 8), text = "x" })
    local c = F.toastCanvases()[1]
    local h = 11 + 15 + 3 + 30 + 15 + 11
    eq(c._frame.h, h)
    local rect = F.elements(c, "rectangle")[1]
    eq({ rect.frame, rect.strokeWidth, rect.roundedRectRadii }, { { x = 0.5, y = 0.5, w = 339, h = h - 1 }, 1, { xRadius = 14, yRadius = 14 } })
    local t = F.elements(c, "text")
    eq(#t, 4, "本文 1 行でも描く")
    eq(t[1].frame, { x = 14, y = 11, w = 312, h = 15 }, "種類")
    eq({ t[2].frame, t[2].textAlignment }, { { x = 14, y = 11, w = 296, h = 15 }, "right" }, "時刻 (× の 8 と間 8 を空ける)")
    eq(t[3].frame, { x = 14, y = 29, w = 312, h = 30 }, "題")
    eq(t[4].frame, { x = 14, y = 59, w = 312, h = 15 }, "本文")
    local s = F.elements(c, "segments")
    eq({ s[1].coordinates, s[2].coordinates }, {
        { { x = 318, y = 14.5 }, { x = 326, y = 22.5 } }, { { x = 318, y = 22.5 }, { x = 326, y = 14.5 } },
    }, "× は時刻の行の右端、行の高さの真ん中に 8 四方")
end)

test("taskbar.toast", "境界値", "折り返しの見積もり: 1 行の幅 + 誤差 4 が 299 ちょうどなら 1 行、300 なら 2 行 (本文の幅 295 / 296)", function()
    -- 偽の測定は ASCII 7px・それ以外 12px。295 = 12×3 + 7×37、296 = 12×20 + 7×8
    for _, c in ipairs({ { string.rep("本", 3) .. string.rep("x", 37), 15 }, { string.rep("本", 20) .. string.rep("x", 8), 30 } }) do
        local tb = boot()
        tb.pushNotice({ kind = "mail", title = "t", text = c[1] })
        eq(F.elements(F.toastCanvases()[1], "text")[4].frame.h, c[2], string.format("%q", c[1]))
    end
end)

test("taskbar.toast", "状態遷移", "小窓は中身が変わらなければ描き直さない (poll の refresh・窓の変化では触らない)", function()
    local tb = boot()
    tb.pushNotice({ kind = "mail", title = "t", text = "x" })
    local c = F.toastCanvases()[1]
    local n = c._replaceCalls
    F.fireWindow("windowCreated"); F.advance(0.2)
    F.advance(16)
    eq(c._replaceCalls, n)
    tb.pushNotice({ kind = "mail", title = "u", text = "x" })
    eq(c._replaceCalls, n + 1, "積めば描き直す")
end)

test("taskbar.toast", "同値分割", "小窓とバーは押しても Hammerspoon を前に出さない。小窓もバーも mouseDown と mouseUp を受ける", function()
    local tb = boot()
    tb.pushNotice({ kind = "mail", title = "t", text = "x" })
    local c, b = F.toastCanvases()[1], F.bars()[1]
    eq({ c._clickActivating, c._mouseEvents }, { false, { true, true, false, false } })
    eq({ b._clickActivating, b._mouseEvents }, { false, { true, true, false, false } })
end)

test("taskbar.toast", "異常系", "押した通知の onClick が失敗したらその時だけログ 1 行 (成功・onClick 無しではログなし)。描き直しが失敗したら小窓のクリック失敗のログ", function()
    local tb = boot()
    tb.pushNotice({ kind = "mail", title = "一", text = "", onClick = function() end })
    tb.pushNotice({ kind = "mail", title = "二", text = "", onClick = function() error("boom") end })
    tb.pushNotice({ kind = "mail", title = "三", text = "" })
    local c = F.toastCanvases()[1]
    clickCard(c, 1)   -- 三 (onClick なし)
    clickCard(c, 2)   -- 一 (成功)
    eq(countLogs("click failed"), 0)
    clickCard(c, 1)   -- 二 (失敗)
    eq(countLogs("notice click failed: .*boom"), 1)
    eq(countLogs("toast click failed"), 0)
    tb.pushNotice({ kind = "mail", title = "四", text = "" })
    tb.pushNotice({ kind = "mail", title = "五", text = "" })
    F.world().measureFail = function(text) return text == "四" end
    clickCard(F.toastCanvases()[1], 1)
    F.world().measureFail = nil
    eq(countLogs("toast click failed"), 1)
end)

test("taskbar.toast", "異常系", "通知があっても 1 枚も収まらない時に、空の (小窓の無い) canvas を出さない", function()
    local tb = boot()
    tb.pushNotice({ kind = "mail", title = "高い", text = lines(70) })
    for _, c in ipairs(F.toastCanvases()) do
        ok(#cards(c) > 0 and c._frame.h > 0, "中身の無い小窓の canvas が出ている")
    end
    for _, c in ipairs(F.world().canvases) do
        if c._shown and not c._deleted and c._frame.w == 340 then ok(#c > 0, "空の canvas を表示") end
    end
end)

test("taskbar.screen", "状態遷移", "screen watcher が鳴らずに画面が外れても、次の refresh でその画面のバーと小窓を捨てる", function()
    local tb = boot({ screens = {
        { id = 1, full = { x = 0, y = 0, w = 1920, h = 1080 } },
        { id = 2, full = { x = 1920, y = 0, w = 1920, h = 1080 } },
    } })
    tb.pushNotice({ kind = "mail", title = "t", text = "x" })
    local old
    for _, b in ipairs(F.bars()) do if b._frame.x == 1920 then old = b end end
    eq(#F.toastCanvases(), 2)
    F.removeScreen(2)
    F.advance(8.5)   -- 保険の poll
    eq(#F.bars(), 1)
    eq(old._deleted, true)
    eq(#F.toastCanvases(), 1)
end)

test("taskbar.screen", "異常系", "捨てたバーの canvas にクリックが届いても何もしない (落ちない・ログなし)", function()
    boot({ screens = {
        { id = 1, full = { x = 0, y = 0, w = 1920, h = 1080 } },
        { id = 2, full = { x = 1920, y = 0, w = 1920, h = 1080 } },
    }, before = function()
        F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 2 })
    end })
    local old
    for _, b in ipairs(F.bars()) do if b._frame.x == 1920 then old = b end end
    F.removeScreen(2)
    F.fireScreen(); F.advance(0.2)
    eq(old._deleted, true)
    old._mouse(old, "mouseDown", 1, 100, 20)
    eq(F.world().actions, {})
    eq(hasLog("click failed"), false)
end)

test("taskbar.screen", "同値分割", "スリープ・起床以外の caffeinate イベント (systemWillSleep など) では poll も時計も止めない", function()
    local tb = boot()
    local n = F.activeTimers()
    F.fireCaffeinate("systemWillSleep")
    F.fireCaffeinate("screensaverDidStart")
    eq(F.activeTimers(), n)
    ok(tb.secondsSinceRefresh() ~= nil, "監視は見送りにならない")
end)

T.run("taskbar (防御)")
