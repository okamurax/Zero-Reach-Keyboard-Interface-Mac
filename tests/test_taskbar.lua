-- 自作タスクバー (hammerspoon/taskbar.lua) の動作検査。
-- 偽 hs (tests/hs_fake.lua) の上で本物の taskbar.lua をそのまま動かし、
-- ディスプレイ構成・窓の種類・イベントの来方・スリープ・クリックを手で起こして、
-- 描かれた要素と呼ばれた操作を確かめる。
--
--   /opt/homebrew/opt/lua@5.4/bin/lua5.4 tests/test_taskbar.lua
--
-- 数値は taskbar.lua の定数そのまま (BAR_H 43、ITEM_W 210、MIN_ITEM_W 60、ITEM_GAP 4、
-- ITEM_PAD 6、ICON_W = BAR_H-8 = 35、debounce 0.2s / 最長 1.0s、poll 8s、ダブルクリック 0.5s、
-- 時計の幅 = 偽の測定で 139 + 誤差分 4 = 143、窓ボタンとの間 12 → 右端から 155 を空ける)。
-- 定数を変えたらここも変わる。

local here = arg[0]:match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path
local F = require("hs_fake")
-- ZR_HS_DIR: 変異検査 (tests/mutate_hs.py) が写しのフォルダを指す。普段は未設定
local HS_DIR = os.getenv("ZR_HS_DIR") or (here .. "/../hammerspoon")

------------------------------------------------------------------------
-- 検査の道具
------------------------------------------------------------------------
local tests, failures = {}, 0
local function test(name, fn) tests[#tests + 1] = { name = name, fn = fn } end

local function show(v)
    if type(v) == "table" then
        local parts = {}
        for i, x in ipairs(v) do parts[i] = show(x) end
        return "{" .. table.concat(parts, ", ") .. "}"
    end
    return string.format("%q", tostring(v))
end

local function eq(got, want, what)
    local same
    if type(got) == "number" and type(want) == "number" then
        same = math.abs(got - want) < 1e-6
    else
        same = (show(got) == show(want))
    end
    if not same then
        error(string.format("%s: 期待 %s / 実際 %s", what or "値", show(want), show(got)), 2)
    end
end

local function ok(cond, what)
    if not cond then error((what or "条件") .. " が成り立たない", 2) end
end

local function hasLog(pattern)
    for _, l in ipairs(F.world().logs) do if l:find(pattern) then return true end end
    return false
end

-- 標準的な 1 画面 (1920x1080、Dock 無し) で起動し、最初の描画まで進める
local function boot(opts)
    opts = opts or {}
    F.reset()
    if not opts.noScreen then
        F.addScreen(1, { x = 0, y = 0, w = opts.w or 1920, h = 1080 }, opts.vis)
    end
    local tb = F.loadTaskbar(HS_DIR)
    if opts.before then opts.before() end
    tb.start()
    F.advance(0.2)
    return tb
end

local function app(bundle, name, extra)
    local spec = { bundle = bundle, name = name }
    if extra then for k, v in pairs(extra) do spec[k] = v end end
    return F.newApp(spec)
end

local function refreshCount() return F.world().allWindowsCalls end

------------------------------------------------------------------------
-- 起動と後始末
------------------------------------------------------------------------
test("start は同期で描かず、0.2 秒後の最初の refresh でディスプレイ毎にバーを作る", function()
    F.reset()
    F.addScreen(1, { x = 0, y = 0, w = 1920, h = 1080 })
    F.addScreen(2, { x = 1920, y = 0, w = 2560, h = 1440 })
    local tb = F.loadTaskbar(HS_DIR)
    tb.start()
    eq(#F.bars(), 0, "start 直後のバー数")
    eq(refreshCount(), 0, "start 直後の列挙回数")
    F.advance(0.2)
    eq(#F.bars(), 2, "窓が無くても全ディスプレイにバー")
    eq(refreshCount(), 1, "列挙回数")
end)

test("バーは Dock を避けて下端に置く (下 Dock / 左 Dock)", function()
    -- 下 Dock: 可視領域の下端が 70px 短い → バーはその上
    boot({ vis = { x = 0, y = 25, w = 1920, h = 985 } })
    local b = F.bars()[1]
    eq(b._frame, { x = 0, y = 1080 - 70 - 43 - 4, w = 1920, h = 47 }, "下 Dock のバー枠 (CURSOR_PAD 分上に広げる)")
    eq(b._level, 19, "Dock より一段下のレベル")
    ok(b._shown, "表示されている")

    -- 左 Dock: 可視領域が右に寄る → バーも x/幅を合わせる
    boot({ vis = { x = 80, y = 25, w = 1840, h = 1055 } })
    b = F.bars()[1]
    eq(b._frame, { x = 80, y = 1080 - 43 - 4, w = 1840, h = 47 }, "左 Dock のバー枠")
end)

test("stop で canvas・タイマー・購読を全部片付け、start し直せる", function()
    local tb = boot()
    ok(#F.bars() == 1)
    tb.stop()
    eq(#F.bars(), 0, "バーが消える")
    eq(F.activeTimers(), 0, "タイマーが残らない")
    eq(next(F.world().windowFilter.subs), nil, "購読が残らない")
    tb.start()
    F.advance(0.2)
    eq(#F.bars(), 1, "再開できる")
    -- 二重 start は無視
    local before = F.activeTimers()
    tb.start()
    eq(F.activeTimers(), before, "二重 start でタイマーが増えない")
end)

------------------------------------------------------------------------
-- 出す窓・出さない窓
------------------------------------------------------------------------
test("標準窓は出る、除外 bundle (Hammerspoon・DownloadsShelf) は出ない", function()
    boot({ before = function()
        F.addWindow({ app = app("com.apple.TextEdit", "TextEdit"), id = 1, title = "memo", screen = 1 })
        F.addWindow({ app = app("org.hammerspoon.Hammerspoon", "Hammerspoon"), id = 2, title = "Console", screen = 1 })
        F.addWindow({ app = app("local.zero-reach.downloads-shelf", "DownloadsShelf"), id = 3, title = "Downloads", screen = 1 })
    end })
    eq(F.labels(F.bars()[1]), { "TextEdit  memo" })
end)

test("非標準窓: Bridge (AXLayoutArea) は出る、フローティングパレットと無題は出ない", function()
    boot({ before = function()
        local bridge = app("com.adobe.bridge", "Adobe Bridge 2026")
        F.addWindow({ app = bridge, id = 1, title = "Adobe Bridge - Pictures", screen = 1,
                      standard = false, role = "AXLayoutArea", subrole = "AXFloatingWindow" })
        F.addWindow({ app = bridge, id = 2, title = "Metadata", screen = 1,
                      standard = false, role = "AXWindow", subrole = "AXFloatingWindow" })
        F.addWindow({ app = bridge, id = 3, title = "", screen = 1,
                      standard = false, role = "AXLayoutArea", subrole = "AXFloatingWindow" })
    end })
    eq(F.labels(F.bars()[1]), { "Bridge  Pictures" })
end)

test("Parallels コヒーレンス: 自前タイトルバーの窓 (AXUnknown) は出る、無題は出ない", function()
    boot({ before = function()
        local vs = app("com.parallels.winapp.abc123", "Visual Studio")
        F.addWindow({ app = vs, id = 1, title = "Proj - Microsoft Visual Studio", screen = 1,
                      standard = false, subrole = "AXUnknown" })
        F.addWindow({ app = vs, id = 2, title = "", screen = 1, standard = false, subrole = "AXUnknown" })
        F.addWindow({ app = vs, id = 3, title = "popup", screen = 1, standard = false, subrole = "AXDialog" })
    end })
    eq(F.labels(F.bars()[1]), { "Visual Studio  Proj - Microsoft Visual Studio" })
end)

test("Finder を hide 中: 題名のある窓はグレーで残す、無題 (デスクトップ) は出ない", function()
    boot({ before = function()
        local finder = app("com.apple.finder", "Finder", { hidden = true })
        F.addWindow({ app = finder, id = 1, title = "Documents", screen = 1, standard = false })
        F.addWindow({ app = finder, id = 2, title = "", screen = 1, standard = false })
    end })
    local b = F.bars()[1]
    eq(F.labels(b), { "Finder  Documents" })
    eq(F.elements(b, "text")[1].textColor, { white = 0.55 }, "hide 中はグレー文字")
end)

test("最小化中の窓は残してグレー、hide 中のアプリの窓も同じ", function()
    boot({ before = function()
        F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1, minimized = true })
        F.addWindow({ app = app("b", "B", { hidden = true }), id = 2, title = "y", screen = 1 })
        F.addWindow({ app = app("c", "C"), id = 3, title = "z", screen = 1 })
    end })
    local rects = F.elements(F.bars()[1], "rectangle")
    -- rects[1] は背景。以降がボタン
    eq(rects[2].fillColor.red, 0.14, "最小化はボタンも暗い")
    eq(rects[3].fillColor.red, 0.14, "hide 中も暗い")
    eq(rects[4].fillColor.red, 0.20, "通常")
end)

test("アプリが取れない窓・画面が取れない窓は落とし、他は描く", function()
    boot({ before = function()
        F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1, gone = true })
        F.addWindow({ app = app("b", "B"), id = 2, title = "y", screen = nil })
        F.addWindow({ app = app("c", "C"), id = 3, title = "z", screen = 1 })
    end })
    eq(F.labels(F.bars()[1]), { "C  z" })
end)

test("窓 1 枚の AX 例外は読み飛ばしてログに残し、refresh 全体は完走する", function()
    local tb = boot({ before = function()
        F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1, fail = { title = "AX timeout" } })
        F.addWindow({ app = app("c", "C"), id = 3, title = "z", screen = 1 })
    end })
    eq(F.labels(F.bars()[1]), { "C  z" })
    ok(hasLog("window skipped: .*AX timeout"), "読み飛ばしのログ")
    eq(tb.secondsSinceRefresh(), 0, "完走扱い")
end)

