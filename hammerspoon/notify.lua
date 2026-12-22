-- Tsuzuri (Parallels の Windows で動くアプリ) からの通知を受け取り、自作タスクバーの上に小窓で積む。
--
-- 受け口は HTTP。Mac の今の主な IPv4 アドレス (既定の経路がある口。普通は Wi-Fi) だけで待ち受ける。
-- Windows からは Parallels の中継 (NAT) 越しにこのアドレスへ届く。LAN のほかの機器からも見えるので、
-- 守りは合言葉 (hs.httpserver は相手のアドレスを教えてくれず、Mac 自身からの接続だけに絞れない)。
-- 以前は Parallels の共有ネットワークの Mac 側 (10.211.55.2) で待っていたが、Mac がそのアドレスを持つと
-- iPhone の電話の着信が Mac で鳴らない (着信時の iPhone との直結の確認が共有ネットワークへ流れて失敗する) ので、
-- Parallels の「Mac をこのネットワークに接続」を外して運用する。そのアドレスは Mac に無い。
--   POST /notify
--   X-Zero-Reach-Token: 合言葉 / X-Zero-Reach-Version: 1
--   中身: {"id":"…","kind":"schedule|mail|mattermost|claude","title":"…","text":"…",
--          "actions":[{"id":"allow","title":"許可（今回だけ）"},{"id":"deny","title":"拒否"}]}
--         (知らない項目は読み飛ばす。actions は無くてよい。形が違う actions は捨ててボタン無しで出す: parseActions)
--   答え: 200 "ok" / 401 合言葉違い / 409 版違い / 400 中身の誤り / 404 それ以外の行き先
--
-- 小窓を押したら Tsuzuri の窓を前に出し、つなぎっぱなしの WebSocket で Tsuzuri に知らせる。
-- 小窓のボタンを押したら、窓は前に出さずに知らせ、Tsuzuri の ack を待つ。
--   GET /events?token=合言葉 (WebSocket、テキストのフレーム。行き先の文字列が完全に一致した時だけつながる。
--   合言葉違いや版違いは 404。hs.httpserver はつなぐ時の頭を見せてくれないので、合言葉は行き先に入れる)
--   こちら → Tsuzuri: {"type":"click","id":"…"} (押された通知の id。id が無い・形が違う通知は送らない)
--                     {"type":"action","id":"…","action":"allow"} (押されたボタン。通知 1 件につき 1 回)
--                     {"type":"ping"} を PING_SEC ごと
--   Tsuzuri → こちら: {"type":"ack","id":"…"} (action を受け取った印。ACK_SEC のうちに来なければ
--                     「Tsuzuri に届かなかった」の小窓を出す)。ほかは読み捨てて、答えは空のフレーム
-- hs.httpserver の作りによる制約: 知らせが届くのは最後につないだ 1 本だけ。相手から Ping / Pong / Close の
-- フレームが来ると何も返さずに線を切る (Tsuzuri は自分から Ping を出さない設定にしてある)。
--
-- 待ち受けている間だけ LINK にポート・合言葉・アドレスを書く。Tsuzuri は Parallels の
-- 共有フォルダ越し (\\Mac\Home\...) にそれを読んでつなぐ。ファイルが無い・つながらない時は
-- Tsuzuri が Windows の側に出すので、こちらが止まっていても通知は消えない。
-- 合言葉は Hammerspoon の起動ごとに作り直す。フォルダは利用者だけが入れる権限にする。
--
-- アドレスは場所や回線で変わり、ネットワークが無ければ存在しない。CHECK_SEC ごとに見て、現れたら待ち受けを始め、
-- 変わったら張り直し、消えたら止めて LINK も消す。ポートは毎回 OS に選ばせる (固定にすると他と取り合いになり得る)。
--
-- 通知の題と本文 (メールの差出人・件名、チャットの文) はログにもファイルにも書かない。
-- ログに出すのは待ち受けの開始・停止と、断った時の番号だけ。

local M = {}

