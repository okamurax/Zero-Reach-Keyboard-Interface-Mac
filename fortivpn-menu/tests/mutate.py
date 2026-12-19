"""FortiVPNCore.swift のミューテーションテスト (python3 -I tests/mutate.py)。

本物の FortiVPNCore.swift は読むだけで書き換えない。一時フォルダに写しを作り、1 か所だけ変えて
テスト一式と一緒にビルドし、動かす。変える前に通っていたテストが 1 件でも落ちれば「検出」、
全部通れば「生存」。ビルドできない変更は数えない。
環境変数: MUT_JOBS (同時に動かす数) MUT_FILTER (行番号か演算子名の一部で絞る) と FUZZ_N / SHELL_N / FUZZ_SEED
"""
import concurrent.futures
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
CORE = os.path.join(ROOT, "FortiVPNCore.swift")
TESTS = ["TestKit.swift", "SiteTests.swift", "ValidationTests.swift", "TunnelTests.swift", "ScriptTests.swift", "main.swift"]
SDK = "/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk"
TIMEOUT = 180

STR = r'"(?:[^"\\]|\\.)*"'

# (名前, 正規表現, 置き換え)。置き換えは関数でもよい。1 つの一致ごとに 1 つの変異を作る
OPERATORS = [
    ("==→!=", r"(?<![=!<>])==(?!=)", "!="),
    ("!=→==", r"!=", "=="),
    ("<→<=", r"(?<=\s)<(?=\s)", "<="),
    ("&&→||", r"&&", "||"),
    ("||→&&", r"\|\|", "&&"),
    ("true→false", r"\btrue\b", "false"),
    ("false→true", r"\bfalse\b", "true"),
    ("!を外す", r"!(?=[A-Za-z_(])", ""),
    ("isEmpty を反転", r"\.isEmpty\b", ".isEmpty == false"),
    ("hasPrefix→contains", r"\.hasPrefix\(", ".contains("),
    ("65535→65534", r"\b65535\b", "65534"),
    ("65535→65536", r"\b65535\b", "65536"),
    ("1...→0...", r"\b1\.\.\.", "0..."),
    ("1...→2...", r"\b1\.\.\.", "2..."),
    ("置き換えを消す", r"\.replacingOccurrences\(of: " + STR + r", with: " + STR + r"\)", ""),
    ("whitespaces→whitespacesAndNewlines", r"\.whitespaces\b(?!And)", ".whitespacesAndNewlines"),
    ("whitespacesAndNewlines→whitespaces", r"\.whitespacesAndNewlines\b", ".whitespaces"),
    ("newlines→whitespaces", r"from: \.newlines\b", "from: .whitespaces"),
    ("%02x→%x", r'"%02x"', '"%x"'),
    ("dropLast(5)→dropLast(4)", r"dropLast\(5\)", "dropLast(4)"),
    ("sorted を消す", r"\.sorted\(\)", ""),
    ("sort を消す", r"sites\.sort \{[^}]*\}", ""),
    ("append を消す", r"sites\.append\(site\)", ""),
    ("代入を消す", r"\bs\.(?:host|port|username|trustedCert|name|state|lastError) = [^\n]+", "_ = 0"),
    ("return authFailed→false", r"return authFailed", "return false"),
    ("state の行き先を変える", r"s\.state = \.(up|down|connecting)", lambda m: "s.state = ." + {"up": "connecting", "down": "connecting", "connecting": "down"}[m.group(1)]),
    ("区切りを変える (改行→空白)", r"\\\.isNewline", "\\.isWhitespace"),
    ("空白の判定を変える", r'contains\(" "\)', 'contains("  ")'),
    ("キーの文字列を変える", r'case "(host|port|username|trusted-cert)"', lambda m: f'case "{m.group(1)}x"'),
    ("判定の文字列を変える", r'"(Tunnel is up and running|ERROR:|a password is required|Could not authenticate|#|\.conf)"',
     lambda m: '"' + m.group(1)[:-1] + '"'),
    ("既定値を変える", r'var port = "443"', 'var port = ""'),
    ("trusted-cert を常に書く", r"if !trustedCert\.isEmpty \{ t \+= ", "if true { t += "),
    # 重複の確認 (B7): 大文字小文字を区別しない比較
    ("caseInsensitive を外す", r"options: \.caseInsensitive", "options: []"),
    # 出力の行まとめ (B3)
    ("LF の判定を変える", r"\$0 == 0x0A", "$0 == 0x0B"),
    ("CR の判定を変える", r"\$0 == 0x0D", "$0 == 0x0E"),
    ("lastIndex→firstIndex", r"\.lastIndex\(where:", ".firstIndex(where:"),
    ("貯めた分の切り詰めを消す", r"pending = Data\(pending\[cut\.\.\.\]\)", "_ = 0"),
    ("finish の後始末を消す", r"defer \{ pending = Data\(\) \}", ""),
    ("U+2028 などで区切らない", r"\.flatMap \{ outputLines\(\$0\)\.map\(String\.init\) \}", ".map { $0 }"),
]


def forbidden_set_mutants(text):
    """名前の禁止文字の組から 1 文字ずつ抜く"""
    lit = '",:=' + "\\\\" + '\\"' + "'*?/[]#" + '"'   # ファイルの中の ",:=\\\"'*?/[]#" そのもの
    i = text.find(lit)
    if i < 0:
        return []
    inner = lit[1:-1]
    parts, j = [], 0
    while j < len(inner):
        k = j + 2 if inner[j] == "\\" else j + 1
        parts.append(inner[j:k])
        j = k
    out = []
    for n, p in enumerate(parts):
        new = '"' + "".join(parts[:n] + parts[n + 1:]) + '"'
        out.append(("禁止文字を 1 つ抜く " + p, i, i + len(lit), new))
    return out