------------------------------------------------------------------------
-- ラベル
------------------------------------------------------------------------
local function labelOf(appName, title, bundle)
    boot({ before = function()
        F.addWindow({ app = app(bundle or "x", appName), id = 1, title = title, screen = 1 })
    end })
    return F.labels(F.bars()[1])[1]
end

test("ラベル: 別名 + タイトルからアプリ名の段を落とす", function()
    eq(labelOf("Google Chrome", "動画 - YouTube - Google Chrome - 章吾 (appbay.org)"),
       "Chrome  動画 - YouTube - 章吾 (appbay.org)")
    eq(labelOf("リモート デスクトップ接続", "192.168.1.176 - リモート デスクトップ接続"), "RDP  192.168.1.176")
    eq(labelOf("Code", "taskbar.lua — ZR"), "VSCode  taskbar.lua — ZR")
end)

test("ラベル: 無題はアプリ名だけ、タイトルがアプリ名だけでも同じ", function()
    eq(labelOf("TextEdit", ""), "TextEdit")
    eq(labelOf("Directory Opus", "Directory Opus"), "DOpus")
end)

test("ラベル: 前方一致の段 (Adobe Bridge)、版付きの段 (Obsidian 1.13.7)", function()
    eq(labelOf("Adobe Bridge 2026", "Adobe Bridge - Pictures"), "Bridge  Pictures")
    eq(labelOf("Obsidian", "Note - vault - Obsidian 1.13.7"), "Obsidian  Note - vault")
end)

test("ラベル: 落とすのは「アプリ名 + 版番号」の段だけ。本文や 1 段だけのサブタイトルは残す", function()
    eq(labelOf("Obsidian", "Obsidian 1.13.7"), "Obsidian")
    eq(labelOf("Obsidian", "Note - Obsidian v1.13.7"), "Obsidian  Note")
    eq(labelOf("4K Video Downloader+", "4K Video Downloader+ Downloads"), "4K Video Downloader+  Downloads")
    eq(labelOf("Google Chrome", "Google Chrome の使い方 - Google Chrome"), "Chrome  Google Chrome の使い方")
    eq(labelOf("Google Chrome", "Google Chromeの使い方 - Google Chrome"), "Chrome  Google Chromeの使い方")
    eq(labelOf("Google Chrome", "Google Chrome 2 - Google Chrome"), "Chrome")
end)

test("ラベル: 4 文字未満の段はアプリ名の一部でも落とさない", function()
    eq(labelOf("Code", "Co - x"), "VSCode  Co - x")
end)

test("ラベル: Edge の U+200B、Parallels の末尾 NUL・空白、NFD のアプリ名", function()
    eq(labelOf("Microsoft\226\128\139 Edge", "Page - Microsoft\226\128\139 Edge"), "Edge  Page")
    eq(labelOf("Notepad", "memo.txt - Notepad \0"), "Notepad  memo.txt")
    -- "デ" と "プ" が分解形 (基底 + 結合記号) で来ても別名表に当たる
    eq(labelOf("リモート テ\227\130\153スクトッフ\227\130\154接続", "host - リモート デスクトップ接続"), "RDP  host")
end)

------------------------------------------------------------------------
-- 並び順
------------------------------------------------------------------------
test("並びは重なり順でなく アプリ名 → 窓 ID。フォーカスが変わっても動かない", function()
    local a, b = app("a", "Alpha"), app("b", "Beta")
    boot({ before = function()
        -- 重なり順: Beta#20, Alpha#12, Alpha#11 の順で前
        F.addWindow({ app = b, id = 20, title = "b", screen = 1 })
        F.addWindow({ app = a, id = 12, title = "a2", screen = 1 })
        F.addWindow({ app = a, id = 11, title = "a1", screen = 1 })
    end })
    eq(F.labels(F.bars()[1]), { "Alpha  a1", "Alpha  a2", "Beta  b" })
    -- 最前面が入れ替わっても同じ
    local w = F.world()
    w.windows = { w.windows[3], w.windows[1], w.windows[2] }
    F.fireWindow("windowTitleChanged")
    F.advance(0.2)
    eq(F.labels(F.bars()[1]), { "Alpha  a1", "Alpha  a2", "Beta  b" })
end)

