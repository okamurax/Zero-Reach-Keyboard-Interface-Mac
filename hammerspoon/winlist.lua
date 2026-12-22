-- 窓を Mission Control のように並べて選ぶ。F13+R で 1 回目は Tsuzuri の窓、2 回目は Tsuzuri 以外の窓、
-- 3 回目で閉じる (init.lua)。
--
-- Tsuzuri は Parallels のコヒーレンスで動く Windows アプリ。macOS の「アプリケーションウインドウ」
-- (App Exposé) は窓の持ち主で分けるが、コヒーレンスの窓の持ち主はどれも Parallels Desktop なので
-- 他の Windows アプリの窓と分けられない。hs.expose は作った時から全ディスプレイの windowFilter と
-- Spaces の監視を動かし続けるので使わない。押した時にだけ窓を集めて撮り、閉じたら全部捨てる
-- (常駐する監視を持たない)。
--
-- 窓は今いる画面に並べる (Mission Control と同じ)。窓の無い画面は暗くするだけ。
-- どの画面か分からない窓はマウスのある画面 (分からなければ主画面) に並べる。
-- 窓をクリック: その窓を前に出して閉じる (隠れていれば unhide、最小化なら戻す)。
-- 窓以外をクリック / Esc / 最後の段でもう一度 F13+R: 何もせず閉じる。
-- 載った窓の左上の × : その窓を閉じ (閉じるボタンを押す)、残りで並べ直す。閉じるボタンの無い窓には出さない。
local M = {}

local PAD, GAP, TITLE_H = 48, 28, 24
local DIM = { white = 0, alpha = 0.6 }
local BORDER = { white = 1, alpha = 0.3 }
local BORDER_HOVER = { red = 0.25, green = 0.55, blue = 1, alpha = 1 }
local CLOSE_R = 11   -- 絵の左上の × の丸の半径

local state   -- 表示中だけ: { wins = 並べる窓, stage = 何段目, canvases = {...}, esc = hotkey, cells = { {win, canvas, thumb, border, imgEl, closeEl, closeBox}... }, hover = i, loader = 絵を撮るタイマー }

local function trimmed(s) return ((s or ""):gsub("[%s%c]+$", "")) end

