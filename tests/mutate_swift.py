#!/usr/bin/env python3
# DownloadsShelf のミューテーションテスト。検査がどれだけ「わざと入れた誤り」を見つけられるかを測る。
#   python3 -I tests/mutate_swift.py [--target TF,RF,quote] [--jobs 4] [--fuzz-n 60] [--only 行番号,行番号...] [--list]
# - 対象: downloads-shelf/TransferFiles.swift (TF)・RenameFile.swift (RF)・ShelfLogic.swift の shellQuote / droppedPathsText (quote)
# - 本物のファイルは書き換えない。毎回、一時フォルダにソースと検査をコピーし、コピーの方に変異を 1 つだけ入れてビルドして回す
# - 変異: == と !=、< と <=、> と >=、&& と ||、true と false、if / guard の条件の否定、continue → break、
#   結果の入れ替え (.skipped と .failed など)、整数の ±1、guard や早期 return の 1 行を消す、(quote のみ) 文字列を空に
# - 判定: 元のソースで落ちる検査 (既知のバグ) を基準にして、新しく落ちた検査があれば「検出」(killed)。
#   時間切れ・異常終了も検出。ビルドできない変異は数えない (stillborn)。何も変わらなければ「見逃し」(survived)
# 結果は最後に表で出す。見逃しは、意味の変わらない変異 (等価) か検査の穴かを人が判断する。

import argparse
import concurrent.futures as cf
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SHELF = ["ShelfLogic.swift", "TransferFiles.swift", "RenameFile.swift"]
TESTS = ["ds_testkit.swift", "shelf_logic_test.swift", "transfer_more_test.swift", "rename_more_test.swift",
         "transfer_test.swift", "rename_fuzz.swift"]
FULL = ["downloads-shelf/ShelfLogic.swift", "downloads-shelf/TransferFiles.swift", "downloads-shelf/RenameFile.swift",
        "tests/ds_testkit.swift"]

# 検査のバイナリ: 名前 → ビルドに使うファイル
BINARIES = {
    "transfer_test": ["downloads-shelf/TransferFiles.swift", "tests/transfer_test.swift"],
    "transfer_more_test": FULL + ["tests/transfer_more_test.swift"],
    "rename_fuzz": ["downloads-shelf/RenameFile.swift", "tests/rename_fuzz.swift"],
    "rename_more_test": FULL + ["tests/rename_more_test.swift"],
    "shelf_logic_test": FULL + ["tests/shelf_logic_test.swift"],
}
# 対象 → (ファイル, その変異で回す検査)
TARGETS = {
    "TF": ("downloads-shelf/TransferFiles.swift", ["transfer_test", "transfer_more_test", "shelf_logic_test"]),
    "RF": ("downloads-shelf/RenameFile.swift", ["rename_fuzz", "rename_more_test", "transfer_more_test"]),
    "quote": ("downloads-shelf/ShelfLogic.swift", ["shelf_logic_test"]),
    "SL": ("downloads-shelf/ShelfLogic.swift", ["shelf_logic_test"]),   # ShelfLogic 全体 (quote はその一部)
}

STRING = re.compile(r'"(?:\\.|[^"\\])*"')


def code_spans(line):
    """コメントと文字列を除いた、変異を入れてよい範囲 [(start, end)]"""
    strings = [m.span() for m in STRING.finditer(line)]
    end = len(line)
    i = 0
    while True:
        j = line.find("//", i)
        if j < 0:
            break
        if not any(a <= j < b for a, b in strings):
            end = j
            break
        i = j + 2
    spans, pos = [], 0
    for a, b in strings:
        if a >= end:
            break
        if a > pos:
            spans.append((pos, a))
        pos = b
    if pos < end:
        spans.append((pos, end))
    return spans, strings


