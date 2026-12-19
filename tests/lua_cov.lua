-- hammerspoon/*.lua の網羅率をざっと測る (luacov の代わり。brew の lua@5.4 だけで動く)。
--
--   1) 検査を測りながら回す (検査ごとに記録ファイルを 1 つ):
--        lua5.4 tests/lua_cov.lua run 記録.cov tests/test_taskbar.lua
--      (HOME などの環境は検査そのものと同じに。検査の終了コードはそのまま返す)
--   2) 記録をまとめて報告する:
--        lua5.4 tests/lua_cov.lua report 記録1.cov 記録2.cov ...
--
-- 測り方:
--   行:   debug.sethook の "line" で、hammerspoon/ の下の .lua で実行された行を数える。
--         分母は `luac5.4 -l -l` の命令一覧に出てくる行 (命令を持つ行)。
--   分岐: 同じ関数の呼び出しの中で「行 L の次に実行した行 M」(と「行 L から関数を抜けた」) を記録する。
--         命令一覧から条件ジャンプ (EQ/LT/LE/TEST/TESTSET など + 直後の JMP) を探し、
--         飛ぶ場合・飛ばない場合それぞれの行き先を「別の行」または「関数を抜ける」まで辿る
--         (同じ行の中の条件ジャンプは両方向へ辿って行き先を集める)。
--         1 つの行の行き先が 2 つ以上に分かれる時、その行を分岐とみなし、行き先ごとに通ったかを見る。
--         末尾呼び出し (return f()) と例外で抜けた呼び出しは return のフックが鳴らないので、
--         同じ関数が次に呼ばれた時に「前の呼び出しは最後の行から抜けた」と記録する (その後呼ばれなければ取りこぼす)。
--   限界: 同じ行の中で完結する条件 (x = a and b or c、1 行に書いた複合条件の個々の項) は見分けられない
--         (行単位の決定の出口だけを数える)。ループ命令 (FORLOOP など) の出入りは数えない。
--         行 L → M の遷移は同じ行のほかの条件からも起き得るので、多めに「通った」と出ることがある。
local MODE = arg[1]

local function basename(src)
    return src:match("hammerspoon/([%w_]+%.lua)$")
end

------------------------------------------------------------------------
-- 記録
------------------------------------------------------------------------
if MODE == "run" then
    local out, script = arg[2], arg[3]
    assert(out and script, "使い方: lua_cov.lua run 記録.cov 検査.lua [引数...]")
    local hits, trans = {}, {}
    local fileOf = {}      -- source -> "taskbar.lua" / false
    local last = setmetatable({}, { __mode = "k" })   -- 関数 -> その呼び出しで最後に実行した行
    local getinfo = debug.getinfo
    local function tracked(src)
        local f = fileOf[src]
        if f == nil then
            f = basename(src) or false
            fileOf[src] = f
        end
        return f
    end
    local function hook(event, line)
        local info = getinfo(2, "Sf")
        if not info then return end
        local file = tracked(info.source)
        if not file then return end
        local fn = info.func
        if event == "line" then
            local h = hits[file]
            if not h then h = {}; hits[file] = h; trans[file] = {} end
            h[line] = (h[line] or 0) + 1
            local prev = last[fn]
            if prev and prev ~= line then trans[file][prev .. ">" .. line] = true end
            last[fn] = line
        elseif event == "return" then
            local prev = last[fn]
            if prev then
                trans[file] = trans[file] or {}
                trans[file][prev .. ">exit"] = true
            end
            last[fn] = nil
        else
            -- call / tail call: 新しい呼び出し。前の呼び出しの行が残っていれば、その呼び出しは return の
            -- フックを通らずに抜けた (末尾呼び出し `return f()` で枠が消えた、または例外で抜けた) ので「抜けた」と記録する
            local prev = last[fn]
            if prev then
                trans[file] = trans[file] or {}
                trans[file][prev .. ">exit"] = true
            end
            last[fn] = nil
        end
    end
    local function dump()
        debug.sethook()
        local f = assert(io.open(out, "w"))
        for file, h in pairs(hits) do
            for line, n in pairs(h) do f:write("L ", file, " ", line, " ", n, "\n") end
        end
        for file, t in pairs(trans) do
            for k in pairs(t) do f:write("T ", file, " ", k, "\n") end
        end
        f:close()
    end
    local realExit = os.exit
    os.exit = function(code, close)   -- luacheck: ignore
        dump()
        realExit(code, close)
    end
    -- 検査から見た arg を元の形に戻す (arg[0] で自分の置き場所を知る検査がある)
    local newArg = { [0] = script }
    for i = 4, #arg do newArg[i - 3] = arg[i] end
    arg = newArg   -- luacheck: ignore
    debug.sethook(hook, "crl")
    local chunk = assert(loadfile(script))
    local okRun, err = xpcall(chunk, debug.traceback)
    dump()
    if not okRun then io.stderr:write(tostring(err), "\n"); realExit(1) end
    realExit(0)
end

------------------------------------------------------------------------
-- 報告
------------------------------------------------------------------------
if MODE ~= "report" then
    io.stderr:write("使い方: lua_cov.lua run 記録.cov 検査.lua | lua_cov.lua report 記録.cov ...\n")
    os.exit(2)
end

local here = arg[0]:match("^(.*)/[^/]*$") or "."
local HS_DIR = os.getenv("ZR_HS_DIR") or (here .. "/../hammerspoon")
local LUAC = os.getenv("LUAC") or "/opt/homebrew/opt/lua@5.4/bin/luac5.4"
local FILES = { "init.lua", "taskbar.lua", "notify.lua" }

local hits, trans = {}, {}
for _, f in ipairs(FILES) do hits[f] = {}; trans[f] = {} end
for i = 2, #arg do
    for l in io.lines(arg[i]) do
        local kind, file, a, b = l:match("^(%a) (%S+) (%S+) ?(%S*)$")
        if kind == "L" and hits[file] then
            hits[file][tonumber(a)] = (hits[file][tonumber(a)] or 0) + tonumber(b)
        elseif kind == "T" and trans[file] then
            trans[file][a] = true
        end
    end
end

local CONDITIONAL = { EQ = true, EQK = true, EQI = true, LT = true, LE = true, LTI = true, LEI = true,
                      GTI = true, GEI = true, TEST = true, TESTSET = true }
local LOOPISH = { FORPREP = true, FORLOOP = true, TFORPREP = true, TFORCALL = true, TFORLOOP = true }
local RETURNS = { RETURN = true, RETURN0 = true, RETURN1 = true, TAILCALL = true }

-- luac の一覧を関数ごとの命令列に分ける
local function listing(path)
    local p = assert(io.popen(string.format('"%s" -p -l -l "%s"', LUAC, path)))
    local funcs, cur = {}, nil
    for l in p:lines() do
        if l:match("^main <") or l:match("^function <") then
            cur = { ins = {} }
            funcs[#funcs + 1] = cur
        elseif cur then
            local idx, line, op, rest = l:match("^%s+(%d+)%s+%[(%d+)%]%s+(%u+%d?)%s*(.*)$")
            if idx then
                local target = rest:match("; to (%d+)")
                cur.ins[tonumber(idx)] = { line = tonumber(line), op = op, to = target and tonumber(target) }
            end
        end
    end
    p:close()
    return funcs
end

-- pc から同じ行 L の中を辿り、行き先 ("line:M" / "exit") の集合を返す。辿れない (ループ命令) 時は nil を入れる
local function resolve(ins, pc, L, out, seen)
    seen = seen or {}
    for _ = 1, 200 do
        if seen[pc] then return end
        seen[pc] = true
        local i = ins[pc]
        if not i then out["?"] = true; return end
        if i.line ~= L then out["line:" .. i.line] = true; return end
        if RETURNS[i.op] then out["exit"] = true; return end
        if LOOPISH[i.op] then out["?"] = true; return end
        if CONDITIONAL[i.op] then
            local j = ins[pc + 1]
            if j and j.op == "JMP" and j.to then
                resolve(ins, pc + 2, L, out, seen)
                resolve(ins, j.to, L, out, seen)
            else
                out["?"] = true
            end
            return
        end
        if i.op == "JMP" and i.to then pc = i.to else pc = pc + 1 end
    end
    out["?"] = true
end

local totalLines, totalHit, totalBr, totalBrHit = 0, 0, 0, 0
local report = {}
for _, file in ipairs(FILES) do
    local funcs = listing(HS_DIR .. "/" .. file)
    local lines = {}
    local branches = {}   -- line -> set of outcomes
    for _, fn in ipairs(funcs) do
        for pc, i in pairs(fn.ins) do
            -- VARARGPREP は行フックが鳴らない (ファイル先頭のコメント行に付く) ので分母に入れない
            if i.line > 0 and i.op ~= "VARARGPREP" then lines[i.line] = true end
            if CONDITIONAL[i.op] then
                local outs = branches[i.line] or {}
                local j = fn.ins[pc + 1]
                if j and j.op == "JMP" and j.to then
                    resolve(fn.ins, pc + 2, i.line, outs)
                    resolve(fn.ins, j.to, i.line, outs)
                end
                branches[i.line] = outs
            end
        end
    end
    local nLines, nHit, missedLines = 0, 0, {}
    for l in pairs(lines) do
        nLines = nLines + 1
        if hits[file][l] then nHit = nHit + 1 else missedLines[#missedLines + 1] = l end
    end
    table.sort(missedLines)
    local nBr, nBrHit, missed = 0, 0, {}
    local blines = {}
    for l in pairs(branches) do blines[#blines + 1] = l end
    table.sort(blines)
    for _, l in ipairs(blines) do
        local outs = {}
        for o in pairs(branches[l]) do if o ~= "?" then outs[#outs + 1] = o end end
        if #outs >= 2 then
            table.sort(outs)
            for _, o in ipairs(outs) do
                nBr = nBr + 1
                local key = o == "exit" and (l .. ">exit") or (l .. ">" .. o:match("%d+"))
                if trans[file][key] then
                    nBrHit = nBrHit + 1
                else
                    missed[#missed + 1] = string.format("%s:%d → %s", file, l,
                        o == "exit" and "関数を抜ける (return)" or ("行 " .. o:match("%d+")))
                end
            end
        end
    end
    totalLines, totalHit = totalLines + nLines, totalHit + nHit
    totalBr, totalBrHit = totalBr + nBr, totalBrHit + nBrHit
    report[#report + 1] = { file = file, nLines = nLines, nHit = nHit, missedLines = missedLines,
                            nBr = nBr, nBrHit = nBrHit, missed = missed }
end

local function pct(a, b) return b == 0 and 100 or (100 * a / b) end
for _, r in ipairs(report) do
    io.write(string.format("%-12s 行 %3d/%3d (%5.1f%%)  分岐の行き先 %3d/%3d (%5.1f%%)\n", r.file,
        r.nHit, r.nLines, pct(r.nHit, r.nLines), r.nBrHit, r.nBr, pct(r.nBrHit, r.nBr)))
end
io.write(string.format("%-12s 行 %3d/%3d (%5.1f%%)  分岐の行き先 %3d/%3d (%5.1f%%)\n", "合計",
    totalHit, totalLines, pct(totalHit, totalLines), totalBrHit, totalBr, pct(totalBrHit, totalBr)))
for _, r in ipairs(report) do
    if #r.missedLines > 0 then
        local parts = {}
        for _, l in ipairs(r.missedLines) do parts[#parts + 1] = tostring(l) end
        io.write("\n未実行の行 ", r.file, ": ", table.concat(parts, ", "), "\n")
    end
    if #r.missed > 0 then
        io.write("一度も通っていない分岐の行き先 (", r.file, "):\n")
        for _, m in ipairs(r.missed) do io.write("  ", m, "\n") end
    end
end