-- 並べる窓: match(app) が真のアプリの、題のある窓 (コヒーレンスの窓は題の末尾に空白や NUL が付く)。
-- 毎回同じ並びにするため窓 ID 順 (作られた順)
function M.windowsOf(match)
    local r = {}
    for _, app in ipairs(hs.application.runningApplications()) do
        if match(app) then
            for _, win in ipairs(app:allWindows()) do
                if trimmed(win:title()) ~= "" and win:id() then r[#r + 1] = win end
            end
        end
    end
    table.sort(r, function(a, b) return a:id() < b:id() end)
    return r
end

-- n 個の枠を area に格子で並べる。列の数は 16:10 の絵が一番大きくなる数 (同じなら列の少ない方)。
-- 最後の行が埋まらない時は、その行を真ん中に寄せる。枠は絵を置く範囲で、題の分は下に空けてある
function M.layout(n, area)
    local best
    for cols = 1, n do
        local rows = math.ceil(n / cols)
        local cw = (area.w - GAP * (cols - 1)) / cols
        local ch = (area.h - GAP * (rows - 1)) / rows - TITLE_H
        local scale = math.min(cw / 16, ch / 10)
        if not best or scale > best.scale then
            best = { cols = cols, rows = rows, cw = cw, ch = ch, scale = scale }
        end
    end
    local cells = {}
    for i = 1, n do
        local c, r = (i - 1) % best.cols, (i - 1) // best.cols
        local inRow = (r == best.rows - 1) and (n - r * best.cols) or best.cols
        local shift = (best.cols - inRow) * (best.cw + GAP) / 2
        cells[i] = { x = area.x + shift + c * (best.cw + GAP), y = area.y + r * (best.ch + TITLE_H + GAP),
                     w = best.cw, h = best.ch }
    end
    return cells
end

-- 窓の縦横比のまま枠に収める (元より大きくはしない)。大きさが分からない窓は 16:10
function M.fit(cell, fw, fh)
    if not fw or not fh or fw <= 0 or fh <= 0 then fw, fh = 1600, 1000 end
    local s = math.min(cell.w / fw, cell.h / fh, 1)
    local w, h = fw * s, fh * s
    return { x = cell.x + (cell.w - w) / 2, y = cell.y + (cell.h - h) / 2, w = w, h = h }
end

local function clearCanvases()
    if state.loader then state.loader:stop(); state.loader = nil end
    for _, c in ipairs(state.canvases) do c:delete() end
    state.canvases, state.cells, state.hover, state.pressed = {}, {}, nil, nil
end

local function close()
    if not state then return end
    clearCanvases()
    if state.esc then state.esc:delete() end
    state = nil
end

local function bring(win)
    local app = win:application()
    if app and app:isHidden() then app:unhide() end
    if win:isMinimized() then win:unminimize() end
    win:focus()
    win:raise()
end

-- 閉じるボタンのある窓か (コヒーレンスの窓にも無い物がある。押しても閉じられないので × を出さない)
local function closable(win)
    local ax = hs.axuielement.windowElement(win)
    return ax ~= nil and ax:attributeValue("AXCloseButton") ~= nil
end

local function inside(r, x, y) return x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h end

local function hit(canvas, x, y)
    for i, cell in ipairs(state.cells) do
        if cell.canvas == canvas and inside(cell.thumb, x, y) then return i end
    end
end

-- 載っている窓だけ、枠を青く太くして左上に × を出す
local function paintHover(i, on)
    local cell = state.cells[i]
    local c = cell.canvas
    c[cell.border].strokeColor, c[cell.border].strokeWidth = on and BORDER_HOVER or BORDER, on and 4 or 1
    if cell.closeBox then
        for k = cell.closeEl, cell.closeEl + 2 do
            c[k].action = on and (k == cell.closeEl and "strokeAndFill" or "stroke") or "skip"
        end
    end
end

local function setHover(i)
    if state.hover == i then return end
    if state.hover then paintHover(state.hover, false) end
    if i then paintHover(i, true) end
    state.hover = i
end

local render   -- 下で定義

-- 窓の絵を 1 枚ずつ撮って灰色の板と差し替える。撮るのは 1 枚 30ms ほどかかり、窓が 20 近いと
-- 0.5 秒を超えるので、先に枠と題だけで出し、1 枚ごとに処理を返す (その間もクリック・Esc が効く)。
-- 閉じたり並べ直したりすると state.cells が別の表になるので、そこで止まる
local function loadSnapshots()
    local cells, k = state.cells, 0
    local function step()
        if not state or state.cells ~= cells then return end
        k = k + 1
        local cell = cells[k]
        if not cell then state.loader = nil; return end
        local img = hs.window.snapshotForID(cell.win:id())
        if img then
            cell.canvas[cell.imgEl] = { type = "image", image = img, frame = cell.thumb, imageScaling = "scaleProportionally" }
        end
        state.loader = hs.timer.doAfter(0, step)
    end
    state.loader = hs.timer.doAfter(0, step)
end

-- 選ぶ・閉じるはボタンを離した時 (mouseUp)。押した時に一覧を消すと、離す方がその下の窓に届き、
-- コヒーレンスの窓だとそれでその窓が前に出てしまう (選んだのと別の Tsuzuri の窓が前に出る)。
-- 一覧を出す前や並べ直す前から押していたボタンを離しただけなら何もしない
local function onMouse(canvas, msg, _, x, y)
    if not state then return end
    local i = hit(canvas, x, y)
    if msg == "mouseDown" then
        state.pressed = true
    elseif msg == "mouseUp" then
        if not state.pressed then return end
        state.pressed = nil
        local cell = i and state.cells[i]
        if cell and cell.closeBox and inside(cell.closeBox, x, y) then
            -- × : その窓を閉じ、残りで並べ直す (一覧は閉じない)。残りが無ければ一覧も閉じる
            cell.win:close()
            for k, w in ipairs(state.wins) do
                if w == cell.win then table.remove(state.wins, k); break end
            end
            if #state.wins == 0 then return close() end
            clearCanvases()
            render()
            return
        end
        close()
        if cell then bring(cell.win) end
    elseif msg == "mouseMove" then
        setHover(i)
    end
end

local function newCanvas(frame)
    local c = hs.canvas.new(frame)
    c:level(hs.canvas.windowLevels.overlay)
    c:clickActivating(false)   -- Hammerspoon を前に出さない (選んだ窓に focus を渡すため)
    c:canvasMouseEvents(true, true, false, true)
    c:mouseCallback(onMouse)
    c[1] = { type = "rectangle", action = "fill", fillColor = DIM }
    return c
end

-- state.wins を画面ごとに分けて並べ、canvas を出す
render = function()
    local screens = hs.screen.allScreens()
    local known = {}
    for _, s in ipairs(screens) do known[s:id()] = true end
    local fallback = (hs.mouse.getCurrentScreen() or hs.screen.primaryScreen()):id()
    local byScreen = {}
    for _, win in ipairs(state.wins) do
        local s = win:screen()
        local id = s and known[s:id()] and s:id() or fallback
        byScreen[id] = byScreen[id] or {}
        table.insert(byScreen[id], win)
    end

    for _, s in ipairs(screens) do
        local sf = s:frame()
        local c = newCanvas(sf)
        state.canvases[#state.canvases + 1] = c
        local ws = byScreen[s:id()] or {}
        local area = { x = PAD, y = PAD, w = sf.w - 2 * PAD, h = sf.h - 2 * PAD }
        for i, cell in ipairs(M.layout(#ws, area)) do
            local win = ws[i]
            local f = win:frame()
            local t = M.fit(cell, f and f.w, f and f.h)
            -- 絵は後から 1 枚ずつ撮って差し替える (loadSnapshots)。それまでと、撮れない窓 (最小化中など) は灰色の板
            c[#c + 1] = { type = "rectangle", action = "fill", fillColor = { white = 0.25, alpha = 0.9 }, frame = t }
            local imgEl = #c
            c[#c + 1] = { type = "rectangle", action = "stroke", strokeColor = BORDER, strokeWidth = 1, frame = t }
            local border = #c
            c[#c + 1] = { type = "text", text = trimmed(win:title()), textSize = 13, textColor = { white = 1 },
                          textAlignment = "center", textLineBreak = "truncateTail",
                          frame = { x = cell.x, y = t.y + t.h + 4, w = cell.w, h = TITLE_H } }
            -- × (絵の左上の丸。載った時だけ見せる)。閉じられない窓は描かずに置くだけ (要素の並びを揃える)
            local cx, cy = t.x + CLOSE_R + 4, t.y + CLOSE_R + 4
            c[#c + 1] = { type = "circle", action = "skip", center = { x = cx, y = cy }, radius = CLOSE_R,
                          fillColor = { white = 0.15, alpha = 0.95 }, strokeColor = { white = 1, alpha = 0.7 }, strokeWidth = 1 }
            local closeEl = #c
            local d = CLOSE_R * 0.4
            c[#c + 1] = { type = "segments", action = "skip", strokeColor = { white = 1 }, strokeWidth = 2,
                          coordinates = { { x = cx - d, y = cy - d }, { x = cx + d, y = cy + d } } }
            c[#c + 1] = { type = "segments", action = "skip", strokeColor = { white = 1 }, strokeWidth = 2,
                          coordinates = { { x = cx - d, y = cy + d }, { x = cx + d, y = cy - d } } }
            local closeBox = closable(win)
                and { x = cx - CLOSE_R, y = cy - CLOSE_R, w = 2 * CLOSE_R, h = 2 * CLOSE_R } or nil
            state.cells[#state.cells + 1] = { win = win, canvas = c, thumb = t, border = border, imgEl = imgEl,
                                              closeEl = closeEl, closeBox = closeBox }
        end
    end
    for _, c in ipairs(state.canvases) do c:show() end
    loadSnapshots()
end

-- 押すたびに次の段へ進む。stages[k]() はその段で並べる窓の配列を返す。窓の無い段は飛ばし、
-- 最後の段の次 (または残りの段がどれも空) は閉じる。閉じていれば 1 段目から
function M.cycle(stages)
    local from = state and state.stage or 0
    for k = from + 1, #stages do
        local wins = stages[k]()   -- 集める間は前の段を出したまま (一瞬元の画面に戻らないように)
        if #wins > 0 then
            close()
            state = { wins = wins, stage = k, canvases = {}, cells = {} }
            render()
            state.esc = hs.hotkey.bind({}, "escape", close)
            return
        end
    end
    close()
end

-- match のアプリの窓だけの 1 段 (出ていれば閉じる)
function M.toggle(match)
    M.cycle({ function() return M.windowsOf(match) end })
end

-- 表示中か (検査用)
function M.isShown() return state ~= nil end

return M