test("窓はそれぞれのディスプレイのバーに出る", function()
    F.reset()
    F.addScreen(1, { x = 0, y = 0, w = 1920, h = 1080 })
    F.addScreen(2, { x = 1920, y = 0, w = 1920, h = 1080 })
    F.addWindow({ app = app("a", "A"), id = 1, title = "left", screen = 1 })
    F.addWindow({ app = app("b", "B"), id = 2, title = "right", screen = 2 })
    local tb = F.loadTaskbar(HS_DIR)
    tb.start()
    F.advance(0.2)
    local bars = F.bars()
    local byX = {}
    for _, b in ipairs(bars) do byX[b._frame.x] = F.labels(b) end
    eq(byX[0], { "A  left" })
    eq(byX[1920], { "B  right" })
end)

------------------------------------------------------------------------
-- 幅・アイコン・折り返し
------------------------------------------------------------------------
test("ボタン幅: 少なければ 210、増えると縮み、60 を下回らず溢れた分はログ 1 回", function()
    local a = app("a", "A")
    boot({ before = function()
        F.addWindow({ app = a, id = 1, title = "x", screen = 1 })
    end })
    local rects = F.elements(F.bars()[1], "rectangle")
    eq(rects[2].frame, { x = 6, y = 4, w = 210, h = 35 }, "1 枚のボタン")

    boot({ before = function()
        for i = 1, 20 do F.addWindow({ app = a, id = i, title = "x", screen = 1 }) end
    end })
    rects = F.elements(F.bars()[1], "rectangle")
    eq(#rects - 1, 20, "20 枚とも出る")
    eq(rects[2].frame.w, 83, "floor((1920-12-155-19*4)/20)")
    eq(rects[3].frame.x, 6 + 83 + 4, "隣は幅 + 隙間")

    boot({ before = function()
        for i = 1, 40 do F.addWindow({ app = a, id = i, title = "x", screen = 1 }) end
    end })
    rects = F.elements(F.bars()[1], "rectangle")
    eq(rects[2].frame.w, 60, "下限")
    eq(#rects - 1, 27, "60px で時計の手前まで収まる数だけ")
    ok(hasLog("13 window%(s%) hidden"), "溢れた数のログ")
    local last = rects[#rects].frame
    ok(last.x + last.w <= F.clock(F.bars()[1]).frame.x - 12, "最後のボタンが時計に掛からない")
    local n = #F.world().logs
    F.fireWindow("windowTitleChanged")
    F.advance(0.2)
    eq(#F.world().logs, n, "溢れ数が同じなら再ログしない")
end)

test("アイコンはボタンの高さいっぱい (y 4 / 35px)、左端に接し、タイトルはその右から", function()
    boot({ before = function()
        F.world().icons["a"] = "img-a"
        F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1 })
    end })
    local b = F.bars()[1]
    local img = F.elements(b, "image")[1]
    eq(img.image, "img-a")
    eq(img.frame, { x = 6, y = 4, w = 35, h = 35 })
    local text = F.elements(b, "text")[1]
    eq(text.frame.x, 6 + 35 + 4, "タイトルの x")
    eq(text.frame.w, 210 - 35 - 8, "タイトルの幅")
end)

test("アイコン: 未登録 bundle は実行中アプリのパスから引く、取れなければ後で取れた時に描き直す", function()
    local tmp = app("com.parallels.winapp.deadbeef", "MyTool", { path = "/tmp/vm/deadbeef.app" })
    boot({ before = function()
        F.addWindow({ app = tmp, id = 1, title = "t", screen = 1, standard = false, subrole = "AXUnknown" })
        F.addWindow({ app = app("late", "Late"), id = 2, title = "u", screen = 1 })
    end })
    local b = F.bars()[1]
    eq(F.labels(b), { "Late  u", "MyTool  t" })
    local imgs = F.elements(b, "image")
    eq(#imgs, 1, "取れた方だけ画像")
    eq(imgs[1].image, "icon:/tmp/vm/deadbeef.app")
    -- 後から取れるようになる → signature が変わり描き直す
    F.world().icons["late"] = "img-late"
    F.fireWindow("windowTitleChanged")
    F.advance(0.2)
    imgs = F.elements(b, "image")
    eq(#imgs, 2, "2 枚目が出る")
    eq(imgs[1].image, "img-late")
end)

test("タイトル: 収まれば 1 行で中央、長ければ 2 行", function()
    boot({ before = function()
        F.addWindow({ app = app("a", "A"), id = 1, title = "short", screen = 1 })
        F.addWindow({ app = app("b", "B"), id = 2, title = string.rep("x", 40), screen = 1 })
    end })
    local texts = F.elements(F.bars()[1], "text")
    eq(texts[1].frame.h, 15, "1 行")
    eq(texts[1].frame.y, 14, "(43-15)/2")
    eq(texts[2].frame.h, 30, "2 行")
    eq(texts[2].frame.y, 6, "(43-30)/2")
    eq(texts[2].textLineBreak, "charWrap")
end)

------------------------------------------------------------------------
-- 差分描画
------------------------------------------------------------------------
test("表示が変わらなければ canvas を触らない、変われば描き直す", function()
    local w1
    boot({ before = function()
        w1 = F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1 })
    end })
    local b = F.bars()[1]
    eq(b._replaceCalls, 1)
    F.fireWindow("windowTitleChanged"); F.advance(0.2)
    F.advance(8.5)  -- poll
    eq(b._replaceCalls, 1, "同じ状態では描き直さない")
    w1._title = "y"
    F.fireWindow("windowTitleChanged"); F.advance(0.2)
    eq(b._replaceCalls, 2, "タイトル変化で描き直す")
    eq(F.labels(b), { "A  y" })
end)

------------------------------------------------------------------------
-- クリック
------------------------------------------------------------------------
test("ボタンのクリックは 復元 → focus → raise。最小化・hide 中なら先に戻す", function()
    local hidden = app("b", "B", { hidden = true })
    boot({ before = function()
        F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1, minimized = true })
        F.addWindow({ app = hidden, id = 2, title = "y", screen = 1 })
        F.addWindow({ app = app("c", "C"), id = 3, title = "z", screen = 1 })
    end })
    local b = F.bars()[1]
    local w = F.world()
    F.click(b, 6 + 100)                 -- 1 枚目
    eq(w.actions, { { "unminimize", 1 }, { "focus", 1 }, { "raise", 1 } })
    w.actions = {}
    F.click(b, 6 + 214 + 100)           -- 2 枚目
    eq(w.actions, { { "unhide", "b" }, { "focus", 2 }, { "raise", 2 } })
    w.actions = {}
    F.click(b, 6 + 214 * 2 + 100)       -- 3 枚目
    eq(w.actions, { { "focus", 3 }, { "raise", 3 } })
end)

test("上端の透明帯 (y < 4) のクリックは無視", function()
    boot({ before = function()
        F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1 })
    end })
    F.click(F.bars()[1], 100, 3)
    eq(F.world().actions, {})
end)

test("描画後に閉じた窓のボタン: 何もせず refresh を予約し、次で消える", function()
    local w1
    boot({ before = function()
        w1 = F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1 })
    end })
    local b = F.bars()[1]
    w1.gone = true
    F.removeWindow(w1)
    F.click(b, 100)
    eq(F.world().actions, {})
    F.advance(0.2)
    eq(F.labels(b), {}, "消えている")
end)