SWAPS = [
    (r" == ", " != ", "== → !="), (r" != ", " == ", "!= → =="),
    (r" < ", " <= ", "< → <="), (r" <= ", " < ", "<= → <"),
    (r" > ", " >= ", "> → >="), (r" >= ", " > ", ">= → >"),
    (r" && ", " || ", "&& → ||"), (r" \|\| ", " && ", "|| → &&"),
    (r"\btrue\b", "false", "true → false"), (r"\bfalse\b", "true", "false → true"),
    (r"\bcontinue\b", "break", "continue → break"),
    (r"\.skipped\(", ".failed(", ".skipped → .failed"), (r"\.failed\(", ".skipped(", ".failed → .skipped"),
    (r"return \.done\(candidate\)", 'return .skipped("")', ".done → .skipped"),
    (r"return \.unchanged", 'return .failed("")', ".unchanged → .failed"),
    (r"return \.renamed\(dst\)", "return .unchanged", ".renamed → .unchanged"),
    (r"return nil\b", 'return ""', "return nil → \"\""),
    (r"\.resolvingSymlinksInPath\(\)", "", "resolvingSymlinksInPath を外す"),
    (r"\.standardizedFileURL", "", "standardizedFileURL を外す"),
    (r"UInt32\(RENAME_EXCL\)", "0", "RENAME_EXCL を外す"),
]
INT = re.compile(r"(?<![\w.])(0x[0-9A-Fa-f]+|\d+)(?![\w.])")


def mutants_for_line(text, lineno, allow_strings):
    out = []
    spans, strings = code_spans(text)

    def inside(a, b):
        return any(s <= a and b <= e for s, e in spans)

    for pat, rep, label in SWAPS:
        for m in re.finditer(pat, text):
            if inside(*m.span()):
                out.append((label, text[:m.start()] + re.sub(pat, rep, m.group(0)) + text[m.end():]))
    # 戻り値の文字列を nil に (renameInvalidReason)
    for m in re.finditer(r'return ("(?:\\.|[^"\\])*")', text):
        if inside(m.start(), m.start() + 6):
            out.append(('return "…" → nil', text[:m.start()] + "return nil" + text[m.end():]))
    for m in INT.finditer(text):
        if not inside(*m.span()) or text[max(0, m.start() - 2):m.start()] == "0o":
            continue
        v = int(m.group(1), 0)
        for d in (1, -1):
            nv = v + d
            if nv < 0:
                continue
            s = hex(nv) if m.group(1).startswith("0x") else str(nv)
            out.append((f"{m.group(1)} → {s}", text[:m.start()] + s + text[m.end():]))
    # if / guard の条件の否定 (let / case / var の束縛は除く)
    m = re.match(r"^(\s*(?:\} else )?if )(?!let |case |var )(.+?)( \{.*)$", text)
    if m and inside(m.start(2), m.end(2)):
        out.append(("if の条件を否定", f"{m.group(1)}!({m.group(2)}){m.group(3)}"))
    m = re.match(r"^(\s*guard )(?!let |case |var )(.+?)( else .*)$", text)
    if m and inside(m.start(2), m.end(2)):
        out.append(("guard の条件を否定", f"{m.group(1)}!({m.group(2)}){m.group(3)}"))
    # guard / 早期 return の 1 行を消す
    if re.match(r"^\s*guard .* else \{ return .*\}\s*$", text) or re.match(r"^\s*if .*\{ return .*\}\s*$", text):
        out.append(("この 1 行を消す", ""))
    if allow_strings:
        for a, b in strings:
            if text[a:b] != '""':
                out.append((f"文字列 {text[a:b]} → \"\"", text[:a] + '""' + text[b:]))
    return [(lineno, label, new) for label, new in out]


def quote_lines(lines):
    """ShelfLogic.swift の shellQuote / droppedPathsText の行番号"""
    keep = set()
    for i, l in enumerate(lines):
        if re.match(r"^func (shellQuote|droppedPathsText)\b", l):
            depth, j = 0, i
            while True:   # 括弧が閉じるまで (文字列の中の括弧は数えない)
                code = STRING.sub('""', lines[j])
                depth += code.count("{") - code.count("}")
                keep.add(j + 1)
                if depth <= 0:
                    break
                j += 1
    return keep


