-- taskbar.lua を Hammerspoon の外 (素の lua5.4) で動かすための偽 hs。
--
-- 本物の代わりに、検査が手で動かせる「世界」を持つ:
--   時計 (advance で進めると期限の来たタイマーが順に発火する)、ディスプレイ、
--   ウィンドウとアプリ、canvas (描画要素をそのまま溜める)、各 watcher の発火口。
-- 真似るのは taskbar.lua が使う機能だけ。知らない関数を呼ばれたら nil 呼び出しで落ちる
-- (黙って通すより、使う機能が増えたことに気付ける方がよい)。
--
-- 本物との差で前提にしていること:
--   * minimumTextSize は文字数から幅を出す (ASCII 7px / それ以外 12px、高さ 15px)。
--     折り返しの「判定」だけを検査するためで、実際のフォント幅は再現しない。
--   * mouseCallback の y はウィンドウ座標 (transformation 前) で渡す。
--   * hs.window.allWindows() は世界に登録した順 (= 重なり順のつもり) で返す。
local F = {}
local world

local function copy(t)
    local r = {}
    for k, v in pairs(t) do r[k] = v end
    return r
end

local function utf8len(s)
    local n = 0
    for _ in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do n = n + 1 end
    return n
end

local function raise(spec, method)
    local fail = spec.fail and spec.fail[method]
    if fail then error(fail, 2) end
end

-- world.fail[name] が真なら例外にする。数なら残り回数として 1 減らし、0 になったら通す
local function failing(name)
    local f = world.fail[name]
    if not f then return end
    if type(f) == "number" then
        if f <= 0 then return end
        world.fail[name] = f - 1
    end
    error("fake failure: " .. name, 3)
end
F.failing = failing

------------------------------------------------------------------------
-- 世界
------------------------------------------------------------------------
function F.reset()
    world = {
        now = 1000,
        timers = {}, timerSeq = 0,
        screens = {},            -- id -> screen
        screenOrder = {},        -- id の並び (allScreens の順)
        windows = {},            -- 重なり順 (先頭が最前面)
        canvases = {},           -- 生成順。delete されたものは _deleted = true
        logs = {},
        actions = {},            -- 窓やアプリへの操作の記録 { "focus", id } など
        icons = {},              -- bundleID -> 画像トークン (imageFromAppBundle の答え)
        appPaths = {},           -- bundleID -> パス (pathForBundleID の答え。無ければ "")
        mouse = { left = true, right = false },
        spaces = { missionControl = 0, showDesktop = 0 },
        windowFilter = nil, screenWatcher = nil, appWatcher = nil, caffeinateWatcher = nil,
        allWindowsCalls = 0,
        -- ここから下は防御的な検査 (test_*_defense.lua / test_init.lua) 用。既定値なら従来の振る舞いのまま
        catchTimerErrors = false, timerErrors = {},
        iconCalls = { bundle = {}, file = {} },   -- imageFromAppBundle / iconForFile を引いた回数
        fail = {},               -- 名前 -> 残り回数 or true。hs の関数を一時的に例外にする (F.failing)
        measureFail = nil,       -- function(text) が真を返すと minimumTextSize が例外
        primary = nil,           -- primaryScreen の id (省略時は最初に足した画面)
        focused = nil,           -- focusedWindow
        frontmost = nil,         -- frontmostApplication
        running = {},            -- bundleID -> App (hs.application.get)
        axApps = {},             -- App -> AX 要素 (hs.axuielement.applicationElement)
        mousePos = { x = 0, y = 0 }, mouseMoves = {},
        mouseScreen = nil,       -- hs.mouse.getCurrentScreen の答え (画面 id。nil なら nil を返す)
        snapshots = {},          -- 窓 id -> 画像トークン (hs.window.snapshotForID。無ければ nil = 撮れない)
        snapshotCalls = {},      -- snapshotForID に渡された窓 id の順
        onSnapshot = nil,        -- 撮る時に呼ぶ関数 (撮っている途中で閉じる検査用)
        hotkeys = {}, urlEvents = {}, reloads = 0, tasks = {}, menus = {}, pasteboard = {},
        taps = {}, images = {}, tmpDir = "/nonexistent-fake-tmp/",
        windowTimeoutResult = true,
    }
    return world