local DIR       = os.getenv("HOME") .. "/Library/Application Support/ZeroReachNotify"
local LINK      = DIR .. "/link.txt"
local MAGIC     = "zero-reach-notify http 1"
local CHECK_SEC = 10
local MAX_BODY  = 16 * 1024
local SOUND     = "Glass"
local KINDS     = { schedule = true, mail = true, mattermost = true, claude = true }   -- claude: AI ターミナルの許可待ち
local PING_SEC  = 20
local WINAPP    = "^com%.parallels%.winapp%."   -- コヒーレンスの Windows アプリ (bundleID は exe パスの MD5)
local ACK_SEC   = 3    -- ボタンの知らせを送ってから、Tsuzuri の ack を待つ秒数
local ACTION_TITLE_MAX = 10   -- ボタンの字の上限 (小窓に 2 つ並べて収まる長さ)

local server, address, checkTimer, pingTimer, token, onNotice   -- address: 今待ち受けているアドレス
local pending = {}   -- 通知の id → ack 待ちのタイマー

local function newToken()
    local f = assert(io.open("/dev/urandom", "rb"))
    local bytes = f:read(16)
    f:close()
    return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

-- HTTP の頭の名前は大文字小文字を区別しない
local function header(headers, name)
    name = name:lower()
    for k, v in pairs(headers or {}) do
        if type(k) == "string" and k:lower() == name then return v end
    end
end

-- Tsuzuri の窓 (コヒーレンスの Windows アプリで、題が "Tsuzuri" で終わる物) を前に出す。無ければ何もしない
local function raiseTsuzuri()
    for _, app in ipairs(hs.application.runningApplications()) do
        if (app:bundleID() or ""):find(WINAPP) then
            for _, win in ipairs(app:allWindows()) do
                -- コヒーレンスの窓は題の末尾に空白や NUL が付く
                if (win:title() or ""):gsub("[%s%c]+$", ""):sub(-7) == "Tsuzuri" then
                    if app:isHidden() then app:unhide() end
                    if win:isMinimized() then win:unminimize() end
                    win:focus()
                    win:raise()
                    return
                end
            end
        end
    end
end

local function clicked(id)
    raiseTsuzuri()
    -- id は 32 桁の英数字だと確かめてあるので、そのまま埋めてよい
    if id and server then server:send(string.format('{"type":"click","id":"%s"}', id)) end
end

-- ボタンの一覧を確かめる。1〜2 個で、id は英小文字 1〜16 字・重複なし、title は 1〜ACTION_TITLE_MAX 字。
-- どこか 1 つでも違えば、ボタン全部を捨てる (通知はボタン無しで出す)。通知の id が無ければ返す先が無いので捨てる
local function parseActions(a, id)
    if not id or type(a) ~= "table" then return nil end
    local count = 0
    for k in pairs(a) do
        if math.type(k) ~= "integer" then return nil end   -- 物 ({...}) は配列でない
        count = count + 1
    end
    if count < 1 or count > 2 or count ~= #a then return nil end
    local r, seen = {}, {}
    for i, x in ipairs(a) do
        if type(x) ~= "table" or type(x.id) ~= "string" or not x.id:match("^[a-z]+$") or #x.id > 16
            or seen[x.id] or type(x.title) ~= "string" then
            return nil
        end
        local len = utf8.len(x.title)
        if not len or len < 1 or len > ACTION_TITLE_MAX then return nil end
        seen[x.id] = true
        r[i] = { id = x.id, title = x.title }
    end
    return r
end

-- ボタンが押された。Tsuzuri に 1 回だけ送り、ACK_SEC のうちに ack が来なければ「届かなかった」を出す。
-- つながっているかは hs.httpserver から分からない (切れていても send は黙って捨てる) ので、ack で確かめる。
-- ためて後で送ることはしない (古い許可に答えないため)
local function acted(id, action)
    if server then server:send(string.format('{"type":"action","id":"%s","action":"%s"}', id, action)) end
    if pending[id] then pending[id]:stop() end
    pending[id] = hs.timer.doAfter(ACK_SEC, function()
        pending[id] = nil
        hs.printf("[notify] no ack for an action")
        onNotice({ kind = "claude", title = "Tsuzuri に届かなかった",
                   text = "許可には答えていません。Tsuzuri で会話を開いて答えてください。", onClick = raiseTsuzuri })
    end)
end

-- Tsuzuri → こちら: {"type":"ack","id":"…"} だけ読む。ほかは読み捨てる。答えは空 (hs.httpserver は 1 通ごとに答えを返す作り)
local function received(msg)
    local ok, m = pcall(hs.json.decode, msg or "")
    if ok and type(m) == "table" and m.type == "ack" and type(m.id) == "string" and pending[m.id] then
        pending[m.id]:stop()
        pending[m.id] = nil
    end
    return ""