def code_spans(text):
    """コメントを除いたコードの範囲 (行ごとに // より前。ただし文字列の中の // は気にしない: このファイルには無い)"""
    spans, pos = [], 0
    for line in text.split("\n"):
        cut = line.find("//")
        code_len = len(line) if cut < 0 else cut
        spans.append((pos, pos + code_len))
        pos += len(line) + 1
    return spans


def mutants(text):
    spans = code_spans(text)
    in_code = lambda a, b: any(s <= a and b <= e for s, e in spans)  # noqa: E731
    out = []
    for name, pat, rep in OPERATORS:
        for m in re.finditer(pat, text):
            if not in_code(m.start(), m.end()):
                continue
            new = rep(m) if callable(rep) else rep
            if new == m.group(0):
                continue
            out.append((name, m.start(), m.end(), new))
    out += forbidden_set_mutants(text)
    return out


def line_of(text, pos):
    return text.count("\n", 0, pos) + 1


def func_of(text, pos):
    head = text[:pos]
    m = list(re.finditer(r"(?:func|var|struct|enum) (\w+)", head))
    return m[-1].group(1) if m else "?"


def build_and_run(work, core_text, env):
    os.makedirs(work, exist_ok=True)
    core = os.path.join(work, "FortiVPNCore.swift")
    assert os.path.realpath(core) != os.path.realpath(CORE)
    with open(core, "w", encoding="utf-8") as f:
        f.write(core_text)
    exe = os.path.join(work, "t")
    b = subprocess.run(["swiftc", "-Onone", "-swift-version", "5", "-o", exe, core] + [os.path.join(HERE, t) for t in TESTS],
                       env=env, capture_output=True, timeout=600)
    if b.returncode != 0:
        return None, "ビルド不可"
    try:
        r = subprocess.run([exe], env=env, capture_output=True, timeout=TIMEOUT)
    except subprocess.TimeoutExpired:
        return {}, "時間切れ"
    results = {}
    for line in r.stdout.decode("utf-8", "replace").split("\n"):
        p = line.split("\t")
        if len(p) == 5 and p[0] == "RESULT":
            results[p[4]] = p[1]
    note = "" if r.returncode in (0, 1) else f"異常終了 {r.returncode}"
    return results, note


def main():
    original = open(CORE, encoding="utf-8").read()
    env = dict(os.environ, SDKROOT=SDK)
    env.setdefault("FUZZ_N", "300")
    env.setdefault("SHELL_N", "8")
    tmp = tempfile.mkdtemp(prefix="fortivpn-mutate-")
    env["TMPDIR"] = tmp + "/"
    try:
        base, note = build_and_run(os.path.join(tmp, "base"), original, env)
        if base is None or note:
            print("元のままでビルド・実行できません:", note)
            return 2
        base_fail = {k for k, v in base.items() if v == "FAIL"}
        print(f"元のまま: {len(base)} 件、うち落ちるもの {len(base_fail)} 件 (直っていない欠陥)。これらは比べる対象から外す")
        ms = mutants(original)
        flt = os.environ.get("MUT_FILTER")
        if flt:
            want = flt.split(",")   # 変異の名前の一部か行番号。カンマ区切りで複数
            ms = [m for m in ms if any(w in m[0] or w == str(line_of(original, m[1])) for w in want)]
        print(f"変異 {len(ms)} 個")

        def one(i_m):
            i, (name, a, b, new) = i_m
            text = original[:a] + new + original[b:]
            res, note = build_and_run(os.path.join(tmp, f"m{i}"), text, env)
            shutil.rmtree(os.path.join(tmp, f"m{i}"), ignore_errors=True)
            if res is None:
                return (i, name, a, b, new, "ビルド不可", [])
            killers = [k for k, v in base.items() if v == "PASS" and res.get(k) != "PASS"]
            status = "検出" if killers or note else "生存"
            return (i, name, a, b, new, status + (f" ({note})" if note else ""), killers)

        jobs = int(os.environ.get("MUT_JOBS", str(max(1, (os.cpu_count() or 2) // 2))))
        with concurrent.futures.ThreadPoolExecutor(jobs) as ex:
            rows = sorted(ex.map(one, enumerate(ms)))
        killed = survived = invalid = 0
        for i, name, a, b, new, status, killers in rows:
            ln = line_of(original, a)
            frm = original[a:b].replace("\n", "\\n")
            label = f"L{ln} {func_of(original, a)}: {name}  「{frm}」→「{new}」"
            if status.startswith("ビルド不可"):
                invalid += 1
                continue
            if status.startswith("検出"):
                killed += 1
                print(f"  検出 {label}  ← {killers[0] if killers else status}")
            else:
                survived += 1
                print(f"  生存 {label}")
        valid = killed + survived
        print(f"\n変異 {len(ms)} 個: 検出 {killed} / 生存 {survived} / ビルド不可 {invalid}。"
              f"スコア {100.0 * killed / max(valid, 1):.1f}% (FUZZ_N={env['FUZZ_N']} SHELL_N={env['SHELL_N']})")
        return 0 if survived == 0 else 1
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