end

function F.world() return world end

------------------------------------------------------------------------
-- タイマー
------------------------------------------------------------------------
local Timer = {}
Timer.__index = Timer
function Timer:stop() self.active = false; return self end
function Timer:start() self.active = true; return self end

local function newTimer(delay, fn, every)
    world.timerSeq = world.timerSeq + 1
    local t = setmetatable({
        at = world.now + delay, fn = fn, every = every and delay or nil,
        active = true, seq = world.timerSeq,
    }, Timer)
    world.timers[#world.timers + 1] = t
    return t
end

-- 時計を sec 進める。期限の来たタイマーを時刻順 (同時刻なら登録順) に発火させる。
-- 発火中に登録されたタイマーも、期限が範囲内なら同じ advance の中で発火する。
function F.advance(sec)
    local target = world.now + sec
    while true do
        local best
        for _, t in ipairs(world.timers) do
            if t.active and t.at <= target
                and (not best or t.at < best.at or (t.at == best.at and t.seq < best.seq)) then
                best = t
            end
        end
        if not best then break end
        world.now = best.at
        if best.every then best.at = best.at + best.every else best.active = false end
        if world.catchTimerErrors then
            -- 本物の hs.timer はコールバックの例外をコンソールに出すだけで、繰り返しのタイマーは生きたまま。
            -- その振る舞いが要る検査だけ catchTimerErrors = true にする (既定は例外をそのまま上げて気付かせる)
            local okRun, err = pcall(best.fn)
            if not okRun then world.timerErrors[#world.timerErrors + 1] = tostring(err) end
        else
            best.fn()
        end
        -- 毎秒の時計が 1 回ごとに doAfter を作るので、長く進めると止まったタイマーが溜まり
        -- 探すのが遅くなる (何時間分も進める検査で分単位)。途中でも止まった物を捨てる。順序は seq で決まるので影響しない
        if #world.timers > 256 then
            local alive = {}
            for _, t in ipairs(world.timers) do if t.active then alive[#alive + 1] = t end end
            world.timers = alive
        end
    end
    world.now = target
    local alive = {}
    for _, t in ipairs(world.timers) do if t.active then alive[#alive + 1] = t end end
    world.timers = alive
end

function F.activeTimers()
    local n = 0
    for _, t in ipairs(world.timers) do if t.active then n = n + 1 end end
    return n
end

------------------------------------------------------------------------
-- ディスプレイ
------------------------------------------------------------------------
local Screen = {}
Screen.__index = Screen
function Screen:id() return self._id end
function Screen:fullFrame() return copy(self._full) end
function Screen:frame() return copy(self._vis or self._full) end

-- full: 物理領域、vis: Dock/メニューバーを除いた領域 (省略時は full と同じ)
function F.addScreen(id, full, vis)
    local s = setmetatable({ _id = id, _full = copy(full), _vis = vis and copy(vis) or nil }, Screen)
    world.screens[id] = s
    world.screenOrder[#world.screenOrder + 1] = id
    return s
end

function F.removeScreen(id)
    world.screens[id] = nil
    local order = {}
    for _, sid in ipairs(world.screenOrder) do if sid ~= id then order[#order + 1] = sid end end
    world.screenOrder = order
end

local function allScreens()
    failing("allScreens")
    local r = {}
    for _, id in ipairs(world.screenOrder) do r[#r + 1] = world.screens[id] end
    return r
end

------------------------------------------------------------------------
-- アプリとウィンドウ
------------------------------------------------------------------------
local App = {}
App.__index = App
function App:bundleID() raise(self, "bundleID"); return self.bundle end
function App:isHidden() raise(self, "isHidden"); return self.hidden end
function App:name() raise(self, "name"); return self.appName end
function App:path() raise(self, "path"); return self.appPath end
function App:unhide()
    world.actions[#world.actions + 1] = { "unhide", self.bundle }
    self.hidden = false
end
function App:hide()
    world.actions[#world.actions + 1] = { "hide", self.bundle }
    self.hidden = true
end
-- winlist.lua 用: 世界にあるこのアプリの窓 (重なり順)
function App:allWindows()
    raise(self, "allWindows")
    local r = {}
    for _, w in ipairs(world.windows) do if w.app == self and not w.gone then r[#r + 1] = w end end
    return r
end

-- { bundle=, name=, hidden=false, path=nil, fail={ method = "message" } }
function F.newApp(spec)
    return setmetatable({
        bundle = spec.bundle, appName = spec.name or spec.bundle,
        hidden = spec.hidden or false, appPath = spec.path, fail = spec.fail,
    }, App)
end

local Window = {}
Window.__index = Window
function Window:application() raise(self, "application"); if self.gone then return nil end; return self.app end
function Window:title() raise(self, "title"); return self._title end
function Window:isStandard() raise(self, "isStandard"); return self.standard end
function Window:role() raise(self, "role"); return self._role end
function Window:subrole() raise(self, "subrole"); return self._subrole end
function Window:screen() raise(self, "screen"); return self.screenId and world.screens[self.screenId] or nil end
function Window:id() raise(self, "id"); return self._id end
function Window:isMinimized() raise(self, "isMinimized"); return self.minimized end
function Window:focus() raise(self, "focus"); world.actions[#world.actions + 1] = { "focus", self._id } end
function Window:raise() raise(self, "raise"); world.actions[#world.actions + 1] = { "raise", self._id } end
-- winlist.lua の × 用。閉じるボタンを押したことだけ記録する (noClose = true の窓は閉じるボタンが無い)
function Window:close() raise(self, "close"); world.actions[#world.actions + 1] = { "close", self._id }; return not self.noClose end
function Window:unminimize()
    raise(self, "unminimize")
    world.actions[#world.actions + 1] = { "unminimize", self._id }
    self.minimized = false
end
-- init.lua の窓移動用。setFrame / setSize は記録し、受け入れた分だけ frame に反映する。
--   refuse = true: 何も変わらない窓 (Windows の最大化窓のように座標移動を拒む)
--   maxW / maxH: それより大きくはならない窓
local function clampSize(self, w, h)
    if self.maxW and w > self.maxW then w = self.maxW end
    if self.maxH and h > self.maxH then h = self.maxH end
    return w, h
end
function Window:frame() raise(self, "frame"); return self._frame and copy(self._frame) or nil end
function Window:setFrame(f, dur)
    raise(self, "setFrame")
    world.actions[#world.actions + 1] = { "setFrame", self._id, copy(f), dur }
    if self.refuse then return self end
    local w, h = clampSize(self, f.w, f.h)
    self._frame = { x = f.x, y = f.y, w = w, h = h }
    return self
end
function Window:setSize(s)
    raise(self, "setSize")
    world.actions[#world.actions + 1] = { "setSize", self._id, copy(s) }
    if self.refuse then return self end
    local w, h = clampSize(self, s.w, s.h)
    local f = self._frame or { x = 0, y = 0 }
    self._frame = { x = f.x, y = f.y, w = w, h = h }
    return self
end

-- 末尾に積む = 一番後ろ (重なり順の最後) に置く。
-- { app=App, id=, title="", screen=screenId, standard=true, role="AXWindow",
--   subrole="AXStandardWindow", minimized=false, gone=false, fail={ method = "message" } }
function F.addWindow(spec)
    local w = setmetatable({
        app = spec.app, _id = spec.id, _title = spec.title or "",
        screenId = spec.screen,
        standard = (spec.standard ~= false),
        _role = spec.role or "AXWindow",
        _subrole = spec.subrole or "AXStandardWindow",
        minimized = spec.minimized or false,
        gone = spec.gone or false,
        fail = spec.fail,
        _frame = spec.frame and copy(spec.frame) or nil,
        refuse = spec.refuse, maxW = spec.maxW, maxH = spec.maxH,
        noClose = spec.noClose,
    }, Window)
    world.windows[#world.windows + 1] = w
    return w
end

function F.removeWindow(win)
    local r = {}
    for _, w in ipairs(world.windows) do if w ~= win then r[#r + 1] = w end end
    world.windows = r
end

------------------------------------------------------------------------
-- canvas
------------------------------------------------------------------------
-- 数字の添字は描画要素、それ以外はメソッドと内部記録 (_frame, _elements, _deleted ...)。
local function newCanvas(frame)
    local c = {
        _elements = {}, _frame = copy(frame), _deleted = false, _shown = false,
        _replaceCalls = 0, _level = nil, _behavior = nil, _mouse = nil,
    }
    local methods = {}
    function methods.replaceElements(_) c._replaceCalls = c._replaceCalls + 1; c._elements = {} end
    function methods.frame(_, f)
        if f then c._frame = copy(f); return end
        return copy(c._frame)
    end
    function methods.level(_, l) c._level = l end
    function methods.behavior(_, b) c._behavior = b end
    function methods.clickActivating(_, v) c._clickActivating = v end
    function methods.transformation(_, _) end
    function methods.mouseCallback(_, fn) c._mouse = fn end
    function methods.canvasMouseEvents(_, ...) c._mouseEvents = { ... } end
    function methods.show(_) c._shown = true end
    -- 写し取った絵は「small:元の絵@幅x高さ」という文字にする (縮めた大きさを検査で見るため)
    function methods.imageFromCanvas(_)
        local e = c._elements[1]
        return string.format("small:%s@%dx%d", tostring(e and e.image), c._frame.w, c._frame.h)
    end
    function methods.delete(_) c._deleted = true; c._shown = false end
    function methods.minimumTextSize(_, _, text)
        if world.measureFail and world.measureFail(text) then error("fake measure failure", 2) end
        local w = 0
        for ch in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
            w = w + (#ch == 1 and 7 or 12)
        end
        return { w = w, h = 15 }
    end
    local proxy = setmetatable({}, {
        __index = function(_, k)
            if type(k) == "number" then return c._elements[k] end
            return methods[k] or c[k]
        end,
        __newindex = function(_, k, v)
            if type(k) == "number" then
                -- 本物の hs.canvas と同じく、要素は 1 から詰めてしか足せない
                if k < 1 or k > #c._elements + 1 then error("index invalid or out of bounds", 2) end
                c._elements[k] = v
            else
                c[k] = v
            end
        end,
        __len = function() return #c._elements end,
    })
    world.canvases[#world.canvases + 1] = proxy
    return proxy
end

local function isToast(c) return c[1] ~= nil and c[1].id == "toast" end

-- 生きているバーの canvas (測定用の 1x1 と通知の小窓は除く) を生成順に返す
function F.bars()
    local r = {}
    for _, c in ipairs(world.canvases) do
        if not c._deleted and c._frame.w > 1 and not isToast(c) then r[#r + 1] = c end
    end
    return r
end

-- 生きている通知の小窓の canvas を生成順に返す (画面ごとに 1 枚)
function F.toastCanvases()
    local r = {}
    for _, c in ipairs(world.canvases) do
        if not c._deleted and isToast(c) then r[#r + 1] = c end
    end
    return r
end

-- canvas の要素のうち type が一致するものを順に返す
function F.elements(canvas, kind)
    local r = {}
    for i = 1, #canvas do
        local e = canvas[i]
        if e.type == kind then r[#r + 1] = e end
    end
    return r
end

-- 窓ボタンの文字だけ (時計・通知は id が付いているので除く)
function F.labels(canvas)
    local r = {}
    for _, e in ipairs(F.elements(canvas, "text")) do
        if not e.id then r[#r + 1] = e.text end
    end
    return r
end

-- 右端の時計の要素
function F.clock(canvas)
    for i = 1, #canvas do
        if canvas[i].id == "clock" then return canvas[i] end
    end
end



-- バー・小窓のクリック (押して、同じ所で離す)。y は省略時にボタンの中ほど。
-- 離した時には、押されているボタンはもう無い (実機と同じ。右クリックかどうかは押した時にしか分からない)
function F.click(canvas, x, y)
    F.press(canvas, x, y)
    F.release(canvas, x, y)
end

function F.press(canvas, x, y)
    assert(canvas._mouse, "mouseCallback が未登録")
    canvas._mouse(canvas, "mouseDown", 1, x, y or 20)
end

function F.release(canvas, x, y)
    if canvas._deleted then return end
    local mouse = world.mouse
    world.mouse = { left = false, right = false }
    canvas._mouse(canvas, "mouseUp", 1, x, y or 20)
    world.mouse = mouse
end

------------------------------------------------------------------------
-- watcher の発火口
------------------------------------------------------------------------
function F.fireWindow(event)
    local fn = world.windowFilter and world.windowFilter.subs[event]
    assert(fn, "windowFilter が " .. tostring(event) .. " を購読していない")
    fn()
end
function F.fireScreen() world.screenWatcher() end
function F.fireApp(eventType) world.appWatcher(nil, eventType, nil) end
function F.fireCaffeinate(eventType) world.caffeinateWatcher(eventType) end

local function watcher(store)
    return function(fn)
        world[store] = fn
        local w = {}
        function w:start() return self end
        function w:stop() return self end
        return w
    end
end

------------------------------------------------------------------------
-- hs 本体
------------------------------------------------------------------------
F.hs = {
    timer = {
        secondsSinceEpoch = function() return world.now end,
        doAfter = function(d, fn) return newTimer(d, fn, false) end,
        doEvery = function(d, fn) return newTimer(d, fn, true) end,
    },
    printf = function(fmt, ...) world.logs[#world.logs + 1] = string.format(fmt, ...) end,
    screen = {
        allScreens = allScreens,
        watcher = { new = watcher("screenWatcher") },
    },
    window = {
        timeout = function(_) return world.windowTimeoutResult end,
        focusedWindow = function() return world.focused end,
        -- CGWindowList の画面上の窓 ID (最前面が先頭)。最小化中と hide 中のアプリの窓は載らない。
        -- 本物は layer 0 の窓だけを返す (ツールチップやメニューは含まない)。
        _orderedwinids = function()
            world.orderedWinIdsCalls = (world.orderedWinIdsCalls or 0) + 1
            local r = {}
            for _, w in ipairs(world.windows) do
                if not w.minimized and not (w.app and w.app.hidden) then r[#r + 1] = w._id end
            end
            return r
        end,
        allWindows = function()
            failing("allWindows")
            world.allWindowsCalls = world.allWindowsCalls + 1
            local r = {}
            for i, w in ipairs(world.windows) do r[i] = w end
            return r
        end,
        filter = {
            windowCreated = "windowCreated", windowDestroyed = "windowDestroyed",
            windowFocused = "windowFocused", windowUnfocused = "windowUnfocused",
            windowMinimized = "windowMinimized", windowUnminimized = "windowUnminimized",
            windowTitleChanged = "windowTitleChanged",
            new = function(_)
                failing("filterNew")
                local wf = { subs = {} }
                function wf:subscribe(events, fn)
                    for _, ev in ipairs(events) do self.subs[ev] = fn end
                end
                function wf:unsubscribeAll() self.subs = {} end
                world.windowFilter = wf
                return wf
            end,
        },
    },
    canvas = {
        new = newCanvas,
        windowLevels = { dock = 20, overlay = 102 },
        matrix = { translate = function(x, y) return { x = x, y = y } end },
    },
    image = {
        imageFromAppBundle = function(bid)
            world.iconCalls.bundle[bid] = (world.iconCalls.bundle[bid] or 0) + 1
            return world.icons[bid]
        end,
        iconForFile = function(path)
            world.iconCalls.file[path] = (world.iconCalls.file[path] or 0) + 1
            return "icon:" .. path
        end,
        -- init.lua の撮影: world.images[path] に置いた物を返す (無ければ nil = 撮影を取り消した)
        imageFromPath = function(path) return world.images[path] end,
    },
    application = {
        pathForBundleID = function(bid) return world.appPaths[bid] or "" end,
        get = function(bid) return world.running[bid] end,
        frontmostApplication = function() return world.frontmost end,
        watcher = { hidden = "hidden", unhidden = "unhidden", launched = "launched",
                    new = watcher("appWatcher") },
    },
    caffeinate = {
        watcher = { screensDidSleep = "screensDidSleep", screensDidWake = "screensDidWake",
                    systemDidWake = "systemDidWake", new = watcher("caffeinateWatcher") },
    },
    eventtap = {
        checkMouseButtons = function() return copy(world.mouse) end,
    },
    spaces = {
        toggleMissionControl = function() world.spaces.missionControl = world.spaces.missionControl + 1 end,
        toggleShowDesktop = function() world.spaces.showDesktop = world.spaces.showDesktop + 1 end,
    },
}

------------------------------------------------------------------------
-- init.lua 用の追加 (ホットキー・eventtap・AX・撮影など)。taskbar.lua だけの検査では使わない
------------------------------------------------------------------------
-- 主画面 (メニューバーのある画面)。world.primary が無ければ最初に足した画面
F.hs.screen.primaryScreen = function()
    local id = world.primary or world.screenOrder[1]
    return id and world.screens[id] or nil
end

F.hs.urlevent = { bind = function(name, fn) world.urlEvents[name] = fn end }
F.hs.reload = function() world.reloads = world.reloads + 1 end

-- 偽のホットキー。world.hotkeyFail["ctrl+alt+cmd+f17"] のように mods+key を真にすると bind が nil を返す
local function hotkeyName(mods, key)
    local parts = {}
    for _, m in ipairs(mods) do parts[#parts + 1] = m end
    parts[#parts + 1] = key
    return table.concat(parts, "+")
end
F.hotkeyName = hotkeyName
F.hs.hotkey = { bind = function(mods, key, fn)
    local name = hotkeyName(mods, key)
    if world.hotkeyFail and world.hotkeyFail[name] then return nil end
    local hk = { name = name, mods = mods, key = key, fn = fn, deleted = false }
    function hk:delete() self.deleted = true end
    world.hotkeys[#world.hotkeys + 1] = hk
    return hk
end }

-- 名前 ("f17" や "ctrl+alt+cmd+f19") で登録済みのホットキーを押す
function F.pressHotkey(name)
    for _, hk in ipairs(world.hotkeys) do
        if hk.name == name and not hk.deleted then return hk.fn() end
    end
    error("ホットキー " .. name .. " が登録されていない", 2)
end

-- eventtap: 種類と属性は文字列で表す
local EV_TYPES = {
    otherMouseDown = "otherMouseDown", otherMouseUp = "otherMouseUp",
    rightMouseDown = "rightMouseDown", rightMouseUp = "rightMouseUp",
    leftMouseDown = "leftMouseDown", leftMouseUp = "leftMouseUp",
}
local Event = {}
Event.__index = Event
function Event:getType() raise(self, "getType"); return self.type end
function Event:getProperty(p) raise(self, "getProperty"); return self.props[p] end
function Event:setProperty(p, v) raise(self, "setProperty"); self.props[p] = v; return self end
function Event:location() raise(self, "location"); return copy(self.loc) end
function Event:getFlags() raise(self, "getFlags"); return copy(self.flags) end
function Event:setFlags(f) raise(self, "setFlags"); self.flags = copy(f); return self end

-- { type=, button=, loc={x,y}, flags={cmd=true}, fail={ getProperty = "msg" } }
function F.newEvent(spec)
    return setmetatable({
        type = spec.type,
        props = { mouseEventButtonNumber = spec.button },
        loc = copy(spec.loc or { x = 0, y = 0 }),
        flags = copy(spec.flags or {}),
        fail = spec.fail,
    }, Event)
end

F.hs.eventtap.event = {
    types = EV_TYPES,
    properties = { mouseEventButtonNumber = "mouseEventButtonNumber" },
    newMouseEvent = function(t, loc)
        return setmetatable({ type = t, props = {}, loc = copy(loc), flags = {} }, Event)
    end,
}
F.hs.eventtap.new = function(types, fn)
    local tap = { types = types, fn = fn, enabled = false, starts = 0, stops = 0 }
    function tap:start() self.enabled = true; self.starts = self.starts + 1; return self end
    function tap:stop() self.enabled = false; self.stops = self.stops + 1; return self end
    function tap:isEnabled() return self.enabled end
    world.taps[#world.taps + 1] = tap
    return tap
end

-- AX 要素。{ role=, children={...}, attrs={ AXPosition = {x,y} } }
local AX = {}
AX.__index = AX
function AX:attributeValue(name)
    if name == "AXChildren" then return self.children end
    if name == "AXRole" then return self.role end
    return self.attrs[name] and copy(self.attrs[name]) or nil
end
function AX:setAttributeValue(name, v)
    world.actions[#world.actions + 1] = { "ax", self.label, name, copy(v) }
    self.attrs[name] = copy(v)
    return self
end
function F.newAX(spec)
    return setmetatable({ role = spec.role, children = spec.children, attrs = spec.attrs or {},
                          label = spec.label }, AX)
end
F.hs.axuielement = {
    applicationElement = function(app) return world.axApps[app] end,
    -- 窓の AX 要素は閉じるボタンの有無だけを答える (winlist.lua)
    windowElement = function(win)
        return { attributeValue = function(_, name)
            if name == "AXCloseButton" and not win.noClose then return {} end
            return nil
        end }
    end,
}

F.hs.mouse = { absolutePosition = function(pos)
    if pos then
        world.mouseMoves[#world.mouseMoves + 1] = copy(pos)
        world.mousePos = copy(pos)
    end
    return copy(world.mousePos)
end, getCurrentScreen = function() return world.mouseScreen and world.screens[world.mouseScreen] or nil end }

-- winlist.lua 用: 動いているアプリ = 世界の窓の持ち主 (初めに出てきた順) と world.running の残り
F.hs.application.runningApplications = function()
    local r, seen = {}, {}
    for _, w in ipairs(world.windows) do
        if w.app and not seen[w.app] then seen[w.app] = true; r[#r + 1] = w.app end
    end
    for _, app in pairs(world.running) do
        if not seen[app] then seen[app] = true; r[#r + 1] = app end
    end
    return r
end
F.hs.window.snapshotForID = function(id)
    world.snapshotCalls[#world.snapshotCalls + 1] = id
    if world.onSnapshot then world.onSnapshot(id) end
    return world.snapshots[id]
end

F.hs.task = { new = function(path, cb, args)
    local t = { path = path, cb = cb, args = args, started = false }
    function t:start() self.started = true; return self end
    world.tasks[#world.tasks + 1] = t
    return t
end }

F.hs.menubar = { new = function(inMenuBar)
    local m = { inMenuBar = inMenuBar, items = nil, popupAt = nil, deleted = false }
    function m:setMenu(items) self.items = items; return self end
    function m:popupMenu(pos) self.popupAt = copy(pos); return self end
    function m:delete() self.deleted = true end
    world.menus[#world.menus + 1] = m
    return m
end }

F.hs.pasteboard = { writeObjects = function(obj) world.pasteboard[#world.pasteboard + 1] = obj; return true end }
F.hs.fs = { temporaryDirectory = function() return world.tmpDir end }

local ORIGINAL_PATH = package.path

-- init.lua を読み込む。opts.taskbar / opts.notify にモジュールの代わりの表を渡すとそれを require させる
-- (省略すると dir の本物を読む)。init.lua の例外は外に出さず ok, err で返す
function F.loadInit(dir, opts)
    opts = opts or {}
    _G.hs = F.hs
    F.hs.shutdownCallback = nil
    F.hs.window.animationDuration = nil
    for _, g in ipairs({ "triggerHotkeys", "mouseSwapWatcher", "mouseSwapWatchdog", "taskbarWatchdog" }) do
        _G[g] = nil
    end
    package.loaded.taskbar, package.loaded.notify, package.loaded.winlist = nil, nil, nil
    package.preload.taskbar = opts.taskbar and function() return opts.taskbar end or nil
    package.preload.notify = opts.notify and function() return opts.notify end or nil
    package.path = dir .. "/?.lua;" .. ORIGINAL_PATH
    local chunk = assert(loadfile(dir .. "/init.lua"))
    return pcall(chunk)
end

-- taskbar.lua を毎回読み直して返す (モジュール内の状態を検査ごとに捨てるため)
function F.loadTaskbar(dir)
    _G.hs = F.hs
    package.loaded["taskbar"] = nil
    local path = dir .. "/taskbar.lua"
    local chunk = assert(loadfile(path))
    local m = chunk()
    package.loaded["taskbar"] = m
    return m
end

return F
