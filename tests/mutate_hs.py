#!/usr/bin/env python3
"""Hammerspoon の Lua (notify.lua の受け口・合言葉・id の確かめ、taskbar.lua の通知の小窓) の変異検査。

    python3 -I tests/mutate_hs.py [--only notify|taskbar] [--jobs N] [--json 結果.json]

やること:
  1. hammerspoon/ を一時フォルダへ写す (本物のファイルは読むだけで、決して書き換えない)。
  2. 写しの 1 か所だけを変える (== と ~= の入れ替え、< と <= の入れ替え、and と or、true と false、
     条件の否定、if ... then return ... end の return を消す、数の定数を ±1、+ と -、max と min)。
  3. ZR_HS_DIR を写しに向けて、その部分を見る検査を回す (HOME も一時フォルダ、1 本 60 秒まで)。
  4. 変えていない写しで先に回した結果 (失敗する検査の一覧) と比べ、元は通っていた検査が 1 つでも落ちれば
     「殺した」、どれも落ちなければ「生き残り」。検査が落ちて終わらない・時間切れも殺した扱い。
     文法が壊れる変異 (luac -p が通らない) は数えない。

生き残りは file:line と変えた中身を出す。等価な変異 (振る舞いが変わらない) か検査の穴かは人が見る。
"""
import argparse
import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HS = os.path.join(ROOT, "hammerspoon")
TESTS = os.path.join(ROOT, "tests")
LUA = "/opt/homebrew/opt/lua@5.4/bin/lua5.4"
LUAC = "/opt/homebrew/opt/lua@5.4/bin/luac5.4"
TIMEOUT = 60

# 変える範囲 (行番号は両端を含む) と、その範囲を見る検査
TARGETS = {
    "notify": {
        "file": "notify.lua",
        "ranges": [(39, 39), (55, 60), (80, 101), (127, 158)],
        "tests": ["test_notify.lua", "test_notify_defense.lua", "test_init.lua"],
    },
    "taskbar": {
        "file": "taskbar.lua",
        "ranges": [(247, 248), (694, 928), (930, 947)],   # ボタンの無効時間と件数の上限、928 まで: 通知の小窓、930〜: 時計
        "tests": ["test_taskbar.lua", "test_taskbar_defense.lua"],
    },
}

TOKEN_RE = re.compile(r'"(?:[^"\\]|\\.)*"|\'(?:[^\'\\]|\\.)*\'|--.*$')


def code_segments(line):
    """行を (コードか, 文字列) の並びに分ける。文字列リテラルとコメントは変えない。"""
    out, pos = [], 0
    for m in TOKEN_RE.finditer(line):
        if m.start() > pos:
            out.append((True, line[pos:m.start()]))
        out.append((False, m.group(0)))
        pos = m.end()
    if pos < len(line):
        out.append((True, line[pos:]))
    return out


# (名前, 正規表現, 置き換え)。正規表現はコード部分だけに当てる
OPERATORS = [
    ("== → ~=", r"==", "~="),
    ("~= → ==", r"~=", "=="),
    ("<= → <", r"<=", "<"),
    (">= → >", r">=", ">"),
    ("< → <=", r"<(?!=)", "<="),
    ("> → >=", r"(?<![-=])>(?!=)", ">="),
    ("and → or", r"\band\b", "or"),
    ("or → and", r"\bor\b", "and"),
    ("true → false", r"\btrue\b", "false"),
    ("false → true", r"\bfalse\b", "true"),
    ("not を消す", r"\bnot\s+", ""),
    ("+ → -", r"(?<=\s)\+(?=\s)", "-"),
    ("- → +", r"(?<=\s)-(?=\s)", "+"),
    ("max → min", r"math\.max", "math.min"),
    ("min → max", r"math\.min", "math.max"),
]


def mutants_for_line(line):
    """1 行から作れる変異 (説明, 変えた行) を全部返す。"""
    segs = code_segments(line)
    result = []

    def rebuild(i, new_code):
        return "".join(new_code if j == i else s for j, (_, s) in enumerate(segs))

    for i, (is_code, seg) in enumerate(segs):
        if not is_code:
            continue
        for name, pat, rep in OPERATORS:
            for m in re.finditer(pat, seg):
                new = seg[:m.start()] + rep + seg[m.end():]
                result.append((name, rebuild(i, new)))
        # 整数の定数を ±1 (識別子の一部や小数は除く)
        for m in re.finditer(r"(?<![\w.])(\d+)(?![\w.])", seg):
            n = int(m.group(1))
            for d in (1, -1):
                new = seg[:m.start()] + str(n + d) + seg[m.end():]
                result.append((f"定数 {n} → {n + d}", rebuild(i, new)))
    code = "".join(s for c, s in segs if c)
    # 条件全体の否定 (1 行の if / elseif)
    m = re.match(r"^(\s*(?:else)?if\s+)(.*?)(\s+then\b.*)$", line)
    if m and "--" not in m.group(2):
        result.append(("条件の否定", f"{m.group(1)}not ({m.group(2)}){m.group(3)}"))
    # if ... then return ... end の return を消す (守りを外す)
    m = re.match(r"^(.*\bthen\s+)(return\b[^;]*?)(\s+end\b.*)$", line)
    if m and "then" in code:
        result.append(("return の守りを消す", m.group(1) + m.group(3).lstrip()))
    # 1 行まるごとの return (関数の途中で抜ける) を消す
    m = re.match(r"^(\s*)return\b.*$", line)
    if m and not line.strip().startswith("return M"):
        result.append(("return 行を消す", m.group(1) + "do end"))
    seen, uniq = set(), []
    for name, new in result:
        if new != line and new not in seen:
            seen.add(new)
            uniq.append((name, new))
    return uniq