def all_mutants(target):
    path, _ = TARGETS[target]
    lines = open(os.path.join(ROOT, path), encoding="utf-8").read().split("\n")
    only = quote_lines(lines) if target == "quote" else None
    out = []
    for i, l in enumerate(lines):
        n = i + 1
        if only is not None and n not in only:
            continue
        if l.strip().startswith("//") or l.strip().startswith("import ") or not l.strip():
            continue
        out += mutants_for_line(l, n, allow_strings=(target == "quote"))
    return path, lines, out


def chmod_rm(d):
    for dp, dns, fns in os.walk(d):
        for x in dns + fns:
            try:
                os.chmod(os.path.join(dp, x), 0o777, follow_symlinks=False)
            except OSError:
                pass
    shutil.rmtree(d, ignore_errors=True)


def build(work, name, opt):
    out = os.path.join(work, "bin-" + name)
    r = subprocess.run(["swiftc", opt, "-parse-as-library", "-o", out] + [os.path.join(work, f) for f in BINARIES[name]],
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return out if r.returncode == 0 else None


FAIL_ID = re.compile(r"^FAIL \[(.+?)\]")


def attach_xvol(work):
    """別ボリュームへの移動の検査用に、run.sh と同じ 8MB の APFS イメージを付ける (変異ごとに別。並行で回すため)"""
    dmg, mnt = os.path.join(work, "x.dmg"), os.path.join(work, "xvol")
    os.makedirs(mnt, exist_ok=True)
    quiet = dict(stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if subprocess.run(["hdiutil", "create", "-size", "8m", "-fs", "APFS", "-volname", "dsxvol", "-quiet", dmg], **quiet).returncode != 0:
        return None
    if subprocess.run(["hdiutil", "attach", "-nobrowse", "-noverify", "-mountpoint", mnt, dmg], **quiet).returncode != 0:
        return None
    return mnt


def detach_xvol(mnt):
    if mnt:
        subprocess.run(["hdiutil", "detach", mnt, "-quiet", "-force"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run(binary, work, timeout, fuzz_n):
    tmp = os.path.join(work, "tmp")
    os.makedirs(tmp, exist_ok=True)
    env = dict(os.environ, TMPDIR=tmp + "/", FUZZ_N=str(fuzz_n), FUZZ_SHOW="1000")
    env.pop("DS_XVOL", None)
    xvol = attach_xvol(work) if binary.endswith("transfer_more_test") else None
    if xvol:
        env["DS_XVOL"] = xvol
    t0 = time.time()
    # 作業フォルダは変異ごとの一時フォルダ (引用の変異で検査の中の命令が漏れても、リポジトリに物を作らない)
    env["HOME"] = tmp
    p = subprocess.Popen([binary], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env, start_new_session=True, cwd=tmp)
    try:
        out, _ = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        p.communicate()
        detach_xvol(xvol)
        return "timeout", set(), time.time() - t0
    detach_xvol(xvol)
    ids = set()
    for line in out.decode("utf-8", "replace").splitlines():
        m = FAIL_ID.match(line)
        if m:
            ids.add(m.group(1))
        elif line.startswith("FAIL"):
            # transfer_test / rename_fuzz の形式。行番号か「#」を目印にする
            lm = re.search(r"\(line (\d+)\)", line)
            ids.add("line " + lm.group(1) if lm else "fuzz")
    status = "ok" if p.returncode == 0 else ("crash" if p.returncode < 0 else "fail")
    return status, ids, time.time() - t0


def prepare(work, mutate=None):
    os.makedirs(os.path.join(work, "downloads-shelf"))
    os.makedirs(os.path.join(work, "tests"))
    for f in SHELF:
        shutil.copy(os.path.join(ROOT, "downloads-shelf", f), os.path.join(work, "downloads-shelf", f))
    for f in TESTS:
        shutil.copy(os.path.join(ROOT, "tests", f), os.path.join(work, "tests", f))
    if mutate:
        path, lines, lineno, new = mutate
        ls = list(lines)
        ls[lineno - 1] = new
        open(os.path.join(work, path), "w", encoding="utf-8").write("\n".join(ls))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", default="TF,RF,quote")
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--fuzz-n", type=int, default=60)
    ap.add_argument("--opt", default="-O")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--only", default=None, help="この行の変異だけ (カンマ区切りで複数)")
    args = ap.parse_args()
    targets = args.target.split(",")
    only = {int(x) for x in args.only.split(",")} if args.only else None

    plan = []
    for t in targets:
        path, lines, ms = all_mutants(t)
        for lineno, label, new in ms:
            if only is None or lineno in only:
                plan.append((t, path, lines, lineno, label, new))
    print(f"変異 {len(plan)} 個 (対象 {', '.join(targets)})", flush=True)
    if args.list:
        for t, path, _, lineno, label, new in plan:
            print(f"  {t} {os.path.basename(path)}:{lineno} {label}: {new.strip()}")
        return

    # 基準: 変異なしで落ちる検査 (既知のバグ) と所要時間
    base_dir = tempfile.mkdtemp(prefix="mut-base-")
    prepare(base_dir)
    baseline = {}
    needed = sorted({b for t in targets for b in TARGETS[t][1]})
    for b in needed:
        exe = build(base_dir, b, args.opt)
        if not exe:
            print(f"基準のビルドに失敗: {b}")
            sys.exit(2)
        status, ids, secs = run(exe, base_dir, 600, args.fuzz_n)
        if status in ("timeout", "crash"):
            print(f"基準の {b} が {status}")
            sys.exit(2)
        baseline[b] = (ids, secs)
        print(f"  基準 {b}: {secs:.1f} 秒, 元から落ちる検査 {len(ids)} 件", flush=True)
    chmod_rm(base_dir)

    def one(item):
        t, path, lines, lineno, label, new = item
        work = tempfile.mkdtemp(prefix="mut-")
        try:
            prepare(work, (path, lines, lineno, new))
            for b in TARGETS[t][1]:
                exe = build(work, b, args.opt)
                if not exe:
                    return item, "stillborn", b
                status, ids, _ = run(exe, work, baseline[b][1] * 3 + 20, args.fuzz_n)
                if status in ("timeout", "crash"):
                    return item, "killed", f"{b}: {status}"
                new_fail = ids - baseline[b][0]
                if new_fail:
                    return item, "killed", f"{b}: {sorted(new_fail)[0]}"
            return item, "survived", ""
        finally:
            chmod_rm(work)

    results = []
    with cf.ThreadPoolExecutor(max_workers=args.jobs) as ex:
        for k, (item, verdict, why) in enumerate(ex.map(one, plan), 1):
            t, path, _, lineno, label, new = item
            results.append((item, verdict, why))
            print(f"[{k}/{len(plan)}] {verdict:9s} {os.path.basename(path)}:{lineno} {label}  {why}", flush=True)

    print("\n== ミューテーションの結果 ==")
    for t in targets:
        rs = [r for r in results if r[0][0] == t]
        killed = sum(1 for r in rs if r[1] == "killed")
        surv = sum(1 for r in rs if r[1] == "survived")
        still = sum(1 for r in rs if r[1] == "stillborn")
        score = 100.0 * killed / (killed + surv) if killed + surv else 0
        print(f"  {t}: 検出 {killed} / 見逃し {surv} / ビルド不可 {still}  検出率 {score:.1f}%")
    surv = [r for r in results if r[1] == "survived"]
    if surv:
        print("\n見逃した変異:")
        for (t, path, lines, lineno, label, new), _, _ in surv:
            print(f"  {os.path.basename(path)}:{lineno} {label}\n      元: {lines[lineno - 1].strip()}\n      変: {new.strip() or '(行を削除)'}")


if __name__ == "__main__":
    main()
