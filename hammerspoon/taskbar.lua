-- 画面下に貼り付くWin風タスクバー
-- ディスプレイごとに「そのディスプレイ上のウィンドウ一覧」を表示し、
-- 左クリックでアクティブ化する。クローズ操作は持たない
-- (ボタン内に × を置くとアプリ切替時に踏むため。理由は下の「× の廃止」参照)。
--
-- 設計メモ:
--   * hs.canvas をディスプレイごとに1枚ずつ作る
--   * hs.window.filter のサブスクリプションで再描画
--   * 全イベントは scheduleRefresh で 200ms にまとめて主スレッド負荷を抑える
--     (連射継続時も最長1秒で必ずflushするmax-wait付きdebounce)
--   * filter が取りこぼす Adobe/Parallels 対策は 2 段: 1 秒間隔で CGWindowList の
--     窓 ID 集合だけ比べる軽い検知 (AX を介さず数 ms) と、8 秒間隔の保険 refresh

local M = {}

local BAR_H        = 43
-- ウィンドウ配置側 (init.lua の moveToDisplay) がバー高さを差し引くために公開する。
-- ここが唯一の定義。呼び出し側や Karabiner の URL に値を複製しないこと
-- (複製すると BAR_H 変更時に無言でウィンドウがバーに潜り込む)。
M.BAR_H = BAR_H
-- hs.canvas のウィンドウは上端に↕(縦リサイズカーソル)が出る (リサイズ無効化APIが無い)。
-- ウィンドウを上に CURSOR_PAD だけ広げ、↕の判定縁を可視バーの外(透明帯)へ逃がす。
-- 中身は transformation で同量下げ位置不変。透明帯はクリックを奪うため、最小限の値にし、
-- かつ click 時は y-guard で「帯のクリックは無視」して誤アプリ切替を防ぐ。
local CURSOR_PAD   = 4
local ITEM_W       = 210   -- ボタン幅の最大値 (ウィンドウが少ないとき)
local MIN_ITEM_W   = 60    -- ボタン幅の最小値 (圧縮の下限。アイコン+タイトル数文字が残る幅)
local ITEM_GAP     = 4
local ITEM_PAD     = 6
-- アイコン一辺 = ボタンの高さ (バー高 - 上下 4px)。ボタンの上下縁いっぱいに置く。
-- macOS のアプリアイコンは画像自体に約10%の透明余白を持つ (1024px キャンバスに
-- 824px の角丸) ため、縁に接して見えることはなく、左右の余白もこの透明分で足りる。
-- 圧縮の下限幅ではタイトルの取り分が itemW - ICON_W - 8 = 17px しか残らない。
-- MIN_ITEM_W を下げるならタイトルが消えないか確認すること。
local ICON_W       = BAR_H - 8
-- 11 → 13 (ぼやけ対策, 2577ad4) → 12。ぼやけの主因はシステムフォント未指定と y 座標の
-- 端数だったので、それらを直した後は 12 の方がむしろ輪郭が締まって見えた (実機確認)。
local FONT_SIZE    = 12
local FONT_NAME    = ".AppleSystemUIFont"
local BG_COLOR     = { red = 0.10, green = 0.10, blue = 0.10, alpha = 0.92 }
local ITEM_BG      = { red = 0.20, green = 0.20, blue = 0.20, alpha = 1.0 }
local ITEM_BG_MIN  = { red = 0.14, green = 0.14, blue = 0.14, alpha = 1.0 }
-- 純白 (0.95) は暗い背景で滲んで見えるので、VSCode Dark+ の editor.foreground
-- (#D4D4D4 = 212/255 ≒ 0.83) に合わせて少しだけグレーを混ぜている。
local TEXT_COLOR   = { white = 0.83 }
local TEXT_MIN     = { white = 0.55 }

-- ボタンのラベルは「アプリ名 + ウィンドウタイトル」(例: "VSCode  taskbar.lua")。
-- どの窓がどのアプリのものか、アイコンを見分けなくても読めるようにするため。
-- 幅は増えないので、その分だけタイトル本体の取り分が減る (2行折り返しに回る)。
local APP_NAME_SEP  = "  "

-- 表示用の短縮名 (実際のアプリ名 -> バーに出す名前)。
-- 正式名は長くボタン幅を食うだけなので、頻用アプリだけ縮める。
-- 未登録のアプリはアプリ名がそのまま出る。
local APP_NAME_ALIAS = {
    ["Code"]                     = "VSCode",
    ["リモート デスクトップ接続"] = "RDP",
    ["Google Chrome"]            = "Chrome",
    ["Microsoft Edge"]           = "Edge",
    ["Adobe Bridge 2026"]        = "Bridge",
    ["Directory Opus"]           = "DOpus",
}

-- バーに出さないアプリ (bundleID)。
-- 常駐して画面端に貼り付くタイプのアプリは、窓としては標準扱い (isStandard() が true)
-- なので snapshotWindow の一般則では落とせない。ここで名指しで除外する。
local EXCLUDED_BUNDLES = {
    ["org.hammerspoon.Hammerspoon"] = true,  -- 自分自身 (タスクバーの canvas を含む)
    ["local.zero-reach.downloads-shelf"] = true,  -- 英数+E の置き場 (常駐・キーで出し入れ)
}

-- screenId -> { canvas, w, lastSig, lastDropped, items = { {win, x1, x2}, ... } }
--   items の x1..x2 がクリック領域 (canvas ローカル座標)。ボタン全幅がそのまま当たり判定。
local bars = {}
local refreshTimer
local windowFilter
local refreshDebounce
local lastScreenSig = ""
local refresh -- forward declaration

-- 空き領域のダブルクリック判定用 (同じバー上で連続クリックされたか)
-- macOS 標準のダブルクリック間隔(既定〜0.5秒)に合わせる
local DBLCLICK_SEC = 0.5
local lastEmptyClick = { id = nil, at = 0 }

-- バースト発火するイベントを 200ms trailing debounce で1回に集約
-- (Tahoe の Liquid Glass が windowTitleChanged を連射する対策)
-- タイトル変化の体感反映 200ms 以内なら誤差。AX列挙コストを抑える。
--
-- ただし純 trailing だと 200ms 未満間隔でイベントが来続ける限り
-- コールバックが一度も走らない starvation に陥る (Liquid Glass のタイトル
-- 連射が継続するケース)。MAX_WAIT の締切を設け、バースト開始から最長
-- MAX_WAIT 秒で必ず1回 flush する (leading でなく max-wait 付き trailing)。
local DEBOUNCE_DELAY = 0.2
local MAX_WAIT       = 1.0
local refreshDeadline
local function scheduleRefresh()
    local now = hs.timer.secondsSinceEpoch()
    if refreshDebounce then
        refreshDebounce:stop()
    else
        -- 新しいバーストの開始: 最大待ち時間の締切を設定
        refreshDeadline = now + MAX_WAIT
    end
    -- trailing は now+DEBOUNCE_DELAY だが、締切を超えない範囲に丸める
    local delay = math.min(DEBOUNCE_DELAY, math.max(0, refreshDeadline - now))
    refreshDebounce = hs.timer.doAfter(delay, function()
        refreshDebounce = nil
        refreshDeadline = nil
        refresh()
    end)
end

-- filter 取りこぼし対策 (Adobe / Parallels は windowFilter にイベントが来ない)。
--
-- 軽い変化検知 (1 秒間隔): hs.window._orderedwinids() は CGWindowList から画面上の
-- 通常窓 (layer 0) の ID を返す。WindowServer への 1 回の問い合わせで、アプリごとの
-- AX 往復 (refresh 1 回で 83 アプリ分 ≒ 50ms、詰まったアプリがいれば最大 1 秒ずつ待つ)
-- を伴わず実測 4ms。窓の開閉・最小化・hide で ID 集合が変わった時だけ refresh を予約する。
-- タイトル変更とディスプレイ間移動は ID が変わらないので拾えない。移動のうち F13 の
-- 移動は init.lua が requestRefresh で知らせてくる。それ以外は下の 8 秒 poll に任せる。
--
-- 保険ポーリング (8 秒間隔): 無条件に refresh を予約する。
-- どちらもディスプレイスリープ中は止める (寝てる画面に描画して AppKit エラーを吐くため)。
local WATCH_INTERVAL = 1
local POLL_INTERVAL  = 8
local watchTimer
local lastWinIdSig
local function winIdSig()
    local ids = hs.window._orderedwinids()
    table.sort(ids)
    return table.concat(ids, ",")
end
local function startPoll()
    if refreshTimer then return end
    lastWinIdSig = winIdSig()
    watchTimer = hs.timer.doEvery(WATCH_INTERVAL, function()
        local sig = winIdSig()
        if sig ~= lastWinIdSig then
            lastWinIdSig = sig
            scheduleRefresh()
        end
    end)
    refreshTimer = hs.timer.doEvery(POLL_INTERVAL, scheduleRefresh)
end
local function stopPoll()
    if watchTimer then watchTimer:stop(); watchTimer = nil end
    if refreshTimer then refreshTimer:stop(); refreshTimer = nil end
end

-- 生存監視用。refresh が最後に完走した時刻からの経過秒を返す。
--
-- windowFilter の購読 / refreshTimer / screen・app・caffeinate の各 watcher には
-- どれも生存確認 API が無く、個別に「生きているか」を問うことができない。
-- そこで機構ごとに調べるのをやめ、「結果として描画が更新され続けているか」という
-- 単一の観測点に集約する。どれが倒れてもここが進まなくなるので一度に検出できる。
--
-- ディスプレイスリープ中はポーリングを意図的に止めており更新が無いのが正常なので、
-- その間は nil (=判定不能) を返して監視側に見送らせる。
-- 見送るのはディスプレイスリープ中だけ。ポーリングが止まっている理由がスリープでない
-- (作り直しの start が途中で失敗した等) なら経過秒を返し、監視にもう一度作り直させる
-- (以前は「ポーリング停止中」を全部スリープ扱いにしていて、作り直しに 1 回失敗すると永久に凍った)
local lastRefreshAt = 0
local displayAsleep = false
function M.secondsSinceRefresh()
    if displayAsleep then return nil end
    return hs.timer.secondsSinceEpoch() - lastRefreshAt
end

-- 現在のスクリーンID集合を表す文字列 (構成変化検出用)
local function currentScreenSig()
    local ids = {}
    for _, s in ipairs(hs.screen.allScreens()) do ids[#ids + 1] = s:id() end
    table.sort(ids)
    return table.concat(ids, ",")
end

-- 通知の小窓の字体。測定用 canvas の要素番号も兼ねる (ensureMeasureCanvas が同じ物を載せる)
local TOAST_FONTS = {
    meta  = { idx = 2, font = FONT_NAME, size = 11 },
    title = { idx = 3, font = ".AppleSystemUIFontDemi", size = 13 },   -- システムの半太字
    body  = { idx = 4, font = FONT_NAME, size = 13 },
}

-- テキスト幅の測定専用 canvas (表示しない)。
-- minimumTextSize は canvas 要素のフォント属性を使って測るので、実際に描くのと
-- 同じ FONT_NAME / FONT_SIZE を持つ要素をひとつだけ載せておく。
-- 描画用の bar.canvas を使わないのは、renderBar が replaceElements で要素を作り直す
-- 途中で測る必要があり、測定対象の要素番号が描画順に依存してしまうため。
local measureCanvas
local function ensureMeasureCanvas()
    if measureCanvas then return measureCanvas end
    local c = hs.canvas.new({ x = 0, y = 0, w = 1, h = 1 })
    if not c then return nil end   -- 測れない環境では折り返し判定を諦めて1行に倒す
    c[1] = { type = "text", text = "", textFont = FONT_NAME, textSize = FONT_SIZE }
    -- canvas の要素は 1 から詰めて入れないとエラーになるので、番号順に入れる
    -- (pairs の順は決まっていないので使わない)
    for _, f in ipairs({ TOAST_FONTS.meta, TOAST_FONTS.title, TOAST_FONTS.body }) do
        assert(f.idx == #c + 1)
        c[f.idx] = { type = "text", text = "", textFont = f.font, textSize = f.size }
    end
    measureCanvas = c
    return measureCanvas
end

-- 右端の時計。2行で、どちらも右寄せ:
--   08/2026年12月14日(月)   ← 先頭は令和の年 (西暦 - 2018) を2桁で
--               09:05:30
-- 窓ボタンの描き直し (renderBar) とは別に、毎秒この1要素の文字だけを書き換える。
-- 秒が変わる瞬間に合わせるため、毎回次の秒の頭まで待つ (doEvery(1) だと
-- 起動時の端数ずれがずっと残り、最大1秒近く遅れて見える)。
-- 右寄せなので、数字ごとに幅が違っても右端は揺れない。
-- 幅は長い方の1行目で測る (曜日は全角1文字なのでどの曜日でも同じ幅)。
local CLOCK_SAMPLE = "00/2026年12月14日(月)"
local WEEKDAYS = { "日", "月", "火", "水", "木", "金", "土" }
local CLOCK_GAP    = 12   -- 窓ボタンとの間
local clockTimer
local clockSize   -- 幅は書式で決まるので1回だけ測る

-- 通知の小窓 (Tsuzuri から notify.lua 経由で届く)。
-- 各画面のタスクバーのすぐ上、右端に積む。新しい物が一番下 (タスクバーの真上) に出て、
-- 古い物は上へ押し上げる。小窓には種類・題・本文を折り返して全部出す。
-- 小窓を左クリックするとその1件が消える (Tsuzuri を前に出す)。右上の × は消すだけ。右クリックで全部消える。
-- 画面に収まらない分は出さず、下の物を消すと順に出てくる。全部の画面に同じ物を出す。
-- 本文を含むのでメモリだけに持ち、ログにもファイルにも書かない (Hammerspoon の再読込で消える)。
-- 見た目は macOS の通知 (ダークモード) に寄せる: 角の大きい暗い板に細い縁、
-- 上に小さく種類と届いた時刻、その下に太めの題と本文。色の帯や枠の色付けはしない。
local TOAST_W       = 340
local TOAST_PAD_X   = 14
local TOAST_PAD_Y   = 11
local TOAST_HEAD_GAP = 3   -- 種類・時刻の行と題の間
local TOAST_GAP     = 8    -- 小窓どうし、タスクバーとの間
-- 本文は 10 行まで (超えた分は切れて見えない。全文は押すと前に出る Tsuzuri で読む)。
-- 上限が無いと画面より高い 1 件で積むのが止まり、古い物も含めて小窓が 1 枚も出なくなる (右クリックで消すこともできない)
local TOAST_BODY_MAX_LINES = 10
local TOAST_MARGIN  = 0    -- タスクバーの右端 (= 最大化した窓の右端) との間。揃えて隙間なし
local TOAST_RADIUS  = 14
local TOAST_X_SIZE  = 8    -- 右上の × の大きさ。時刻はその左に寄せる
local TOAST_X_HIT   = 30   -- 小窓の右上のこの四方を押すと × (開かずに消す)
local TOAST_BTN_H   = 26   -- 本文の下に並べるボタン (AI ターミナルの許可に答える物) の高さ
local TOAST_BTN_GAP = 8    -- 本文とボタンの間、ボタンどうしの間
local TOAST_BTN_BG  = { white = 1.0, alpha = 0.12 }
-- 小窓が出た・動いた直後のこの秒数は、その小窓のボタンを効かせない。消えた分だけ詰めるので、ダブルクリックの
-- 2 回目が次の小窓の「許可」に当たる。押す直前に届いた小窓が割り込んだ時も、見ていない物を許可してしまう。
-- ダブルクリックの間隔 (0.5 秒) より長くする
local TOAST_BTN_GUARD = 0.7
local NOTICE_MAX    = 100  -- これを超えたら古い物から捨てる (捨てたことだけログに残す)
local TOAST_BG      = { red = 0.17, green = 0.17, blue = 0.18, alpha = 0.96 }
local TOAST_EDGE    = { white = 1.0, alpha = 0.10 }
local TOAST_META    = { white = 0.55 }
local TOAST_TITLE   = { white = 0.95 }
local TOAST_TEXT    = { white = 0.82 }
local NOTICE_KIND  = { schedule = "予定", mail = "メール", mattermost = "Mattermost", claude = "Claude" }
local notices = {}   -- 古い順。出すのは末尾 (一番新しい物)
local noticeSeq = 0

local function clockText(now)
    local t = os.date("*t", math.floor(now))
    return string.format("%02d/%04d年%02d月%02d日(%s)\n%02d:%02d:%02d",
        t.year - 2018, t.year, t.month, t.day, WEEKDAYS[t.wday], t.hour, t.min, t.sec)
end

local function measureClock()
    if clockSize then return clockSize end
    local mc = ensureMeasureCanvas()
    local size = mc and mc:minimumTextSize(1, CLOCK_SAMPLE)
    -- minimumTextSize は約4pt の誤差がある (ドキュメント記載) ので、その分広げる
    if size then clockSize = { w = math.ceil(size.w) + 4, h = size.h * 2 } end
    return clockSize or { w = 160, h = (FONT_SIZE + 3) * 2 }
end

-- bundleID -> hs.image。成功時のみキャッシュする。
-- 取得失敗(アプリ起動直後でアイコン未準備のとき等)はキャッシュせず、
-- 次回 render で再試行する。失敗を永続キャッシュするとアイコンが
-- 二度と出なくなるため。signature にアイコン有無を含めることで、
-- 後からアイコンが取得できた時点で再描画される (renderBar 参照)。
--
-- bundleID で引けないときは、実行中プロセスの bundle から直接読む。
-- Parallels に登録していない Windows アプリ (自作 exe 等) をコヒーレンスで起動すると、
-- Parallels は一時フォルダ ($TMPDIR/{VM-UUID}/<hash>.app) に使い捨ての bundle を作り、
-- その Resources に exe のアイコンを書き出す。この bundle は LaunchServices に
-- 登録されないので bundleID からパスを引けない。その場合 imageFromAppBundle(bid) は
-- nil ではなく汎用の書類アイコンを返すので、結果ではなくパスの有無で分岐する。
-- pathForBundleID も引けないときは nil ではなく "" を返す (Lua では真) ので空文字も弾く。
-- app:path() は NSRunningApplication の bundleURL で AX を経由しないので、ここで引いても安い。
-- .icns を直接読むと余白なしで枠いっぱいに描かれ他より大きく見えるので、
-- 他のアプリ (imageFromAppBundle) と同じく NSWorkspace の iconForFile で引く。
local iconCache = {}

local function iconFromBundlePath(path)
    if not path or path == "" then return nil end
    return hs.image.iconForFile(path)
end

local function getAppIcon(bid, app)
    if not bid or bid == "" then return nil end
    local cached = iconCache[bid]
    if cached then return cached end
    local img
    local registered = hs.application.pathForBundleID(bid)
    if (registered and registered ~= "") or not app then
        img = hs.image.imageFromAppBundle(bid)
    else
        img = iconFromBundlePath(app:path()) or hs.image.imageFromAppBundle(bid)
    end
    if img then iconCache[bid] = img end
    return img
end

-- 分解形(NFD)の仮名を合成形(NFC)へ直すための表。
-- Parallels のコヒーレンス窓は AX 経由のアプリ名を NFD で返す。"デ" が
-- "テ"+U+3099 の2文字になるため、NFC で書かれたウィンドウタイトルや下の別名表とは
-- 見た目が同じでもバイト列が一致せず、比較が無言で外れる。
-- キーの基底文字は結合記号を持たない文字なので、エディタが正規化しても壊れない。
local KANA_V  = "\227\130\153"   -- U+3099 結合濁点
local KANA_SV = "\227\130\154"   -- U+309A 結合半濁点
local KANA_COMPOSE = {
    -- 濁点
    ["う"..KANA_V] = "ゔ", ["か"..KANA_V] = "が", ["き"..KANA_V] = "ぎ", ["く"..KANA_V] = "ぐ", ["け"..KANA_V] = "げ", ["こ"..KANA_V] = "ご",
    ["さ"..KANA_V] = "ざ", ["し"..KANA_V] = "じ", ["す"..KANA_V] = "ず", ["せ"..KANA_V] = "ぜ", ["そ"..KANA_V] = "ぞ", ["た"..KANA_V] = "だ",
    ["ち"..KANA_V] = "ぢ", ["つ"..KANA_V] = "づ", ["て"..KANA_V] = "で", ["と"..KANA_V] = "ど", ["は"..KANA_V] = "ば", ["ひ"..KANA_V] = "び",
    ["ふ"..KANA_V] = "ぶ", ["へ"..KANA_V] = "べ", ["ほ"..KANA_V] = "ぼ", ["ゝ"..KANA_V] = "ゞ", ["ウ"..KANA_V] = "ヴ", ["カ"..KANA_V] = "ガ",
    ["キ"..KANA_V] = "ギ", ["ク"..KANA_V] = "グ", ["ケ"..KANA_V] = "ゲ", ["コ"..KANA_V] = "ゴ", ["サ"..KANA_V] = "ザ", ["シ"..KANA_V] = "ジ",
    ["ス"..KANA_V] = "ズ", ["セ"..KANA_V] = "ゼ", ["ソ"..KANA_V] = "ゾ", ["タ"..KANA_V] = "ダ", ["チ"..KANA_V] = "ヂ", ["ツ"..KANA_V] = "ヅ",
    ["テ"..KANA_V] = "デ", ["ト"..KANA_V] = "ド", ["ハ"..KANA_V] = "バ", ["ヒ"..KANA_V] = "ビ", ["フ"..KANA_V] = "ブ", ["ヘ"..KANA_V] = "ベ",
    ["ホ"..KANA_V] = "ボ", ["ワ"..KANA_V] = "ヷ", ["ヰ"..KANA_V] = "ヸ", ["ヱ"..KANA_V] = "ヹ", ["ヲ"..KANA_V] = "ヺ", ["ヽ"..KANA_V] = "ヾ",
    -- 半濁点
    ["は"..KANA_SV] = "ぱ", ["ひ"..KANA_SV] = "ぴ", ["ふ"..KANA_SV] = "ぷ", ["へ"..KANA_SV] = "ぺ", ["ほ"..KANA_SV] = "ぽ", ["ハ"..KANA_SV] = "パ",
    ["ヒ"..KANA_SV] = "ピ", ["フ"..KANA_SV] = "プ", ["ヘ"..KANA_SV] = "ペ", ["ホ"..KANA_SV] = "ポ",
}

-- タイトル比較用の正規化。前後の空白を落とし、ゼロ幅文字を除去する。
-- Parallels のコヒーレンス窓はタイトル末尾に空白を付ける。Edge はアプリ名の途中
-- (Microsoft と Edge の間) に U+200B を挟むため、素の比較ではアプリ名と一致しない。
local function normalize(s)
    -- 先に NFD の仮名を合成する (3バイトの基底文字 + 3バイトの結合記号)。
    s = s:gsub("([\226-\239][\128-\191][\128-\191])(\227\130[\153\154])",
        function(base, mark) return KANA_COMPOSE[base .. mark] end)
    -- Lua の %s は ASCII 空白しか見ないので、非 ASCII の空白は先に普通の空白へ寄せる。
    s = s:gsub("\194\160", " ")       -- U+00A0 NO-BREAK SPACE
    s = s:gsub("\227\128\128", " ")  -- U+3000 IDEOGRAPHIC SPACE (全角空白)
    s = s:gsub("\226\128\139", "")   -- U+200B ZERO WIDTH SPACE
    s = s:gsub("\239\187\191", "")   -- U+FEFF ZERO WIDTH NO-BREAK SPACE
    -- Parallels のコヒーレンス窓はタイトル末尾に NUL を付ける (空白ではないので
    -- %s のトリムでは落ちず、アプリ名の段との比較が無言で外れる)。制御文字ごと除去する。
    s = s:gsub("%c", "")
    s = s:gsub("^%s+", "")
    s = s:gsub("%s+$", "")
    return s
end

-- " - " 区切りのタイトルから、アプリ名そのものの段を取り除く。
--   "192.168.1.176 - リモート デスクトップ接続"        -> "192.168.1.176"
--   "... - YouTube - Google Chrome - 章吾 (appbay.org)" -> "... - YouTube - 章吾 (appbay.org)"
-- アプリ名を前置する以上、タイトル内の同じ名前は情報量ゼロで幅を食うだけなので落とす。
--
-- 段がアプリ名の前方一致でも落とす。Adobe Bridge はアプリ名が "Adobe Bridge 2026" なのに
-- タイトルの段は "Adobe Bridge" で、完全一致だと取りこぼすため。ただし短い段まで巻き込むと
-- 無関係な語を消しかねないので、4文字以上の段に限る。
local function stripAppSegment(title, appName)
    if appName == "" then return title end
    local kept, pos = {}, 1
    while true do
        local a, b = title:find(" - ", pos, true)
        local seg = normalize(a and title:sub(pos, a - 1) or title:sub(pos))
        local isAppName = (seg == appName)
            -- 段がアプリ名の一部 ("Adobe Bridge" ⊂ "Adobe Bridge 2026")
            or (#seg >= 4 and appName:sub(1, #seg) == seg)
            -- 段がアプリ名+版番号 ("Obsidian 1.13.7")。付加情報を版番号らしい文字列に
            -- 限る。「アプリ名 + 空白」で始まる段を全部落とすと、"Google Chrome の使い方"
            -- のような本文の段や、" - " を持たない 1 段だけのタイトル
            -- ("4K Video Downloader+ サブタイトル") まで丸ごと消える。
            or (#appName >= 4 and seg:sub(1, #appName) == appName
                and seg:sub(#appName + 1):match("^ v?[%d%.]+$") ~= nil)
        if seg ~= "" and not isAppName then kept[#kept + 1] = seg end
        if not a then break end
        pos = b + 1
    end
    return table.concat(kept, " - ")
end

-- ボタンに出す1行ぶんのラベル。
local function labelFor(e)
    local appName = normalize(e.appName)
    local shown = APP_NAME_ALIAS[appName] or appName
    local raw = normalize(e.title)
    local title = stripAppSegment(raw, appName)
    -- " - " 区切りを持たず "アプリ名 サブタイトル" と続くだけの窓 (4K Video Downloader+ 等)。
    -- 段に割れないので stripAppSegment では落ちない。先頭のアプリ名だけ削る。
    -- 境界は空白に限る ("Google Chromeの使い方" を "の使い方" に欠けさせない)。
    -- 元から段に割れるタイトルには適用しない (本文の段がアプリ名で始まる場合に欠けるため)。
    if appName ~= "" and not raw:find(" - ", 1, true)
        and title:sub(1, #appName + 1) == appName .. " " then
        local rest = normalize(title:sub(#appName + 2))
        if rest ~= "" then title = rest end
    end
    -- 無題ウィンドウ、およびタイトルがアプリ名だけだった窓はアプリ名のみになる
    if title == "" then return shown end
    if shown == "" then return title end
    return shown .. APP_NAME_SEP .. title
end

-- ウィンドウ1枚ぶんの属性を1回だけ読み取り、素の Lua テーブルに写して返す。
-- 出すべきでない窓は nil を返す (旧 isTaskable の判定をここに統合)。
--
-- なぜスナップショットにするか:
--   AX の問い合わせは1回ごとに hs.window.timeout(1) の上限まで待つ可能性があり、
--   詰まったアプリが1つでもいると「往復回数 × 最大1秒」が主スレッドの停止時間に
--   なる。以前は同じ属性を判定・ソート・描画で別々に引いており、application() は
--   窓あたり3回、id() に至ってはソート比較関数の中から O(n log n) 回呼ばれていた。
--   1パスに畳むことで往復回数を窓数に比例する分だけに抑える。
--
-- これは refresh 1回ごとに作って捨てる使い捨ての値であって、永続キャッシュでは
-- ないこと。窓の状態を跨いで持つと「閉じたのに消えない窓」のような腐り方をする。
local function snapshotWindow(win)
    local app = win:application()
    if not app then return nil end
    local bid = app:bundleID()
    if bid and EXCLUDED_BUNDLES[bid] then return nil end

    local isHidden = app:isHidden() or false
    local title = win:title() or ""

    -- 出す/出さないの判定。最小化中もタスクバーに残す
    -- (クリックで復元する Win 風挙動のため)。
    local taskable = win:isStandard()
    if not taskable and bid == "com.apple.finder" and isHidden then
        -- Finder は app:hide() 中に win:isStandard() が false に変わるため特例で許可。
        -- 無題ウィンドウ (デスクトップ用) は除外したいので title 必須。
        taskable = (title ~= "")
    end
    if not taskable then
        -- Adobe Bridge のように、AX 的な標準ウィンドウを作らないアプリへの特例。
        -- Bridge のメイン窓は role=AXLayoutArea / subrole=AXFloatingWindow で、
        -- isStandard() が false になるためここまで落ちてくる。
        -- ただし macOS 自身が AXWindows に載せている実体であり、実測で
        -- id / title / frame / screen / AXRaise / AXCloseButton が全て揃っている
        -- (= バーの描画もクリックによるアクティブ化も成立する) ので出す。
        --
        -- 条件を「role が AXWindow ですらない」に絞っているのはパレット類を巻き込まないため。
        -- Adobe 系のフローティングパレットは role=AXWindow + subrole=AXFloatingWindow なので
        -- この条件には該当せず、従来通り除外される。無題の要素も除くので title は必須。
        -- role() は標準ウィンドウでは不要なので、ここまで落ちた窓だけで引く。
        local role = win:role()
        taskable = (role ~= nil and role ~= "AXWindow" and title ~= "")
    end
    if not taskable and bid and bid:find("^com%.parallels%.winapp%.") then
        -- コヒーレンスの Windows アプリでタイトルバーを自前描画する窓への特例
        -- (Visual Studio、WindowChrome 化した自作 WPF アプリの Markdown Editor 等)。
        -- Parallels はこの種の窓を subrole=AXUnknown で返すので isStandard() が false になる。
        -- role は AXWindow なので上の Bridge 特例にも該当しない。
        --
        -- 以前は Visual Studio だけに絞っていたが、自作アプリも同じ理由で消えたので
        -- Parallels の Windows アプリ全般に広げた。bundleID は exe パスの MD5 で
        -- 版や置き場所で変わるため、アプリ単位の指定はしない (prefix で判定)。
        -- 無題の AXUnknown (Coherence Helper の窓、ポップアップ類) は除くので title は必須。
        taskable = (title ~= "" and win:subrole() == "AXUnknown")
    end
    if not taskable then return nil end

    local screen = win:screen()
    if not screen then return nil end

    return {
        win      = win,
        -- id は signature とソートの第2キーに使う。nil を返す窓が居ても
        -- テーブル添字エラーで refresh 全体を落とさないよう 0 に倒す
        -- (順序が多少乱れるだけで、描画もクリックも成立する)。
        id       = win:id() or 0,
        screen   = screen,
        screenId = screen:id(),
        appName  = app:name() or "",
        bundle   = bid,
        -- アイコンを bundleID で引けなかった時の取得元 (getAppIcon 参照)。
        -- snapshot は使い捨てなので参照を持っても腐らない
        app      = app,
        title    = title,
        -- Finder の app:hide() もグレーアウト扱い (個別 minimize は出来ないため)
        isMin    = win:isMinimized() or isHidden,
    }
end

-- ディスプレイ毎にウィンドウをグループ化
local function groupWindowsByScreen()
    local map = {}
    for _, win in ipairs(hs.window.allWindows()) do
        -- 窓1枚の AX 例外で refresh 全体を落とさない。終了しかけの窓を掴むのは
        -- 日常的に起きるが、そこで抜けるとバーが丸ごと更新されなくなり、復旧は
        -- init.lua の30秒ウォッチドッグ待ちになる。読めない窓だけ捨てて続行し、
        -- 次の refresh で拾い直す (AXタイムアウト時と同じ「その窓が一瞬消える」で済ませる)。
        local ok, e = pcall(snapshotWindow, win)
        if not ok then
            hs.printf("[taskbar] window skipped: %s", tostring(e))
        elseif e then
            local id = e.screenId
            map[id] = map[id] or { screen = e.screen, wins = {} }
            table.insert(map[id].wins, e)
        end
    end
    -- allWindows() は z-order (最近フォーカスが先頭) を返すため、フォーカスのたびに
    -- 並びが変わりアクティブ窓が左へ飛ぶ。アプリ名 → ウィンドウID の2段で固定する。
    --
    -- 第1キーをアプリ名にしているのは、同じアプリの窓 (VSCode を2つ開いた等) を
    -- 隣り合わせて探しやすくするため。第2キーのウィンドウIDは生成順で安定なので、
    -- 同じアプリ内の並びもフォーカスでは動かない。
    -- 比較関数は snapshot の素の値だけを見る。ここで win:id() や app:name() を
    -- 呼ぶと O(n log n) 回の AX 問い合わせになる (デコレート-ソート)。
    for _, g in pairs(map) do
        table.sort(g.wins, function(a, b)
            if a.appName ~= b.appName then return a.appName < b.appName end
            return a.id < b.id
        end)
    end
    return map
end

-- バーに出している窓 (全画面ぶん)。並びはバーと同じ (画面は allScreens の順、その中はアプリ名 → 窓 ID)。
-- F13+R の 2 回目 (Tsuzuri 以外の窓の一覧、init.lua) が「どの窓を数えるか」をバーと揃えるのに使う
function M.windows()
    local map = groupWindowsByScreen()
    local r = {}
    for _, s in ipairs(hs.screen.allScreens()) do
        for _, e in ipairs(map[s:id()] and map[s:id()].wins or {}) do r[#r + 1] = e.win end
    end
    return r
end

-- 1枚のバーを描画
-- wins は snapshotWindow が作った素のテーブルの配列。ここでは AX を一切引かない
-- (引くと refresh 1回の AX 往復が窓数ぶん増え、詰まったアプリの待ち時間が積み上がる)。
-- 表示状態が前回と完全一致なら canvas を触らずに早期return (差分render)。
local function renderBar(bar, wins)
    -- ウィンドウ数に応じてボタン幅を圧縮し、できるだけ全ウィンドウを収める
    -- (Windowsタスクバー風)。幅は MIN_ITEM_W〜ITEM_W にクランプ。
    -- MIN_ITEM_W でも収まらない数のときのみ溢れ、溢れた分はログに出す。
    local n = #wins
    local itemW = ITEM_W
    local clock = measureClock()
    local rightReserve = clock.w + CLOCK_GAP   -- 右端の時計の分
    if n > 0 then
        local avail = bar.w - 2 * ITEM_PAD - rightReserve - (n - 1) * ITEM_GAP
        itemW = math.max(MIN_ITEM_W, math.min(ITEM_W, math.floor(avail / n)))
    end

    -- 表示対象だけ先に確定 (signature と描画ループで共有)
    local visible = {}
    local x0 = ITEM_PAD
    for _, e in ipairs(wins) do
        if x0 + itemW > bar.w - ITEM_PAD - rightReserve then break end
        local title = labelFor(e)
        visible[#visible + 1] = {
            win = e.win,
            id = e.id,
            title = title,
            isMin = e.isMin,
            -- 取得失敗 (起動直後) は nil。後から取得できたら signature が変わり再描画される
            icon = getAppIcon(e.bundle, e.app),
        }
        x0 = x0 + itemW + ITEM_GAP
    end
    local dropped = n - #visible

    -- signature: barサイズ + 各item状態。前回と同じなら描画スキップ
    -- アイコン有無も含める (起動直後 nil→取得成功 への遷移で再描画させる)
    local sigParts = { bar.w }
    for _, v in ipairs(visible) do
        sigParts[#sigParts + 1] = v.id .. ":" .. v.title .. ":" ..
            (v.isMin and "m" or "_") .. (v.icon and "i" or "_")
    end
    local sig = table.concat(sigParts, "|")
    -- lastSig は描画が最後まで通ってから更新する (末尾)。先に更新すると、途中の例外で
    -- 半端に描かれたバーが次回以降「描画済み」としてスキップされ続ける。
    if bar.lastSig == sig then return end

    -- 圧縮しても溢れた分は無言で消さず、変化時のみログに残す (no-silent-cap)
    if dropped > 0 and bar.lastDropped ~= dropped then
        hs.printf("[taskbar] %d window(s) hidden: screen too narrow even at min width", dropped)
    end
    bar.lastDropped = dropped

    local canvas = bar.canvas
    canvas:replaceElements()

    -- 背景
    canvas[1] = {
        type = "rectangle",
        action = "fill",
        fillColor = BG_COLOR,
        frame = { x = 0, y = 0, w = bar.w, h = BAR_H },
    }

    bar.items = {}

    local x = ITEM_PAD
    for _, v in ipairs(visible) do
        local win, isMin, title = v.win, v.isMin, v.title

        local bgColor = isMin and ITEM_BG_MIN or ITEM_BG

        -- アイテム背景
        canvas[#canvas + 1] = {
            type = "rectangle",
            action = "fill",
            fillColor = bgColor,
            roundedRectRadii = { xRadius = 4, yRadius = 4 },
            frame = { x = x, y = 4, w = itemW, h = BAR_H - 8 },
        }

        -- アイコン (visible 確定時に取得済み。signature と整合させ二重取得を避ける)
        if v.icon then
            canvas[#canvas + 1] = {
                type = "image",
                image = v.icon,
                frame = { x = x, y = (BAR_H - ICON_W) / 2, w = ICON_W, h = ICON_W },
            }
        end

        -- タイトル。1行に収まらないものは2行に折り返す (… による省略はしない)。
        -- 「切れていることが分かる」より「読める文字数」を優先する。… は1文字分の幅を
        -- 食うだけで、読めない部分の情報は結局得られないため。
        --
        -- charWrap を使う理由: 日本語には単語境界が無く wordWrap だと英字部分だけが
        -- 手前で折れて1行目の右に余白ができる。文字単位で詰めた方が字数が稼げる。
        -- なお truncateTail は枠を高くしても1行のままなので、折り返しと … は両立しない
        -- (実測確認済み)。
        --
        -- 高さは measureCanvas の実測で切り替える。canvas には垂直センタリングが無く、
        -- 2行分の枠に1行のタイトルを入れると上寄せになってアイコンと揃わないため、
        -- 1行に収まるなら1行分の枠を使い、どちらの場合もバー高の中央へ置く。
        local titleW = math.max(0, itemW - ICON_W - 8)
        local mc = ensureMeasureCanvas()
        local size = mc and titleW > 0 and mc:minimumTextSize(1, title) or nil
        local lineH = (size and size.h) or (FONT_SIZE + 3)
        -- minimumTextSize は約4pt の誤差があるとドキュメントに明記されている。
        -- 1行と誤判定すると charWrap では2行目が枠外に出て無言で消えるので、
        -- 判定はその誤差分だけ折り返し側へ倒しておく。
        local wrapped = (size ~= nil) and (size.w > titleW - 4)
        local titleH = wrapped and (lineH * 2) or lineH
        canvas[#canvas + 1] = {
            type = "text",
            text = title,
            textColor = isMin and TEXT_MIN or TEXT_COLOR,
            textFont = FONT_NAME,
            textSize = FONT_SIZE,
            textLineBreak = "charWrap",
            frame = {
                x = x + ICON_W + 4,
                y = math.floor((BAR_H - titleH) / 2),
                w = titleW,
                h = titleH,
            },
        }

        -- 【× の廃止】以前はここに幅 21px の × を描いてクローズさせていたが、
        -- アプリ切替のクリックで誤って踏む事故が続いたため廃止した。
        -- CLOSE_W が固定なのに itemW は窓数に応じて MIN_ITEM_W まで縮むので、
        -- 窓が増えるほどボタン右端の当たり判定に占める × の割合が上がり
        -- (210px で 10%、下限 60px では約 1/3)、狭いときほど誤爆しやすかった。
        -- ホバー時だけ出す案もあるが、出た瞬間にポインタが載っている位置に描かれる以上
        -- 踏む事故自体は消えないので採らない。クローズはアプリ側の ⌘W / ⌘Q を使う。
        table.insert(bar.items, {
            win = win,
            x1 = x, x2 = x + itemW,
        })

        x = x + itemW + ITEM_GAP
    end

    -- 時計。要素番号を覚えておき、毎秒の書き換えはそこだけ触る (renderBar は走らせない)
    canvas[#canvas + 1] = {
        id = "clock",
        type = "text",
        text = clockText(hs.timer.secondsSinceEpoch()),
        textColor = TEXT_COLOR,
        textFont = FONT_NAME,
        textSize = FONT_SIZE,
        textAlignment = "right",
        frame = {
            x = bar.w - ITEM_PAD - clock.w,
            y = math.floor((BAR_H - clock.h) / 2),
            w = clock.w,
            h = clock.h,
        },
    }
    bar.clockIdx = #canvas
    bar.lastSig = sig
end

-- 折り返した時の行数の見積もり。minimumTextSize は1行に並べた時の大きさしか返さないので、
-- 段落ごとの幅を枠の幅で割る。charWrap は行末で1文字分余ることがあるので、枠を1文字分狭く見て、
-- 測定の誤差 (約4pt) も足す。多めに見積もると小窓の下が少し空くだけで、少なく見積もると
-- 最後の行が切れて読めなくなるので、多め側に倒す。
local function wrappedLines(text, width, f)
    if text == "" then return 0 end
    local mc = ensureMeasureCanvas()
    local usable = math.max(1, width - f.size)
    local n = 0
    -- 描画側は CR・CRLF・U+2028/2029/0085 でも改行するので、見積もりでも同じ所で段落を切る (表示する文字は変えない)
    text = text:gsub("\r\n", "\n"):gsub("[\r]", "\n")
        :gsub("\226\128\168", "\n"):gsub("\226\128\169", "\n"):gsub("\194\133", "\n")
    for para in (text .. "\n"):gmatch("(.-)\n") do
        local size = mc and mc:minimumTextSize(f.idx, para == "" and " " or para)
        local w = size and size.w or (#para * f.size)
        n = n + math.max(1, math.ceil((w + 4) / usable))
    end
    return n
end

-- 字体ごとの1行の高さ (1回だけ測る)
local lineHeights = {}
local function lineHeight(f)
    if not lineHeights[f] then
        local mc = ensureMeasureCanvas()
        local size = mc and mc:minimumTextSize(f.idx, "あ")
        lineHeights[f] = size and math.ceil(size.h) or (f.size + 4)
    end
    return lineHeights[f]
end

local function deleteToasts(bar)
    if bar.toastCanvas then bar.toastCanvas:delete(); bar.toastCanvas = nil end
    bar.toasts = {}
    bar.toastSig = nil
end

local dismissNotice, clearNotices   -- 小窓のクリックから呼ぶ (下で定義)

-- 小窓の canvas の中の (x, y) にある物: 小窓と、その中の場所 (ボタンの番号 / "x" / "body")。無ければ nil
local function toastHit(bar, x, y)
    for _, t in ipairs(bar.toasts or {}) do
        if y >= t.y1 and y <= t.y2 then
            for k, b in ipairs(t.buttons) do
                if x >= b.x and x <= b.x + b.w and y >= b.y and y <= b.y + b.h then return t, k end
            end
            return t, (x >= TOAST_W - TOAST_X_HIT and y < t.y1 + TOAST_X_HIT) and "x" or "body"
        end
    end
end

-- 押した場所を覚え、離した時も同じ小窓の同じ場所なら実行する。押した時に消すと、離す方がその下の窓に届いて
-- その窓が前に出ることがある (winlist.lua の onMouse と同じ)。押している間に小窓が動いた時も何もしない
local function onToastMouse(bar, msg, x, y)
    if msg == "mouseDown" then
        bar.toastPressed = nil
        -- 左右の別は離した時には分からないので、ここで見る
        if hs.eventtap.checkMouseButtons().right then bar.toastPressed = { right = true }; return end
        local t, part = toastHit(bar, x, y)
        if not t then return end
        if type(part) == "number" and hs.timer.secondsSinceEpoch() - t.since < TOAST_BTN_GUARD then return end
        bar.toastPressed = { seq = t.seq, part = part }
    elseif msg == "mouseUp" then
        local p = bar.toastPressed
        bar.toastPressed = nil
        if not p then return end
        if p.right then clearNotices(); return end
        local t, part = toastHit(bar, x, y)
        if not t or t.seq ~= p.seq or part ~= p.part then return end
        dismissNotice(t.seq, part ~= "body", type(part) == "number" and part or nil)
    end
end

-- 1画面分の小窓を描く。小窓をまとめて1枚の canvas に載せ、その canvas は積んだ高さぶんだけにする
-- (余白まで覆うと、その下の窓がクリックできなくなるため)。
local function renderToasts(bar)
    local sigParts = { bar.x, bar.y, bar.w, bar.topY }
    for _, n in ipairs(notices) do sigParts[#sigParts + 1] = n.seq end
    local sig = table.concat(sigParts, "|")
    if bar.toastSig == sig then return end

    if #notices == 0 then deleteToasts(bar); bar.toastSig = sig; return end

    local F = TOAST_FONTS
    local metaH, titleH, bodyH = lineHeight(F.meta), lineHeight(F.title), lineHeight(F.body)
    local textW = TOAST_W - 2 * TOAST_PAD_X
    local avail = bar.y - TOAST_GAP - bar.topY   -- タスクバーの上から画面の上端まで

    -- 新しい物から順に、収まるだけ下から積む
    local cards, total = {}, 0
    for i = #notices, 1, -1 do
        local n = notices[i]
        local titleLines = wrappedLines(n.title, textW, F.title)
        local bodyLines = math.min(wrappedLines(n.text, textW, F.body), TOAST_BODY_MAX_LINES)
        local h = TOAST_PAD_Y + metaH + TOAST_HEAD_GAP + titleH * titleLines + bodyH * bodyLines + TOAST_PAD_Y
        if n.actions then h = h + TOAST_BTN_GAP + TOAST_BTN_H end
        local need = total + h + (#cards > 0 and TOAST_GAP or 0)
        if need > avail then break end
        cards[#cards + 1] = { n = n, h = h, titleLines = titleLines, bodyLines = bodyLines }
        total = need
    end
    if #cards == 0 then deleteToasts(bar); bar.toastSig = sig; return end

    local frame = {
        x = bar.x + bar.w - TOAST_MARGIN - TOAST_W,
        y = bar.y - TOAST_GAP - total,
        w = TOAST_W,
        h = total,
    }
    local c = bar.toastCanvas
    if not c then
        c = hs.canvas.new(frame)
        c:level(hs.canvas.windowLevels.dock - 1)
        c:behavior({ "canJoinAllSpaces", "stationary" })
        c:clickActivating(false)
        c:mouseCallback(function(_, msg, _, x, y)
            local ok, err = pcall(onToastMouse, bar, msg, x, y)
            if not ok then hs.printf("[taskbar] toast click failed: %s", err) end
        end)
        c:canvasMouseEvents(true, true, false, false)
        bar.toastCanvas = c
    else
        c:frame(frame)
    end

    c:replaceElements()
    local before = {}   -- 前に描いた時の、小窓ごとの画面上の位置と、そこに来た時刻
    for _, t in ipairs(bar.toasts or {}) do before[t.seq] = t end
    local now = hs.timer.secondsSinceEpoch()
    bar.toasts = {}
    -- canvas の中の y は上が 0。一番新しい物 (cards[1]) を一番下に置く
    local function text(str, color, f, frame, align)
        c[#c + 1] = {
            id = "toast",
            type = "text",
            text = str,
            textColor = color,
            textFont = f.font,
            textSize = f.size,
            textLineBreak = "charWrap",
            textAlignment = align or "left",
            frame = frame,
        }
    end
    local y = total
    for i, card in ipairs(cards) do
        if i > 1 then y = y - TOAST_GAP end
        y = y - card.h
        local n = card.n
        c[#c + 1] = {
            id = "toast",
            type = "rectangle",
            action = "strokeAndFill",
            fillColor = TOAST_BG,
            strokeColor = TOAST_EDGE,
            strokeWidth = 1,
            roundedRectRadii = { xRadius = TOAST_RADIUS, yRadius = TOAST_RADIUS },
            frame = { x = 0.5, y = y + 0.5, w = TOAST_W - 1, h = card.h - 1 },   -- 縁が切れないよう半画素内へ
        }
        local x, ty = TOAST_PAD_X, y + TOAST_PAD_Y
        text(NOTICE_KIND[n.kind] or n.kind, TOAST_META, F.meta, { x = x, y = ty, w = textW, h = metaH })
        text(n.at, TOAST_META, F.meta, { x = x, y = ty, w = textW - TOAST_X_SIZE - 8, h = metaH }, "right")
        -- × は線 2 本で描く (字だと字体で太さと位置がぶれる)。時刻の行の右端、行の高さの真ん中
        local x1, y1 = TOAST_W - TOAST_PAD_X - TOAST_X_SIZE, ty + (metaH - TOAST_X_SIZE) / 2
        local x2, y2 = x1 + TOAST_X_SIZE, y1 + TOAST_X_SIZE
        for _, seg in ipairs({ { { x = x1, y = y1 }, { x = x2, y = y2 } }, { { x = x1, y = y2 }, { x = x2, y = y1 } } }) do
            c[#c + 1] = { id = "toast", type = "segments", action = "stroke", coordinates = seg,
                          strokeColor = TOAST_META, strokeWidth = 1.5 }
        end
        ty = ty + metaH + TOAST_HEAD_GAP
        text(n.title, TOAST_TITLE, F.title, { x = x, y = ty, w = textW, h = titleH * card.titleLines })
        ty = ty + titleH * card.titleLines
        if card.bodyLines > 0 then
            text(n.text, TOAST_TEXT, F.body, { x = x, y = ty, w = textW, h = bodyH * card.bodyLines })
        end
        -- ボタンは小窓の下端に、幅を等分して横に並べる。字は上下の真ん中に置く (canvas の字は上寄せしかない)
        local buttons = {}
        if n.actions then
            local k = #n.actions
            local bw = (textW - TOAST_BTN_GAP * (k - 1)) / k
            local by = y + card.h - TOAST_PAD_Y - TOAST_BTN_H
            for i, a in ipairs(n.actions) do
                local b = { x = x + (bw + TOAST_BTN_GAP) * (i - 1), y = by, w = bw, h = TOAST_BTN_H }
                c[#c + 1] = { id = "toastButton", type = "rectangle", action = "fill", fillColor = TOAST_BTN_BG,
                              roundedRectRadii = { xRadius = 6, yRadius = 6 }, frame = b }
                text(a.title, TOAST_TITLE, F.body,
                     { x = b.x, y = by + math.floor((TOAST_BTN_H - bodyH) / 2), w = bw, h = bodyH }, "center")
                buttons[i] = b
            end
        end
        local old, top = before[n.seq], frame.y + y
        bar.toasts[#bar.toasts + 1] = { seq = n.seq, y1 = y, y2 = y + card.h, buttons = buttons,
                                        top = top, since = old and old.top == top and old.since or now }
    end
    c:show()
    bar.toastSig = sig
end

local function renderAllToasts()
    for _, bar in pairs(bars) do renderToasts(bar) end
end

-- n = { kind = "schedule|mail|mattermost|claude", title = 文字列, text = 文字列, onClick = 関数 (無くてもよい),
--       actions = { { title = 文字列, fn = 関数 }, ... } (無くてもよい。1〜2 個) }
-- onClick は小窓を左クリックした時に、小窓を消す前に呼ぶ (×・ボタン・右クリックの全消しでは呼ばない)。
-- ボタンを押したら、onClick の代わりにそのボタンの fn を 1 回呼んで小窓を消す
function M.pushNotice(n)
    noticeSeq = noticeSeq + 1
    notices[#notices + 1] = {
        seq = noticeSeq, kind = n.kind, title = n.title, text = n.text, onClick = n.onClick, actions = n.actions,
        at = os.date("%H:%M", math.floor(hs.timer.secondsSinceEpoch())),   -- 届いた時刻
    }
    if #notices > NOTICE_MAX then
        table.remove(notices, 1)
        hs.printf("[taskbar] more than %d notices; dropped the oldest", NOTICE_MAX)
    end
    renderAllToasts()
end

-- quiet が真 (× を押した) なら onClick を呼ばずに消すだけ。action (ボタンの番号) があれば、そのボタンの fn を呼ぶ
dismissNotice = function(seq, quiet, action)
    for i, n in ipairs(notices) do
        if n.seq == seq then
            table.remove(notices, i)
            local fn = action and n.actions[action].fn or (not quiet and n.onClick)
            if fn then
                local ok, err = pcall(fn)
                if not ok then hs.printf("[taskbar] notice click failed: %s", err) end
            end
            break
        end
    end
    renderAllToasts()
end

clearNotices = function()
    notices = {}
    renderAllToasts()
end

local function tickClock()
    local now = hs.timer.secondsSinceEpoch()
    -- 次の予約を先にする。描画の途中でエラーになっても時計が止まらない
    clockTimer = hs.timer.doAfter(1 - now % 1 + 0.01, tickClock)
    local text = clockText(now)
    for _, bar in pairs(bars) do
        if bar.clockIdx then bar.canvas[bar.clockIdx].text = text end
    end
end

local function stopClock()
    if clockTimer then clockTimer:stop(); clockTimer = nil end
end

local function startClock()
    stopClock()
    tickClock()
end

-- バーを必要なら作成、不要なら破棄、全部renderする
refresh = function()
    local grouped = groupWindowsByScreen()

    -- 全ディスプレイに対してバーを出す (ウィンドウが無くても空バーを表示)
    local liveScreens = {}
    for _, screen in ipairs(hs.screen.allScreens()) do
        local id = screen:id()
        liveScreens[id] = true
        if not grouped[id] then
            grouped[id] = { screen = screen, wins = {} }
        end
    end

    -- 物理的に外れたディスプレイのバーだけ破棄
    for id, bar in pairs(bars) do
        if not liveScreens[id] then
            bar.canvas:delete()
            deleteToasts(bar)
            bars[id] = nil
        end
    end

    -- ディスプレイごとに描画
    for id, g in pairs(grouped) do
        local screen = g.screen
        local full = screen:fullFrame()
        local vis = screen:frame()
        -- full と vis の差から Dock 領域を避けてバーを置く。
        -- 下端差(=下配置Dock)の上にバーを乗せ、左右の差(=左右配置Dock)分は
        -- バーの x/幅を visibleFrame に合わせて重ならないようにする。
        -- (下配置Dock時は vis.x==full.x / vis.w==full.w なので従来と同じ全幅)
        local dockBottom = (full.y + full.h) - (vis.y + vis.h)
        local barX = vis.x
        local barY = full.y + full.h - dockBottom - BAR_H
        local barW = vis.w

        local bar = bars[id]
        if not bar then
            local canvas = hs.canvas.new({ x = barX, y = barY - CURSOR_PAD, w = barW, h = BAR_H + CURSOR_PAD })
            canvas:level(hs.canvas.windowLevels.dock - 1)
            canvas:behavior({ "canJoinAllSpaces", "stationary" })
            canvas:clickActivating(false)
            -- 中身を CURSOR_PAD 下げ、広げた窓内で元位置に描く (↕縁逃がし)
            canvas:transformation(hs.canvas.matrix.translate(0, CURSOR_PAD))
            canvas:mouseCallback(function(_, msg, _, x, y)
                if msg ~= "mouseDown" then return end
                -- 可視バー上端の透明帯(y < CURSOR_PAD ↕逃がし用)へのクリックは無視。
                -- でないと最大化アプリのシークバー等を触った時に誤ってアプリ切替してしまう。
                if y < CURSOR_PAD then return end
                -- ターゲットアプリ終了直後の AX 例外などで callback 全体が死ぬのを防ぐ
                local ok, err = pcall(function()
                    local b = bars[id]
                    if not b then return end
                    for _, item in ipairs(b.items) do
                        if x >= item.x1 and x <= item.x2 then
                            local win = item.win
                            if not win then return end
                            local app = win:application()
                            -- 前回 render 以降に閉じられたウィンドウ: 無言で失敗させず
                            -- バーを更新して古い行を消す
                            if not app then scheduleRefresh(); return end
                            local isHidden = app:isHidden()
                            -- トグル廃止: 常に「最前面 + フォーカス」だけにする。
                            -- (最小化するとタスクバーから消えるアプリが多く、最小化での
                            --  管理が現実的でないため。最小化/hide 中ならまず復元する)
                            if isHidden then app:unhide() end
                            if win:isMinimized() then win:unminimize() end
                            win:focus()
                            win:raise()
                            return
                        end
                    end
                    -- どのアイテムにも当たらなかった = 空き領域。
                    -- 右クリック → Mission Control をトグル (F13+R と同じ。キー送出なしの hs.spaces のAPI)。
                    -- canvas はボタンを区別せず全部 mouseDown で来るので、押されているボタンを見て分ける
                    if hs.eventtap.checkMouseButtons().right then
                        hs.spaces.toggleMissionControl()
                        return
                    end
                    -- 同じバー上で DBLCLICK_SEC 以内に2回目 → 「デスクトップを表示」をトグル。
                    -- 最小化と違いウィンドウは非最小化のまま画面外へ退避するだけなので、
                    -- allWindows() に残りタスクバーから消えない (要望: 最小化せずデスクトップ表示)。
                    -- キー送出(F11)は単一CGEventSource死の影響を受けるため使わず、
                    -- hs.spaces のAPI(キー送出なし)で開閉する。
                    local now = hs.timer.secondsSinceEpoch()
                    if lastEmptyClick.id == id and (now - lastEmptyClick.at) < DBLCLICK_SEC then
                        lastEmptyClick.at = 0  -- 連続トリガ防止 (3クリック目で再発火しない)
                        hs.spaces.toggleShowDesktop()
                    else
                        lastEmptyClick.id = id
                        lastEmptyClick.at = now
                    end
                end)
                if not ok then hs.printf("[taskbar] click failed: %s", err) end
            end)
            canvas:canvasMouseEvents(true, true, false, false)
            canvas:show()
            bar = { canvas = canvas, w = barW, items = {} }
            bars[id] = bar
        else
            -- ディスプレイ解像度・位置が変わった場合に追従
            -- 変化時だけに絞らず毎回呼ぶ: macOS 側でバーがずれても (スリープ復帰等)
            -- 次の refresh で必ず元の位置へ戻す自己修復を兼ねるため。AX を経由しないので安い。
            bar.canvas:frame({ x = barX, y = barY - CURSOR_PAD, w = barW, h = BAR_H + CURSOR_PAD })
            bar.w = barW
        end

        -- 小窓の置き場所 (画面座標)。x/y はタスクバーの見えている部分の左上、topY は画面の使える上端
        bar.x, bar.y, bar.topY = barX, barY, vis.y
        renderBar(bar, g.wins)
        renderToasts(bar)
    end

    -- 完走した時だけ更新する (途中で AX 例外等が出たら進めない = 監視側が検知する)
    lastRefreshAt = hs.timer.secondsSinceEpoch()
end

function M.start()
    if windowFilter then return end

    -- 起動時点のスクリーン構成を覚えておく (screen.watcher の誤発火フィルタ用)
    lastScreenSig = currentScreenSig()

    windowFilter = hs.window.filter.new(nil)
    -- すべてのイベントは scheduleRefresh 経由で 200ms にまとめる
    -- windowMoved は購読しない (タスクバーは位置を表示しないので不要)。
    -- windowFocused / windowUnfocused も購読しない: バーはフォーカスを表示しない
    -- (並びも固定) ので描画結果が変わらず、フォーカスのたびに AX 列挙だけが走っていた。
    -- ディスプレイ間移動は 8秒 poll で拾う。
    windowFilter:subscribe({
        hs.window.filter.windowCreated,
        hs.window.filter.windowDestroyed,
        hs.window.filter.windowMinimized,
        hs.window.filter.windowUnminimized,
        hs.window.filter.windowTitleChanged,
    }, scheduleRefresh)

    -- filter が取りこぼす環境(Adobe / Parallels)向けの軽い変化検知 + 保険ポーリング
    startPoll()
    startClock()

    -- ディスプレイ構成変更で全部作り直し
    -- Tahoe は Stage Manager/sleep復帰/カラープロファイル変更で誤発火しやすいので
    -- スクリーンID集合に変化があったときだけ canvas を再生成する
    M._screenWatcher = hs.screen.watcher.new(function()
        local sig = currentScreenSig()
        if sig ~= lastScreenSig then
            lastScreenSig = sig
            for id, bar in pairs(bars) do
                bar.canvas:delete()
                deleteToasts(bar)
                bars[id] = nil
            end
        end
        scheduleRefresh()
    end):start()

    -- app:hide() / unhide は windowFilter の通常イベントで拾えないので
    -- application.watcher で hidden/unhidden を捉えて再描画
    M._appWatcher = hs.application.watcher.new(function(_, eventType, _)
        if eventType == hs.application.watcher.hidden
            or eventType == hs.application.watcher.unhidden then
            scheduleRefresh()
        end
    end):start()

    -- ディスプレイスリープ中はポーリングを止める (寝てる画面への描画でAppKitエラー)
    -- window/app イベント由来の更新は止めない: 起床イベントを取りこぼしても
    -- イベント駆動の更新で動き続けられるようにするため (全部止めると復旧手段が無くなる)。
    -- systemDidWake も起床扱いにする: screensDidWake を取りこぼすとポーリングが止まったままになり、
    -- しかもスリープ中の印が残って watchdog も見送ってしまうので。
    M._caffeinateWatcher = hs.caffeinate.watcher.new(function(eventType)
        if eventType == hs.caffeinate.watcher.screensDidSleep then
            displayAsleep = true
            stopPoll()
            stopClock()   -- 寝ている画面へ毎秒描かない (ポーリングと同じ理由)
        elseif eventType == hs.caffeinate.watcher.screensDidWake
            or eventType == hs.caffeinate.watcher.systemDidWake then
            displayAsleep = false
            startPoll()
            startClock()
            scheduleRefresh()
        end
    end):start()

    -- 直接 refresh() を呼ばずタイマー経由にする。ここで例外が出ると init.lua の読み込みが
    -- 止まり、後ろで登録するホットキー類が全部無言で効かなくなるため。タイマー内の例外は
    -- その回だけで止まり、init.lua の監視 (更新が途絶えたら作り直す) が拾う
    scheduleRefresh()
end

-- 外から再描画を頼む口 (init.lua の moveToDisplay が窓を別ディスプレイへ動かした後に呼ぶ)。
-- ディスプレイ間移動は windowFilter にも軽い検知にも見えず、これが無いと 8 秒 poll 待ちになる。
-- Hammerspoon には CGWindowList の座標を返す Lua 関数が無い (_orderedwinids は ID のみ) ので、
-- 座標の変化を自前で見張る代わりに、動かした側が知らせる。
function M.requestRefresh()
    scheduleRefresh()
end

function M.stop()
    stopPoll()
    stopClock()
    if refreshDebounce then refreshDebounce:stop(); refreshDebounce = nil end
    if windowFilter then windowFilter:unsubscribeAll(); windowFilter = nil end
    if M._screenWatcher then M._screenWatcher:stop(); M._screenWatcher = nil end
    if M._appWatcher then M._appWatcher:stop(); M._appWatcher = nil end
    if M._caffeinateWatcher then M._caffeinateWatcher:stop(); M._caffeinateWatcher = nil end
    for id, bar in pairs(bars) do
        bar.canvas:delete()
        deleteToasts(bar)
        bars[id] = nil
    end
    if measureCanvas then measureCanvas:delete(); measureCanvas = nil end
end

return M