def parse_results(out):
    passed, failed = set(), set()
    summary = False
    for l in out.splitlines():
        if l.startswith("ok   "):
            passed.add(l[5:])
        elif l.startswith("FAIL "):
            failed.add(l[5:])
        elif re.search(r"\d+ 件中 \d+ 件失敗$", l):
            summary = True
    return passed, failed, summary


def run_tests(hs_dir, tests):
    """検査を回して {検査ファイル: (通った名前の集合, 落ちた名前の集合, 完走したか)} を返す。"""
    res = {}
    home = tempfile.mkdtemp(prefix="zr-mut-home-")
    try:
        env = dict(os.environ, ZR_HS_DIR=hs_dir, HOME=home)
        env.pop("TEST_FILTER", None)
        for t in tests:
            try:
                p = subprocess.run([LUA, os.path.join(TESTS, t)], env=env, cwd=ROOT,
                                   capture_output=True, text=True, timeout=TIMEOUT)
                passed, failed, summary = parse_results(p.stdout)
                res[t] = (passed, failed, summary and p.returncode in (0, 1), None)
            except subprocess.TimeoutExpired:
                res[t] = (set(), set(), False, "timeout")
    finally:
        shutil.rmtree(home, ignore_errors=True)
    return res


def make_copy():
    d = tempfile.mkdtemp(prefix="zr-mut-hs-")
    for f in os.listdir(HS):
        if f.endswith(".lua"):
            shutil.copy2(os.path.join(HS, f), os.path.join(d, f))
    return d


def run_mutant(target, lineno, name, new_line, baseline):
    d = make_copy()
    try:
        path = os.path.join(d, target["file"])
        with open(path, encoding="utf-8") as f:
            lines = f.read().split("\n")
        original = lines[lineno - 1]
        lines[lineno - 1] = new_line
        with open(path, "w", encoding="utf-8") as f:
            f.write("\n".join(lines))
        if subprocess.run([LUAC, "-p", path], capture_output=True).returncode != 0:
            return {"status": "invalid"}
        res = run_tests(d, target["tests"])
        killers = []
        for t, (passed, failed, finished, why) in res.items():
            base_passed = baseline[t][0]
            if not finished:
                killers.append(f"{t}: {why or '完走せず'}")
                continue
            newly = sorted(base_passed & failed)
            missing = sorted(base_passed - passed - failed)
            if newly:
                killers.append(f"{t}: {newly[0]}" + (f" ほか {len(newly) - 1} 件" if len(newly) > 1 else ""))
            elif missing:
                killers.append(f"{t}: 検査が消えた {missing[0]}")
        return {"status": "killed" if killers else "survived", "killers": killers,
                "original": original.strip(), "mutated": new_line.strip()}
    finally:
        shutil.rmtree(d, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--only", choices=sorted(TARGETS))
    ap.add_argument("--jobs", type=int, default=max(1, (os.cpu_count() or 2) // 2))
    ap.add_argument("--json")
    ap.add_argument("--lines", help="この行の変異だけ (カンマ区切り)")
    ap.add_argument("--limit", type=int, default=0, help="試す変異の数の上限 (動作確認用)")
    args = ap.parse_args()

    all_results = []
    for key, target in TARGETS.items():
        if args.only and key != args.only:
            continue
        with open(os.path.join(HS, target["file"]), encoding="utf-8") as f:
            src = f.read().split("\n")
        base_dir = make_copy()
        try:
            baseline = run_tests(base_dir, target["tests"])
        finally:
            shutil.rmtree(base_dir, ignore_errors=True)
        for t, (passed, failed, finished, why) in baseline.items():
            if not finished:
                sys.exit(f"変えていない写しで {t} が完走しない ({why})")
            print(f"[基準] {t}: 通過 {len(passed)} / 失敗 {len(failed)} (失敗は既知の不具合の検査)")

        jobs = []
        for lo, hi in target["ranges"]:
            for n in range(lo, hi + 1):
                line = src[n - 1]
                stripped = line.strip()
                if not stripped or stripped.startswith("--"):
                    continue
                for name, new in mutants_for_line(line):
                    jobs.append((n, name, new))
        if args.lines:
            want = {int(x) for x in args.lines.split(",")}
            jobs = [j for j in jobs if j[0] in want]
        if args.limit:
            jobs = jobs[:args.limit]
        print(f"{target['file']}: 変異 {len(jobs)} 個を試す")
        results = []
        with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as ex:
            futs = {ex.submit(run_mutant, target, n, name, new, baseline): (n, name) for n, name, new in jobs}
            for fut in concurrent.futures.as_completed(futs):
                n, name = futs[fut]
                r = fut.result()
                r.update({"file": target["file"], "line": n, "mutation": name})
                results.append(r)
        results.sort(key=lambda r: (r["line"], r["mutation"]))
        counts = {}
        for r in results:
            counts[r["status"]] = counts.get(r["status"], 0) + 1
        valid = counts.get("killed", 0) + counts.get("survived", 0)
        score = 100.0 * counts.get("killed", 0) / valid if valid else 100.0
        print(f"{target['file']}: 殺した {counts.get('killed', 0)} / 生き残り {counts.get('survived', 0)}"
              f" / 文法違反で除外 {counts.get('invalid', 0)}  → 変異スコア {score:.1f}%")
        for r in results:
            if r["status"] == "survived":
                print(f"  生き残り {r['file']}:{r['line']} [{r['mutation']}]\n"
                      f"      元: {r['original']}\n      変: {r['mutated']}")
        all_results.extend(results)
    if args.json:
        with open(args.json, "w", encoding="utf-8") as f:
            json.dump(all_results, f, ensure_ascii=False, indent=1)


if __name__ == "__main__":
    main()