test("クリック処理の AX 例外はログに残して落ちない", function()
    boot({ before = function()
        F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1, fail = { focus = "AX dead" } })
    end })
    F.click(F.bars()[1], 100)
    ok(hasLog("click failed: .*AX dead"))
end)

test("空き領域: 0.5 秒以内の 2 回目でデスクトップ表示、3 回目では再発火しない", function()
    boot()
    local b = F.bars()[1]
    local s = F.world().spaces
    F.click(b, 500); eq(s.showDesktop, 0, "1 回目は何もしない")
    F.advance(0.3)
    F.click(b, 500); eq(s.showDesktop, 1, "2 回目で発火")
    F.advance(0.3)
    F.click(b, 500); eq(s.showDesktop, 1, "3 回目は 1 回目扱い")
    F.advance(0.6)
    F.click(b, 500); eq(s.showDesktop, 1, "間が空けば数え直し")
end)

test("空き領域の右クリックは Mission Control、ボタン上の右クリックは普通のクリック扱い", function()
    boot({ before = function()
        F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1 })
    end })
    local b = F.bars()[1]
    local w = F.world()
    w.mouse = { left = false, right = true }
    F.click(b, 500)
    eq(w.spaces.missionControl, 1)
    eq(w.spaces.showDesktop, 0)
    F.click(b, 100)
    eq(w.actions, { { "focus", 1 }, { "raise", 1 } })
end)

------------------------------------------------------------------------
-- イベントのまとめ方・ポーリング・スリープ
------------------------------------------------------------------------
test("連射イベントは 0.2 秒後に 1 回だけ refresh", function()
    boot()
    local n0 = refreshCount()
    for _ = 1, 5 do F.fireWindow("windowTitleChanged"); F.advance(0.01) end
    eq(refreshCount(), n0, "まだ走らない")
    F.advance(0.2)
    eq(refreshCount(), n0 + 1, "1 回だけ")
end)

test("イベントが 0.2 秒未満の間隔で来続けても、最長 1 秒で必ず refresh する (飢餓防止)", function()
    boot()
    local n0 = refreshCount()
    for _ = 1, 20 do F.fireWindow("windowTitleChanged"); F.advance(0.1) end
    eq(refreshCount(), n0 + 2, "2 秒間で 2 回")
end)

test("イベントが来なくても 8 秒ごとの poll で refresh し、経過秒が監視に出る", function()
    local tb = boot()
    local n0 = refreshCount()
    F.advance(7.9)
    eq(refreshCount(), n0)
    eq(tb.secondsSinceRefresh(), 7.9)
    F.advance(0.5)
    eq(refreshCount(), n0 + 1, "8.0 秒の poll → 8.2 秒に refresh")
    eq(tb.secondsSinceRefresh(), 0.4)
end)

test("画面スリープで poll を止め監視も見送る。起床 (screensDidWake / systemDidWake) で再開", function()
    for _, wake in ipairs({ "screensDidWake", "systemDidWake" }) do
        local tb = boot()
        F.fireCaffeinate("screensDidSleep")
        local n0 = refreshCount()
        F.advance(30)
        eq(refreshCount(), n0, "スリープ中は poll しない")
        eq(tb.secondsSinceRefresh(), nil, "監視は見送り")
        -- イベント駆動は止めない
        F.fireWindow("windowCreated"); F.advance(0.2)
        eq(refreshCount(), n0 + 1, "イベントなら描く")
        F.fireCaffeinate(wake)
        F.advance(0.2)
        eq(refreshCount(), n0 + 2, wake .. " で即 refresh")
        F.advance(8.5)
        eq(refreshCount(), n0 + 3, wake .. " 後は poll が戻る")
    end
end)

------------------------------------------------------------------------
-- 溜め込み
------------------------------------------------------------------------
test("イベントを連射しても生きているタイマーは増えない (debounce は差し替え)", function()
    boot()
    local n = F.activeTimers()
    for _ = 1, 200 do F.fireWindow("windowTitleChanged") end
    eq(F.activeTimers(), n + 1, "debounce 1 本だけ")
    F.advance(1.5)
    eq(F.activeTimers(), n, "発火後は poll だけに戻る")
end)

test("長時間回しても canvas は増えない (作り直すのは構成変化の時だけ)", function()
    local w1
    boot({ before = function()
        w1 = F.addWindow({ app = app("a", "A"), id = 1, title = "t0", screen = 1 })
    end })
    local total = #F.world().canvases
    for i = 1, 300 do
        w1._title = "t" .. i
        F.fireWindow("windowTitleChanged")
        F.advance(0.2)
        F.fireApp("hidden")
        F.advance(8.5)
    end
    eq(#F.world().canvases, total, "生成された canvas の総数")
    eq(#F.bars(), 1)
end)

------------------------------------------------------------------------
-- イベントを出さないアプリ (Adobe / Parallels) の拾い方
------------------------------------------------------------------------
test("フォーカスのイベントは購読しない (描画が変わらないため)", function()
    boot()
    local subs = F.world().windowFilter.subs
    eq(subs.windowFocused, nil)
    eq(subs.windowUnfocused, nil)
    ok(subs.windowCreated and subs.windowDestroyed and subs.windowMinimized
       and subs.windowUnminimized and subs.windowTitleChanged, "必要な購読は揃っている")
end)

test("イベント無しの窓の開閉・最小化・hide は 1 秒の軽い検知で拾う (1.2 秒以内)", function()
    local vs = app("com.parallels.winapp.abc", "Visual Studio")
    boot()
    local b = F.bars()[1]
    local w = F.addWindow({ app = vs, id = 1, title = "Proj", screen = 1 })
    F.advance(1.2)
    eq(F.labels(b), { "Visual Studio  Proj" }, "開いた")
    w.minimized = true
    F.advance(1.2)
    eq(F.elements(b, "text")[1].textColor, { white = 0.55 }, "最小化がグレーに")
    w.minimized = false
    F.advance(1.2)
    eq(F.elements(b, "text")[1].textColor, { white = 0.83 }, "復元で白に")
    vs.hidden = true
    F.advance(1.2)
    eq(F.elements(b, "text")[1].textColor, { white = 0.55 }, "hide もグレーに")
    vs.hidden = false
    F.advance(1.2)
    eq(F.elements(b, "text")[1].textColor, { white = 0.83 }, "unhide で白に")
    F.removeWindow(w)
    F.advance(1.2)
    eq(F.labels(b), {}, "閉じた")
    -- 画面に無い状態同士 (最小化中 → hide 中、hide 中 → 閉じた) は ID 集合が変わらず
    -- 軽い検知では拾えない。見た目はどちらもグレーで、閉じた分は 8 秒 poll が消す。
end)

test("軽い検知は ID 集合が同じなら refresh しない。タイトルだけの変化は 8 秒 poll が拾う", function()
    local w1
    boot({ before = function()
        w1 = F.addWindow({ app = app("a", "A"), id = 1, title = "t0", screen = 1 })
    end })
    local b = F.bars()[1]
    local n0 = refreshCount()
    w1._title = "t1"
    F.advance(7.5)
    eq(refreshCount(), n0, "7.5 秒の間 refresh なし")
    eq(F.labels(b), { "A  t0" })
    F.advance(1)
    eq(refreshCount(), n0 + 1, "8.2 秒で poll の refresh")
    eq(F.labels(b), { "A  t1" })
    ok(F.world().orderedWinIdsCalls >= 8, "軽い検知は毎秒回っている")
end)

test("軽い検知もスリープ中は止まり、起床で戻る", function()
    boot()
    local b = F.bars()[1]
    F.fireCaffeinate("screensDidSleep")
    local calls = F.world().orderedWinIdsCalls
    F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1 })
    F.advance(5)
    eq(F.world().orderedWinIdsCalls, calls, "スリープ中は問い合わせない")
    eq(F.labels(b), {})
    F.fireCaffeinate("screensDidWake")
    F.advance(0.2)
    eq(F.labels(b), { "A  x" }, "起床の refresh で出る")
    F.addWindow({ app = app("b", "B"), id = 2, title = "y", screen = 1 })
    F.advance(1.2)
    eq(F.labels(b), { "A  x", "B  y" }, "起床後は軽い検知が戻っている")
end)