end

-- 1 件の頼みをさばく。答えの中身と番号を返す (検査から直接呼べるよう外に出す)
function M.handle(method, path, headers, body)
    if method ~= "POST" or path ~= "/notify" then return "not found", 404 end
    if not token or header(headers, "X-Zero-Reach-Token") ~= token then return "bad token", 401 end
    if header(headers, "X-Zero-Reach-Version") ~= "1" then return "bad version", 409 end
    local ok, n = pcall(hs.json.decode, body or "")
    if not ok or type(n) ~= "table" or not KINDS[n.kind]
        or type(n.title) ~= "string" or type(n.text) ~= "string" then
        return "bad body", 400
    end
    local id = type(n.id) == "string" and #n.id == 32 and n.id:match("^%w+$") and n.id or nil
    local notice = { kind = n.kind, title = n.title, text = n.text, onClick = function() clicked(id) end }
    local actions = parseActions(n.actions, id)
    if actions then
        notice.actions = {}
        for i, a in ipairs(actions) do
            notice.actions[i] = { title = a.title, fn = function() acted(id, a.id) end }
        end
    end
    onNotice(notice)
    local sound = hs.sound.getByName(SOUND)
    if sound then sound:play() end
    return "ok", 200
end

local function writeLink(port)
    os.execute(string.format('/bin/mkdir -p "%s" && /bin/chmod 700 "%s"', DIR, DIR))
    local tmp = LINK .. ".tmp"
    local f = io.open(tmp, "w")
    if not f then hs.printf("[notify] cannot write %s", LINK); return end
    f:write(MAGIC, "\n", port, "\n", token, "\n", address, "\n")
    f:close()
    os.rename(tmp, LINK)   -- 書きかけを読まれないよう、書き終えてから差し替える
end

-- Mac の今の主な IPv4 アドレス。ネットワークが無ければ nil
local function currentAddress()
    local name = hs.network.primaryInterfaces()
    if not name then return nil end
    local v4 = (hs.network.interfaceDetails(name) or {}).IPv4
    return v4 and v4.Addresses and v4.Addresses[1] or nil
end

local function stopServer()
    if server then server:stop(); server = nil end
    address = nil
    os.remove(LINK)
end

local function check()
    local now = currentAddress()
    if server and now ~= address then
        stopServer()
        hs.printf("[notify] address changed or gone; stopped listening")
    end
    if not now or server then return end
    local s = hs.httpserver.new(false, false)
    s:setInterface(now)
    s:maxBodySize(MAX_BODY)
    s:setCallback(function(method, path, headers, body)
        local ok, text, code = pcall(M.handle, method, path, headers, body)
        if not ok then
            hs.printf("[notify] handler failed")   -- エラー文に本文が混ざり得るので中身は出さない
            return "error", 500, {}
        end
        if code ~= 200 then hs.printf("[notify] rejected %d", code) end
        return text, code, {}
    end)
    s:websocket("/events?token=" .. token, received)
    s:start()
    local port = s:getPort()
    if not port or port == 0 then
        hs.printf("[notify] failed to listen on %s", now)
        s:stop()
        return
    end
    server, address = s, now
    writeLink(port)
    hs.printf("[notify] listening on %s:%d", now, port)
end

-- fn は受け取った通知 { kind, title, text, onClick } を渡される。onClick は小窓が押された時に呼んでもらう
function M.start(fn)
    if checkTimer then return end
    onNotice = fn
    token = newToken()
    checkTimer = hs.timer.doEvery(CHECK_SEC, check)
    pingTimer = hs.timer.doEvery(PING_SEC, function()
        if server then server:send('{"type":"ping"}') end
    end)
    -- 最初の 1 回の例外を init.lua へ漏らさない (漏れると後ろのホットキー等が登録されない)。
    -- 失敗しても見回りのタイマーは先に作ってあるので、次の見回りでやり直す
    local ok, err = pcall(check)
    if not ok then hs.printf("[notify] first check failed; retrying: %s", err) end
end

function M.stop()
    if checkTimer then checkTimer:stop(); checkTimer = nil end
    if pingTimer then pingTimer:stop(); pingTimer = nil end
    for id, t in pairs(pending) do t:stop(); pending[id] = nil end
    stopServer()
end

return M