test("requestRefresh (F13 の移動後に init.lua が呼ぶ) で 0.2 秒後にバーが移る", function()
    F.reset()
    F.addScreen(1, { x = 0, y = 0, w = 1920, h = 1080 })
    F.addScreen(2, { x = 1920, y = 0, w = 1920, h = 1080 })
    local w = F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1 })
    local tb = F.loadTaskbar(HS_DIR)
    tb.start()
    F.advance(0.2)
    local byX = {}
    for _, b in ipairs(F.bars()) do byX[b._frame.x] = b end
    eq(F.labels(byX[0]), { "A  x" })
    w.screenId = 2
    F.advance(3)
    eq(F.labels(byX[0]), { "A  x" }, "移動だけでは 3 秒経っても動かない (ID 集合が同じ)")
    tb.requestRefresh()
    F.advance(0.2)
    eq(F.labels(byX[0]), {})
    eq(F.labels(byX[1920]), { "A  x" })
end)

------------------------------------------------------------------------
-- ディスプレイ構成の変化
------------------------------------------------------------------------
test("screen watcher の誤発火 (構成が同じ) では canvas を作り直さない", function()
    boot()
    local b = F.bars()[1]
    F.fireScreen()
    F.advance(0.2)
    ok(not b._deleted, "同じ canvas が生きている")
    eq(#F.bars(), 1)
end)

test("ディスプレイの抜き差しでバーを捨てる・作る", function()
    boot()
    local b1 = F.bars()[1]
    F.addScreen(2, { x = 1920, y = 0, w = 1920, h = 1080 })
    F.fireScreen()
    F.advance(0.2)
    ok(b1._deleted, "構成変化で全部作り直す")
    eq(#F.bars(), 2)
    F.removeScreen(2)
    F.fireScreen()
    F.advance(0.2)
    eq(#F.bars(), 1)
    eq(F.bars()[1]._frame.x, 0)
end)

test("watcher を介さず解像度だけ変わっても、次の refresh で枠を追従させる", function()
    boot()
    local b = F.bars()[1]
    F.world().screens[1]._full = { x = 0, y = 0, w = 2560, h = 1440 }
    F.advance(8.5)
    ok(not b._deleted, "同じ canvas のまま")
    eq(b._frame, { x = 0, y = 1440 - 43 - 4, w = 2560, h = 47 })
end)

test("アプリの hide / unhide は windowFilter に来ないので application.watcher で描き直す", function()
    local a = app("a", "A")
    boot({ before = function()
        F.addWindow({ app = a, id = 1, title = "x", screen = 1 })
    end })
    local b = F.bars()[1]
    a.hidden = true
    F.fireApp("hidden"); F.advance(0.2)
    eq(F.elements(b, "text")[1].textColor, { white = 0.55 })
    a.hidden = false
    F.fireApp("unhidden"); F.advance(0.2)
    eq(F.elements(b, "text")[1].textColor, { white = 0.83 })
    local n = refreshCount()
    F.fireApp("launched"); F.advance(0.2)
    eq(refreshCount(), n, "他のアプリイベントでは描かない")
end)

------------------------------------------------------------------------
-- 時計
------------------------------------------------------------------------
-- 2026-12-14 09:05:29.5 (この環境の地方時) から始める
local function bootAtClock(opts)
    opts = opts or {}
    F.reset()
    F.world().now = os.time({ year = 2026, month = 12, day = 14, hour = 9, min = 5, sec = 29 }) + 0.5
    for i, w in ipairs(opts.screens or { 1920 }) do
        F.addScreen(i, { x = (i - 1) * 1920, y = 0, w = w, h = 1080 })
    end
    local tb = F.loadTaskbar(HS_DIR)
    tb.start()
    F.advance(0.2)
    return tb
end

test("時計: 右端に令和付きの書式で出し、秒の頭で書き換える (描き直しはしない)", function()
    bootAtClock()
    local b = F.bars()[1]
    local c = F.clock(b)
    eq(c.text, "08/2026年12月14日(月)\n09:05:29")
    eq(c.frame, { x = 1920 - 6 - 143, y = 6, w = 143, h = 30 }, "右端、2 行分の高さで縦は中央")
    eq(c.textAlignment, "right")
    local n = refreshCount()
    F.advance(0.29)   -- 29.99 秒: まだ変わらない
    eq(F.clock(b).text, "08/2026年12月14日(月)\n09:05:29")
    F.advance(0.03)   -- 30.02 秒: 秒の頭 (+0.01) で変わる
    eq(F.clock(b).text, "08/2026年12月14日(月)\n09:05:30")
    eq(refreshCount(), n, "時計のために窓を列挙しない")
    F.advance(30)
    eq(F.clock(b).text, "08/2026年12月14日(月)\n09:06:00")
    F.advance(14 * 3600 + 54 * 60)   -- 日付と曜日が変わる
    eq(F.clock(b).text, "08/2026年12月15日(火)\n00:00:00")
    eq(F.clock(b), c, "要素は作り直さず文字だけ書き換える")
end)

test("時計: 窓ボタンを描き直しても時計は残り、全ディスプレイで進む", function()
    bootAtClock({ screens = { 1920, 1920 } })
    F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1 })
    F.fireWindow("windowCreated"); F.advance(0.2)
    for _, b in ipairs(F.bars()) do
        eq(F.clock(b).text, "08/2026年12月14日(月)\n09:05:29")
    end
    F.advance(1)
    for _, b in ipairs(F.bars()) do
        eq(F.clock(b).text, "08/2026年12月14日(月)\n09:05:30")
    end
end)

test("時計: スリープ中は止まり、起床で今の時刻に戻る", function()
    bootAtClock()
    local b = F.bars()[1]
    F.fireCaffeinate("screensDidSleep")
    F.advance(10)
    eq(F.clock(b).text, "08/2026年12月14日(月)\n09:05:29", "寝ている間は書かない")
    F.fireCaffeinate("screensDidWake")
    eq(F.clock(b).text, "08/2026年12月14日(月)\n09:05:39", "起床ですぐ今の時刻")
    F.advance(1)
    eq(F.clock(b).text, "08/2026年12月14日(月)\n09:05:40")
    F.fireCaffeinate("screensDidWake")   -- 二重の起床でタイマーが増えない
    local before = F.activeTimers()
    F.fireCaffeinate("systemDidWake")
    eq(F.activeTimers(), before)
end)

------------------------------------------------------------------------
-- 通知の小窓 (タスクバーの上、右端)
------------------------------------------------------------------------
-- 1 行 15 (偽の測定は字体によらない)。小窓は幅 340・左右の余白 14・上下の余白 11・
-- 右端はタスクバーの右端に揃える・小窓どうしとタスクバーとの間 8。文字の枠の幅 312、折り返しの見積もりは
-- 1 文字分 (13) 引いた 299 で割る。
-- 小窓の高さ = 11 + 種類と時刻 15 + 3 + 15 × (題の行数 + 本文の行数) + 11 = 40 + 15 × 行数

-- 小窓 1 枚ずつ { y, h, texts } を、canvas に描いた順 (= 新しい順) に
local function cards(c)
    local r = {}
    for i = 1, #c do
        local e = c[i]
        if e.type == "rectangle" and e.id == "toastButton" then
            local b = r[#r].buttons or {}
            b[#b + 1] = e.frame
            r[#r].buttons = b
        elseif e.type == "rectangle" then
            -- 四角は縁が切れないよう半画素内側に描いているので、小窓の範囲に戻す
            r[#r + 1] = { y = e.frame.y - 0.5, h = e.frame.h + 1, texts = {} }
        elseif e.type == "text" then
            local t = r[#r].texts
            t[#t + 1] = e.text
        end
    end
    return r
end

local function titles(c)
    local r = {}
    for _, card in ipairs(cards(c)) do r[#r + 1] = card.texts[3] end
    return r
end

local function clickCard(c, k)
    local card = cards(c)[k]
    F.click(c, 100, card.y + 5)
end

test("通知: 無い間は何も出さず、届くとタスクバーのすぐ上・右端に出る。窓ボタンは変わらない", function()
    local tb = boot({ before = function()
        F.addWindow({ app = app("a", "A"), id = 1, title = "x", screen = 1 })
    end })
    eq(#F.toastCanvases(), 0, "通知が無ければ小窓は無い")
    local n = refreshCount()
    tb.pushNotice({ kind = "mail", title = "件名", text = "1行目\n2行目" })
    eq(refreshCount(), n, "通知のために窓を数え直さない")
    local c = F.toastCanvases()[1]
    ok(c._shown, "表示している")
    eq(c._level, 19, "タスクバーと同じ高さ (普通の窓より上)")
    eq(c._frame, { x = 1920 - 340, y = 1037 - 8 - 85, w = 340, h = 85 }, "タスクバー (y=1037) の 8 上、右端に揃える")
    local t = cards(c)[1].texts
    eq(t[1], "メール", "種類")
    ok(t[2]:match("^%d%d:%d%d$"), "届いた時刻")
    eq(t[3], "件名", "題")
    eq(t[4], "1行目\n2行目", "本文 (改行はそのまま)")
    local e = F.elements(c, "text")
    eq(e[2].textAlignment, "right", "時刻は右寄せ")
    eq(e[3].textFont, ".AppleSystemUIFontDemi", "題は半太字")
    local b = F.bars()[1]
    eq(F.labels(b), { "A  x" })
    eq(F.elements(b, "rectangle")[2].frame.w, 210, "窓ボタンの幅は通知で変わらない")
end)

test("通知: 新しい物が一番下に積まれ、左クリックした小窓だけ消える。右クリックで全部消える", function()
    local tb = boot()
    tb.pushNotice({ kind = "schedule", title = "会議", text = "10:00" })
    tb.pushNotice({ kind = "mail", title = "件名", text = "本文" })
    tb.pushNotice({ kind = "mattermost", title = "#general", text = "やあ" })
    local c = F.toastCanvases()[1]
    eq(cards(c)[1].texts[1], "Mattermost", "種類の名前")
    eq(titles(c), { "#general", "件名", "会議" })
    local cs = cards(c)
    eq(cs[1].y + cs[1].h, c._frame.h, "一番新しい物が一番下")
    eq(cs[2].y + cs[2].h + 8, cs[1].y, "その上に 8 空けて古い物")
    eq(c._frame.h, 70 * 3 + 8 * 2, "canvas は積んだ高さぶんだけ")
    eq(c._frame.y, 1037 - 8 - c._frame.h)

    clickCard(c, 2)   -- 真ん中 (件名) を消す
    eq(titles(c), { "#general", "会議" }, "押した小窓だけ消える")
    tb.pushNotice({ kind = "claude", title = "許可待ち: 会話", text = "Claude needs your permission" })
    eq(cards(c)[1].texts[1], "Claude", "AI ターミナルの許可待ち")
    clickCard(c, 1)
    eq(c._frame.h, 70 * 2 + 8, "詰めて積み直す")
    eq(#F.world().actions, 0, "窓は触らない")

    local w = F.world()
    w.mouse = { left = false, right = true }
    clickCard(c, 1)
    eq(#F.toastCanvases(), 0, "右クリックで全部消えて小窓も消える")
    eq(w.spaces.missionControl, 0, "Mission Control は開かない")
end)

test("通知: 左クリックでその通知の onClick を 1 回呼んでから消す。右クリックの全消しでは呼ばない。失敗しても消える", function()
    local tb = boot()
    local calls = {}
    tb.pushNotice({ kind = "mail", title = "一", text = "", onClick = function() calls[#calls + 1] = "一" end })
    tb.pushNotice({ kind = "mail", title = "二", text = "", onClick = function() error("boom") end })
    tb.pushNotice({ kind = "mail", title = "三", text = "", onClick = function() calls[#calls + 1] = "三" end })
    tb.pushNotice({ kind = "mail", title = "四", text = "" })   -- onClick 無し
    local c = F.toastCanvases()[1]
    clickCard(c, 3)   -- 二 (失敗する)
    eq(titles(c), { "四", "三", "一" }, "失敗しても消える")
    clickCard(c, 3)   -- 一
    eq(calls, { "一" })
    clickCard(c, 1)   -- 四 (onClick 無し)
    eq(titles(c), { "三" })
    F.world().mouse = { left = false, right = true }
    clickCard(c, 1)
    eq(#F.toastCanvases(), 0)
    eq(calls, { "一" }, "右クリックでは呼ばない")
end)

test("通知: 右上の × を押すと、その 1 件を onClick を呼ばずに消す。× の範囲 (右上 30 四方) の外は今までどおり開く", function()
    local tb = boot()
    local calls = {}
    for _, t in ipairs({ "一", "二", "三", "四" }) do
        tb.pushNotice({ kind = "mail", title = t, text = "本文", onClick = function() calls[#calls + 1] = t end })
    end
    local c = F.toastCanvases()[1]
    -- × は線 2 本で、小窓ごとに時刻の行の右端 (右の余白 14 の内側、8 四方)
    local segs = F.elements(c, "segments")
    eq(#segs, 2 * 4, "小窓ごとに 2 本")
    local s = segs[1].coordinates
    eq({ s[1].x, s[2].x }, { 340 - 14 - 8, 340 - 14 })
    eq(F.elements(c, "text")[2].frame.w, 340 - 2 * 14 - 8 - 8, "時刻は × の左で右寄せ")

    local function clickXY(k, dx, dy)
        F.click(c, 340 - dx, cards(c)[k].y + dy)
    end
    clickXY(1, 15, 15)        -- × の真ん中あたり (新しい 四)
    eq(titles(c), { "三", "二", "一" }, "× の小窓だけ消える")
    eq(calls, {}, "× では開かない")
    clickXY(1, 30, 5)         -- 左端の境界 (x = 310) は ×
    eq(titles(c), { "二", "一" }); eq(calls, {})
    clickXY(1, 31, 5)         -- 1 つ左 (x = 309) は × の外 = 開く
    eq(titles(c), { "一" }); eq(calls, { "二" })
    clickXY(1, 15, 30)        -- 下の境界 (y = 上端 + 30) は × の外 = 開く
    eq(#F.toastCanvases(), 0); eq(calls, { "二", "一" })
end)

test("通知: ボタン付きは本文の下に等分して並べ、小窓はその分だけ高い。ボタンを押すとその fn だけ 1 回呼んで消す", function()
    local tb = boot()
    local calls = {}
    local function act(name) return { title = name, fn = function() calls[#calls + 1] = name end } end
    tb.pushNotice({ kind = "claude", title = "許可待ち", text = "本文", onClick = function() calls[#calls + 1] = "開く" end,
                    actions = { act("許可（今回だけ）"), act("拒否") } })
    F.advance(0.7)   -- 出てすぐのボタンは効かない
    local c = F.toastCanvases()[1]
    local card = cards(c)[1]
    eq(card.h, 70 + 8 + 26, "本文の下に 8 空けて高さ 26 のボタンの行")
    eq(card.texts, { "Claude", card.texts[2], "許可待ち", "本文", "許可（今回だけ）", "拒否" })
    local bw = (340 - 2 * 14 - 8) / 2
    eq(card.buttons, {
        { x = 14, y = card.y + card.h - 11 - 26, w = bw, h = 26 },
        { x = 14 + bw + 8, y = card.y + card.h - 11 - 26, w = bw, h = 26 },
    }, "左右の余白の内側に、間 8 で 2 つ。下の余白 11 の上")
    local texts = F.elements(c, "text")
    eq(texts[5].textAlignment, "center", "ボタンの字は真ん中")

    local b = card.buttons
    F.click(c, b[2].x + b[2].w, b[2].y + b[2].h)   -- 右下の角 (境界) は押せる
    eq(calls, { "拒否" }, "onClick (開く) は呼ばない")
    eq(#F.toastCanvases(), 0, "押した小窓は消える")

    tb.pushNotice({ kind = "claude", title = "許可待ち", text = "本文", onClick = function() calls[#calls + 1] = "開く" end,
                    actions = { act("許可（今回だけ）"), act("拒否") } })
    F.advance(0.7)
    c = F.toastCanvases()[1]
    b = cards(c)[1].buttons
    F.click(c, b[1].x + b[1].w + 4, b[1].y + 5)   -- ボタンの間は本体 = 開く
    eq(calls, { "拒否", "開く" })

    tb.pushNotice({ kind = "claude", title = "t", text = "", actions = { act("許可") } })
    F.advance(0.7)
    c = F.toastCanvases()[1]
    b = cards(c)[1].buttons
    eq(#b, 1); eq(b[1].w, 340 - 2 * 14, "1 つなら幅いっぱい")
    F.click(c, b[1].x, b[1].y)   -- 左上の角
    eq(calls, { "拒否", "開く", "許可" })

    tb.pushNotice({ kind = "claude", title = "t", text = "", actions = { { title = "x", fn = function() error("boom") end } } })
    F.advance(0.7)
    c = F.toastCanvases()[1]
    b = cards(c)[1].buttons
    F.click(c, b[1].x + 1, b[1].y + 1)
    eq(#F.toastCanvases(), 0, "fn が失敗しても消える")

    tb.pushNotice({ kind = "claude", title = "t", text = "", onClick = function() calls[#calls + 1] = "開く" end,
                    actions = { act("許可") } })
    F.advance(0.7)
    c = F.toastCanvases()[1]
    F.click(c, 340 - 15, cards(c)[1].y + 15)
    eq(#F.toastCanvases(), 0, "× で消える")
    eq(calls, { "拒否", "開く", "許可" }, "× ではボタンも onClick も呼ばない")
end)

-- ボタン (許可・拒否) 付きの小窓を積む。押された物は calls に「許可1」のように入る
local function pushAsk(tb, calls, n)
    local function act(name) return { title = name, fn = function() calls[#calls + 1] = name .. n end } end
    tb.pushNotice({ kind = "claude", title = tostring(n), text = "本文", onClick = function() calls[#calls + 1] = "開く" .. n end,
                    actions = { act("許可"), act("拒否") } })
end

-- 一番下の小窓の「許可」の、画面上の位置
local function allowPos(c)
    local b = cards(c)[1].buttons[1]
    return c._frame.x + b.x + 5, c._frame.y + b.y + 5
end

local function pressAt(sx, sy) local c = F.toastCanvases()[1]; F.press(c, sx - c._frame.x, sy - c._frame.y) end
local function releaseAt(sx, sy) local c = F.toastCanvases()[1]; F.release(c, sx - c._frame.x, sy - c._frame.y) end
local function clickAtScreen(sx, sy) pressAt(sx, sy); releaseAt(sx, sy) end

test("通知: 「許可」をダブルクリックしても、詰めて同じ位置に来た次の小窓の「許可」は押されない。0.7 秒たてば押せる", function()
    local tb, calls = boot(), {}
    pushAsk(tb, calls, 1); pushAsk(tb, calls, 2)
    F.advance(0.7)
    local sx, sy = allowPos(F.toastCanvases()[1])
    clickAtScreen(sx, sy)
    eq(calls, { "許可2" })
    F.advance(0.1)
    clickAtScreen(sx, sy)
    eq(calls, { "許可2" }, "2 回目は効かない")
    eq(titles(F.toastCanvases()[1]), { "1" }, "小窓は残る (本体のクリックにもならない)")
    F.advance(0.55)
    clickAtScreen(sx, sy)
    eq(calls, { "許可2" }, "0.65 秒ではまだ")
    F.advance(0.1)
    clickAtScreen(sx, sy)
    eq(calls, { "許可2", "許可1" })
end)

test("通知: 押す直前・押している間に新しい小窓が割り込んでも、その「許可」は押されない", function()
    local tb, calls = boot(), {}
    pushAsk(tb, calls, 1)
    F.advance(0.7)
    local sx, sy = allowPos(F.toastCanvases()[1])
    pushAsk(tb, calls, 2)
    clickAtScreen(sx, sy)
    eq(calls, {}, "押す直前に届いた")
    F.advance(0.7)
    pressAt(sx, sy)            -- 2 の「許可」の上で押し
    pushAsk(tb, calls, 3)
    F.advance(1)
    releaseAt(sx, sy)          -- 離した時には 3 が同じ位置にいる
    eq(calls, {}, "押している間に届いた")
    eq(titles(F.toastCanvases()[1]), { "3", "2", "1" })
end)

test("通知: 動かなかった小窓のボタンはすぐ押せる (上の小窓が消えても、下の小窓の位置は変わらない)", function()
    local tb, calls = boot(), {}
    pushAsk(tb, calls, 1); pushAsk(tb, calls, 2)
    F.advance(0.7)
    local sx, sy = allowPos(F.toastCanvases()[1])
    clickCard(F.toastCanvases()[1], 2)   -- 上の小窓の本体
    clickAtScreen(sx, sy)
    eq(calls, { "開く1", "許可2" })
end)

test("通知: 実行するのは離した時。押した時は消さず、別の場所で離したら何もしない", function()
    local tb, calls = boot(), {}
    pushAsk(tb, calls, 1)
    F.advance(0.7)
    local c = F.toastCanvases()[1]
    local b = cards(c)[1].buttons
    F.press(c, b[1].x + 5, b[1].y + 5)
    eq({ #F.toastCanvases(), calls }, { 1, {} }, "押しただけでは消えない (離すのが下の窓に届かないように)")
    F.release(c, b[2].x + 5, b[2].y + 5)
    F.press(c, 100, 5); F.release(c, b[1].x + 5, b[1].y + 5)      -- 本体 → 許可
    F.press(c, b[1].x + 5, b[1].y + 5); F.release(c, 100, -50)    -- 許可 → 小窓の外
    F.press(c, 340 - 15, 15); F.release(c, 100, 5)                -- × → 本体
    eq({ #F.toastCanvases(), calls }, { 1, {} })
    F.world().mouse = { left = false, right = true }
    F.press(c, 100, 5)
    eq(#F.toastCanvases(), 1, "右クリックも離した時")
    F.release(c, 100, 5)
    eq({ #F.toastCanvases(), calls }, { 0, {} })
end)

test("通知: 長い題と本文は折り返して出す。本文は 10 行まで (超えた分は切れる。HS-S1 の修正)", function()
    local tb = boot()
    local title = string.rep("題", 60)
    local text = string.rep("本", 250)
    tb.pushNotice({ kind = "mail", title = title, text = text })
    local c = F.toastCanvases()[1]
    local texts = F.elements(c, "text")
    eq(texts[3].text, title); eq(texts[4].text, text)
    eq(texts[3].frame.h, 15 * 3, "題 720px → ceil(724/299) = 3 行")
    eq(texts[4].frame.h, 15 * 10, "本文 3000px → ceil(3004/299) = 11 行 → 上限の 10 行")
    eq(texts[3].textLineBreak, "charWrap")
    eq(c._frame.h, 40 + 15 * (3 + 10))
    tb.pushNotice({ kind = "mail", title = "t", text = "" })
    eq(#cards(c)[1].texts, 3, "本文が空なら本文の行は描かない")
    eq(cards(c)[1].h, 40 + 15)
end)

test("通知: 画面に収まらない分は出さず、下の物を消すと順に出てくる", function()
    local tb = boot()
    -- 1 枚 70、間 8。使える高さ 1037 - 8 = 1029 → 70n + 8(n-1) <= 1029 → 13 枚
    for i = 1, 20 do tb.pushNotice({ kind = "mail", title = "n" .. i, text = "x" }) end
    local c = F.toastCanvases()[1]
    local t = titles(c)
    eq(#t, 13); eq(t[1], "n20"); eq(t[13], "n8")
    ok(c._frame.y >= 0, "画面の上にはみ出さない")
    clickCard(c, 1)
    t = titles(c)
    eq(#t, 13); eq(t[1], "n19"); eq(t[13], "n7", "消すと奥の物が出てくる")
end)

test("windows(): バーに出している窓を、画面の順 → アプリ名 → 窓 ID で返す (出さない窓は入らない)", function()
    F.reset()
    F.addScreen(1, { x = 0, y = 0, w = 1920, h = 1080 })
    F.addScreen(2, { x = 1920, y = 0, w = 2560, h = 1440 })
    local tb = F.loadTaskbar(HS_DIR)
    local b, a = app("com.example.b", "B"), app("com.example.a", "A")
    F.addWindow({ app = b, id = 5, title = "b5", screen = 1 })
    F.addWindow({ app = a, id = 9, title = "a9", screen = 2 })
    F.addWindow({ app = a, id = 7, title = "a7", screen = 1 })
    F.addWindow({ app = a, id = 3, title = "a3", screen = 1 })
    F.addWindow({ app = b, id = 4, title = "パレット", screen = 1, standard = false })
    F.addWindow({ app = app("org.hammerspoon.Hammerspoon", "Hammerspoon"), id = 1, title = "hs", screen = 1 })
    local ids = {}
    for _, w in ipairs(tb.windows()) do ids[#ids + 1] = w:id() end
    eq(ids, { 3, 7, 5, 9 })
end)

test("通知: 全部の画面に出て、どれかで消せば全部から消える。stop/start・画面の抜き差しでも残る", function()
    F.reset()
    F.addScreen(1, { x = 0, y = 0, w = 1920, h = 1080 })
    F.addScreen(2, { x = 1920, y = 0, w = 2560, h = 1440 })
    local tb = F.loadTaskbar(HS_DIR)
    tb.start()
    F.advance(0.2)
    tb.pushNotice({ kind = "mail", title = "件名", text = "本文" })
    tb.pushNotice({ kind = "mail", title = "二通目", text = "本文" })
    local byX = {}
    for _, c in ipairs(F.toastCanvases()) do byX[c._frame.x] = c end
    ok(byX[1920 - 340] and byX[1920 + 2560 - 340], "それぞれの画面の右端")
    eq(byX[1920 + 2560 - 340]._frame.y, 1440 - 43 - 8 - (70 * 2 + 8), "その画面のタスクバーの上")
    tb.stop()
    eq(#F.toastCanvases(), 0, "stop で小窓も片付ける")
    tb.start()
    F.advance(0.2)
    eq(#F.toastCanvases(), 2, "start し直すと出直す")
    for _, c in ipairs(F.toastCanvases()) do eq(titles(c), { "二通目", "件名" }) end
    clickCard(F.toastCanvases()[2], 1)
    for _, c in ipairs(F.toastCanvases()) do eq(titles(c), { "件名" }, "どちらからも消える") end
    F.removeScreen(2)
    F.fireScreen()
    F.advance(0.2)
    eq(#F.toastCanvases(), 1, "外した画面の小窓は消える")
end)

test("通知: 100 件を超えたら古い物から捨て、ログに題も本文も出さない", function()
    local tb = boot()
    for i = 1, 101 do tb.pushNotice({ kind = "mail", title = "題" .. i, text = "秘密" .. i }) end
    ok(hasLog("dropped the oldest"), "捨てたことはログに残す")
    for _, l in ipairs(F.world().logs) do
        ok(not l:find("題") and not l:find("秘密"), "ログに題・本文が出ない")
    end
    -- 残っているのは 題2〜題101 の 100 件。新しい方から 87 件消すと 題2〜題14 の 13 件
    local c = F.toastCanvases()[1]
    for _ = 1, 87 do clickCard(c, 1) end
    local t = titles(c)
    eq(#t, 13); eq(t[1], "題14"); eq(t[13], "題2", "一番古い 題1 は捨てられている")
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
io.write(string.format("taskbar: %d 件中 %d 件失敗\n", #tests, failures))
os.exit(failures == 0 and 0 or 1)
