"""setup.sh のテスト (python3 -I で動かす)。

root にはならず、/etc にも触らない。setup.sh 本体はそのまま /bin/sh で動かし、
/etc を書き換える外のコマンド (id mkdir chown chmod find install rm visudo) だけを PATH の前に置いた
身代わり (shim) にすり替えて、何をしようとしたかを記録する。visudo の身代わりは一時ファイルに対して
本物の `visudo -cf` を動かし、文法だけを確かめる (root 不要)。さらに sandbox-exec で /etc への書き込みを禁じる。

sudoers の規則の照合は sudo と同じ fnmatch(3) をフラグ 0 で呼んで確かめる
(sudo plugins/sudoers/match_command.c の command_args_match: sudoedit 以外は flags = 0 で
fnmatch(sudoers_args, user_args, flags))。規則の引数がどこで切れるかは sudo の字句規則
(plugins/sudoers/toke.l の GOTCMND: `[#:\\,=\\r\\n]` で引数が終わる、`\\[:\\\\,= \\t#]` は \\ を外す、
`\\[*?[]!^]` はそのまま fnmatch へ) をなぞって読む。

出力は Swift 側と同じ "RESULT<TAB>PASS|FAIL<TAB>機能<TAB>種類<TAB>名前"。
"""
import ctypes
import ctypes.util
import os
import random
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SETUP = os.path.join(os.path.dirname(HERE), "setup.sh")
SEED = int(os.environ.get("FUZZ_SEED", "20261219"))
SHELL_N = int(os.environ.get("SHELL_N", "40"))
USER = "alice"
BIN = "/opt/homebrew/bin/openfortivpn"
DIR = "/etc/fortivpn-menu"
SANDBOX = '(version 1)(allow default)(deny file-write* (subpath "/private/etc") (subpath "/etc"))'

MSG_ROOT = "管理者権限で実行してください\n"
MSG_NAME = "名前に空白や記号 , : = \\ \" ' * ? [ ] # は使えません: "
MSG_PASSWORD = "設定ファイルにパスワードを書かないでください (キーチェーンに保存します): "

_libc = ctypes.CDLL(ctypes.util.find_library("c"))
_libc.fnmatch.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]


def fnmatch0(pattern, s):
    """sudo と同じ fnmatch(3)、フラグ 0。一致なら True"""
    return _libc.fnmatch(pattern.encode(), s.encode(), 0) == 0


def sudoers_args(line):
    """sudoers の 1 行から、sudo が照合に使う引数の文字列を取り出す (toke.l の GOTCMND をなぞる)。
    コマンドの後ろを読み、# : , = 改行で終わる。空白で区切った語を 1 つの空白でつなぐ"""
    head = "NOPASSWD: " + BIN
    i = line.index(head) + len(head)
    words, cur, s = [], "", line[i:]
    j = 0
    while j < len(s):
        c = s[j]
        if c == "\\" and j + 1 < len(s) and s[j + 1] in ":\\,= \t#":
            cur += s[j + 1]; j += 2; continue
        if c == "\\" and j + 1 < len(s) and s[j + 1] in "*?[]!^":
            cur += s[j:j + 2]; j += 2; continue
        if c in "#:,=\r\n":
            break
        if c in " \t":
            if cur:
                words.append(cur); cur = ""
            j += 1; continue
        cur += c; j += 1
    if cur:
        words.append(cur)
    return " ".join(words)


def glob_is_literal(p):
    """fnmatch (フラグ 0) で自分自身の文字列 1 つにしか当たらない形か (\\ で逃がしていない * ? と、閉じる [ ] が無い)"""
    j = 0
    while j < len(p):
        c = p[j]
        if c == "\\":
            j += 2; continue
        if c in "*?":
            return False
        if c == "[":
            k = j + 1
            if k < len(p) and p[k] in "!^":
                k += 1
            if k < len(p) and p[k] == "]":
                k += 1
            if p.find("]", k) != -1:
                return False
        j += 1
    return True


SHIM_LOG = r'''#!/bin/sh
# 身代わり: 呼ばれた名前と引数を記録する
{ printf '%s' "$(basename "$0")"; for a do printf '\037%s' "$a"; done; printf '\036'; } >> "$SHIM_LOG"
'''
SHIMS = {
    "id": SHIM_LOG + r'''
if [ "$1" = -u ]; then echo "${FAKE_UID:-0}"; exit 0; fi
[ "$1" = "$FAKE_KNOWN_USER" ]
''',
    "mkdir": SHIM_LOG, "chown": SHIM_LOG, "chmod": SHIM_LOG, "find": SHIM_LOG,
    "install": SHIM_LOG + r'''
# 入れようとした中身を取っておく (最後から 2 つ目が元、最後が置き先)
for a do src=$dst; dst=$a; done
/bin/cp "$src" "$CAPTURE/$(basename "$dst")"
''',
    "rm": SHIM_LOG + r'''
for a do case "$a" in /etc*|/private/etc*) exit 0 ;; esac; done
exec /bin/rm "$@"
''',
    "visudo": SHIM_LOG + r'''
for a do f=$a; done
case "$f" in /etc*|/private/etc*) echo "visudo shim: /etc は見ない" >&2; exit 99 ;; esac
/bin/cp "$f" "$CAPTURE/checked-sudoers"
[ -z "$FAKE_VISUDO_FAIL" ] || exit 1
exec /usr/sbin/visudo "$@"
''',
}


class Run:
    def __init__(self, status, out, err, calls, capture):
        self.status, self.out, self.err, self.calls, self.capture = status, out, err, calls, capture

    def names(self):
        """呼んだコマンドの名前の並び (一時フォルダを消すだけの rm は除く)"""
        return [c[0] for c in self.calls if c[0] != "rm" or any(a.startswith("/etc") for a in c[1:])]

    def installed(self, name):
        p = os.path.join(self.capture, name)
        return open(p, encoding="utf-8", errors="surrogateescape").read() if os.path.exists(p) else None

    def touched_etc(self):
        """/etc の中身を変えようとした呼び出し (find -delete / install / rm)"""
        return [c for c in self.calls if c[0] in ("find", "install") or (c[0] == "rm" and any(a.startswith("/etc") for a in c[1:]))]


_CLEANUP = []


def run_setup(confs, user=USER, extra_args=None, env_extra=None, known_user=USER, uid="0"):
    """confs: [(ファイル名, 中身)]。一時フォルダに置いて setup.sh に渡す"""
    root = tempfile.mkdtemp(prefix="fortivpn-setup-test-")
    try:
        shim, src, capture = (os.path.join(root, d) for d in ("shim", "src", "capture"))
        for d in (shim, src, capture):
            os.mkdir(d)
        for name, body in SHIMS.items():
            p = os.path.join(shim, name)
            with open(p, "w") as f:
                f.write(body)
            os.chmod(p, 0o755)
        paths = []
        for i, (name, body) in enumerate(confs):
            d = os.path.join(src, str(i))
            os.mkdir(d)
            p = os.path.join(d, name)
            with open(p, "w", encoding="utf-8") as f:
                f.write(body)
            paths.append(p)
        log = os.path.join(root, "log")
        env = {"PATH": shim + ":/usr/bin:/bin", "SHIM_LOG": log, "CAPTURE": capture, "FAKE_KNOWN_USER": known_user,
               "FAKE_UID": uid, "TMPDIR": root + "/", "HOME": root}
        env.update(env_extra or {})
        args = [user] + paths if extra_args is None else extra_args
        p = subprocess.run(["/usr/bin/sandbox-exec", "-p", SANDBOX, "/bin/sh", SETUP] + args,
                           env=env, capture_output=True, timeout=30)
        calls = []
        if os.path.exists(log):
            raw = open(log, "rb").read().decode("utf-8", "surrogateescape")
            calls = [r.split("\x1f") for r in raw.split("\x1e") if r]
        # 中身は呼び出し後に読むので、Run に渡す前に capture を退避する
        keep = tempfile.mkdtemp(prefix="fortivpn-setup-cap-")
        _CLEANUP.append(keep)
        shutil.rmtree(keep)
        shutil.copytree(capture, keep)
        return Run(p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace"), calls, keep)
    finally:
        shutil.rmtree(root, ignore_errors=True)


def rule(name):
    return f"{USER} ALL=(root) NOPASSWD: {BIN} -c {DIR}/{name}\n"


# MARK: 小さな枠組み

TESTS = []


def test(feature, kind, name, pinned=False, defect=None):
    def deco(fn):
        n = name + (" [現状仕様として固定]" if pinned else "") + (f" [欠陥 {defect}]" if defect else "")
        TESTS.append((feature, kind, n, fn))
        return fn
    return deco


class Check:
    def __init__(self):
        self.failures = []

    def eq(self, actual, expected, msg=""):
        if actual != expected:
            self.failures.append(f"{msg} 期待 {expected!r} / 実際 {actual!r}")

    def ok(self, cond, msg):
        if not cond:
            self.failures.append(msg)


F = "setup.sh"
NORMAL_CONF = "host = h\nport = 443\nusername = u\nset-dns = 0\npppd-use-peerdns = 0\n"


def assert_rejected_untouched(c, r, msg_prefix, label):
    c.eq(r.status, 1, f"{label} 終了コード")
    c.ok(r.err.startswith(msg_prefix), f"{label} メッセージ: {r.err!r}")
    c.eq(r.touched_etc(), [], f"{label} /etc を変えようとした")
    c.ok("mkdir" not in r.names(), f"{label} mkdir まで進んだ")


@test(F, "同値分割", "ふつうの 2 件: 設定を 644 で入れ、1 件 1 行の sudoers を 440 で入れる")
def _(c):
    r = run_setup([("tokyo.conf", NORMAL_CONF), ("東京.conf", NORMAL_CONF)])
    c.eq(r.status, 0)
    c.eq(r.err, "")
    c.eq(r.installed("fortivpn-menu"), rule("tokyo.conf") + rule("東京.conf"))
    c.eq(r.installed("tokyo.conf"), NORMAL_CONF)
    c.eq(r.installed("東京.conf"), NORMAL_CONF)
    c.eq({tuple(x[1:6]) for x in r.calls if x[0] == "install"}, {("-o", "root", "-g", "wheel", "-m")})
    modes = [(c2[6], os.path.basename(c2[-1])) for c2 in r.calls if c2[0] == "install"]
    c.eq(modes, [("644", "tokyo.conf"), ("644", "東京.conf"), ("440", "fortivpn-menu")])
    dests = [c2[-1] for c2 in r.calls if c2[0] == "install"]
    c.eq(dests, [f"{DIR}/tokyo.conf", f"{DIR}/東京.conf", "/etc/sudoers.d/fortivpn-menu"])


@test(F, "状態遷移", "書き換えの順: sudoers を確かめる → フォルダ作成 → 古い設定を消す → 設定を入れる → sudoers を入れる (B9 の修正で確かめるのを先頭へ)")
def _(c):
    r = run_setup([("a.conf", NORMAL_CONF)])
    c.eq(r.names(), ["id", "id", "visudo", "mkdir", "chown", "chmod", "find", "install", "install"])
    c.eq([x for x in r.calls if x[0] == "find"], [["find", DIR, "-maxdepth", "1", "-name", "*.conf", "-type", "f", "-delete"]])


@test(F, "境界値", "設定ファイル 0 件: 古い設定と sudoers を消すだけ")
def _(c):
    r = run_setup([])
    c.eq(r.status, 0)
    c.eq(r.names(), ["id", "id", "mkdir", "chown", "chmod", "find", "rm"])
    c.eq([x for x in r.calls if x[0] == "rm" and x[-1].startswith("/etc")], [["rm", "-f", "/etc/sudoers.d/fortivpn-menu"]])
    c.eq(r.installed("fortivpn-menu"), None)


@test(F, "異常系", "root でなければ何もせず終わる")
def _(c):
    r = run_setup([("a.conf", NORMAL_CONF)], uid="501")
    c.eq(r.status, 1)
    c.eq(r.err, MSG_ROOT)
    c.eq(r.names(), ["id"])


@test(F, "異常系", "引数なし・知らないユーザーは何もせず終わる")
def _(c):
    r = run_setup([], extra_args=[])
    c.eq(r.status, 1)
    c.ok(r.err.startswith("使い方: sudo "), r.err)
    c.eq(r.touched_etc(), [])
    r = run_setup([("a.conf", NORMAL_CONF)], user="bob")
    c.eq(r.status, 1)
    c.eq(r.err, "ユーザーがいません: bob\n")
    c.eq(r.touched_etc(), [])


@test(F, "同値分割", "拡張子が .conf でなければ弾く (何も変えない)")
def _(c):
    for n in ["a.txt", "a.conf.bak", "a.CONF", "conf"]:
        r = run_setup([(n, NORMAL_CONF)])
        assert_rejected_untouched(c, r, "拡張子 .conf にしてください: ", n)


@test(F, "境界値", "拡張子だけ (.conf) の名前は通る", pinned=True)
def _(c):
    r = run_setup([(".conf", NORMAL_CONF)])
    c.eq(r.status, 0)
    c.eq(r.installed("fortivpn-menu"), rule(".conf"))


@test(F, "同値分割", "名前の禁止文字 (空白 タブ 改行 VT FF CR , : = \\ \" ' * ?) はそれぞれ弾く (何も変えない)")
def _(c):
    for ch in [" ", "\t", "\n", "\v", "\f", "\r", ",", ":", "=", "\\", "\"", "'", "*", "?"]:
        r = run_setup([(f"a{ch}b.conf", NORMAL_CONF)])
        assert_rejected_untouched(c, r, MSG_NAME, repr(ch))


@test(F, "同値分割", "全角空白・NEL・U+2028 は setup.sh では弾かない (C ロケールの [[:space:]] に入らない。アプリ側では弾く)", pinned=True)
def _(c):
    for ch in ["　", "\u0085", " "]:
        r = run_setup([(f"a{ch}b.conf", NORMAL_CONF)])
        c.eq(r.status, 0, repr(ch))
        c.eq(r.installed("fortivpn-menu"), rule(f"a{ch}b.conf"), repr(ch))


@test(F, "同値分割", "設定ファイルに password = があれば弾く (大文字小文字・前の空白を問わない)")
def _(c):
    for body in ["password = x\n", "  Password=x\n", "host = h\n\tPASSWORD =x\n"]:
        r = run_setup([("a.conf", body)])
        assert_rejected_untouched(c, r, MSG_PASSWORD, repr(body))


@test(F, "同値分割", "コメントの password・別名の項目は通す。中身の項目は選別しない", pinned=True)
def _(c):
    body = "# password = x\npasswordx = 1\notp-password = y\npppd-plugin = /tmp/x.so\n"
    r = run_setup([("a.conf", body)])
    c.eq(r.status, 0)
    c.eq(r.installed("a.conf"), body)


@test(F, "デシジョンテーブル", "確認の順: 拡張子 → 名前 → パスワード。1 件でもだめなら全体を何も変えずに止める")
def _(c):
    cases = [
        ([("a b.txt", "password=1\n")], "拡張子 .conf にしてください: "),
        ([("a,b.conf", "password=1\n")], MSG_NAME),
        ([("ab.conf", "password=1\n")], MSG_PASSWORD),
        ([("good.conf", NORMAL_CONF), ("ba d.conf", NORMAL_CONF)], MSG_NAME),
        ([("good.conf", NORMAL_CONF), ("bad.txt", NORMAL_CONF)], "拡張子 .conf にしてください: "),
    ]
    for confs, prefix in cases:
        r = run_setup(confs)
        assert_rejected_untouched(c, r, prefix, repr([n for n, _ in confs]))


# MARK: sudoers の規則がちょうど 1 つの設定ファイルにだけ当たること (setup.sh の「完全一致で 1 行ずつ許す」)

def rule_check(c, name, label):
    """setup.sh が名前を受け付けたなら、規則は自分の設定ファイル 1 つだけに当たらなければならない"""
    r = run_setup([(name, NORMAL_CONF)])
    sudoers = r.installed("fortivpn-menu")
    if r.status != 0 or sudoers is None:
        # 弾いたなら、何も変えていないこと
        c.eq(r.touched_etc(), [], f"{label}: 弾いたのに /etc を変えようとした")
        return r
    want = f"-c {DIR}/{name}"
    got = sudoers_args(sudoers)
    c.eq(got, want, f"{label}: sudo が読む引数が切れている/変わっている")
    c.ok(fnmatch0(got, want), f"{label}: 規則が自分の設定ファイルに当たらない ({got!r})")
    c.ok(glob_is_literal(got), f"{label}: 規則にワイルドカードが効いていて他のパスにも当たる ({got!r})")
    return r


@test(F, "セキュリティ", "名前に [!x] を使っても /etc の外の設定ファイルに当たる規則にならない (..[!x]..[!x]tmp[!x]evil → ../../tmp/evil.conf)")
def _(c):
    name = "..[!x]..[!x]tmp[!x]evil.conf"
    r = run_setup([(name, NORMAL_CONF)])
    sudoers = r.installed("fortivpn-menu")
    if r.status != 0 or sudoers is None:
        c.eq(r.touched_etc(), [], "弾いたのに /etc を変えようとした")
        return
    pat = sudoers_args(sudoers)
    c.eq(fnmatch0(pat, f"-c {DIR}/../../tmp/evil.conf"), False, "利用者が書ける /tmp/evil.conf を root で読ませる規則になっている")
    c.eq(fnmatch0(pat, f"-c {DIR}/{name}"), True, "自分の設定ファイルに当たらない")


@test(F, "セキュリティ", "名前の [ ] [! ] で、他の名前の設定ファイルに当たり自分に当たらない規則にならない (a[bc] → ab.conf)")
def _(c):
    for name in ["a[bc].conf", "a[!z].conf", "x[a-z].conf"]:
        rule_check(c, name, name)


@test(F, "セキュリティ", "名前の # で規則の引数が切れない (a#b が -c /etc/fortivpn-menu/a までしか見ない規則にならない)")
def _(c):
    rule_check(c, "a#b.conf", "a#b.conf")


@test(F, "同値分割", "[ や ] や ! が 1 つだけなら fnmatch でも文字そのもの")
def _(c):
    for name in ["a!b.conf", "a^b.conf", "a(b).conf", "a{b}.conf", "a$b.conf", "a~b.conf"]:
        rule_check(c, name, name)


@test(F, "性質", "アプリが受け付ける名前なら、setup.sh は弾く (何も変えない) か、ちょうど 1 つの設定ファイルにだけ当たる規則を作る")
def _(c):
    rnd = random.Random(SEED ^ 7)
    pool = list("abcXYZ019.-_[]!#^$(){}~@%+&;|<>") + ["é", "東"]
    for _ in range(SHELL_N):
        name = "".join(rnd.choice(pool) for _ in range(rnd.randint(1, 8))) + ".conf"
        before = len(c.failures)
        rule_check(c, name, name)
        if len(c.failures) > before:
            return


@test(F, "セキュリティ", "名前の [ ] # は setup.sh が最初に弾き、/etc には触れない (S1/S2 の修正後。以前 visudo の文法エラーになった a#1 も含む)")
def _(c):
    for name in ["a#1.conf", "a#b.conf", "a[bc].conf", "a]b.conf", "..[!x]..[!x]tmp[!x]evil.conf"]:
        r = run_setup([(name, NORMAL_CONF)])
        c.eq(r.status, 1, f"{name}: 弾くはず")
        c.ok("使えません" in r.err, f"{name}: 名前の確認で弾くはず: {r.err!r}")
        c.eq(r.touched_etc(), [], f"{name}: 弾いたのに /etc を変えようとした")


@test(F, "異常系", "visudo が失敗したら /etc は元のまま (どの名前でも)")
def _(c):
    r = run_setup([("a.conf", NORMAL_CONF)], env_extra={"FAKE_VISUDO_FAIL": "1"})
    c.eq(r.status, 1)
    c.eq([x[0] for x in r.touched_etc()], [], "sudoers を確かめる前に /etc の設定を消して入れ替えた")
    c.ok(r.installed("fortivpn-menu") is None, "壊れた sudoers を入れた")


@test(F, "異常系", "visudo が失敗したら壊れた sudoers は入れない")
def _(c):
    r = run_setup([("a.conf", NORMAL_CONF)], env_extra={"FAKE_VISUDO_FAIL": "1"})
    c.eq(r.status, 1)
    c.eq(r.installed("fortivpn-menu"), None)
    c.eq(r.names()[-1], "visudo")


def main():
    if os.geteuid() == 0:
        print("root では動かさない (setup.sh の身代わりが外れたとき /etc に触れるため)", file=sys.stderr)
        return 2
    flt = os.environ.get("TEST_FILTER")
    failed = 0
    for feature, kind, name, fn in TESTS:
        if flt and flt not in name and flt not in feature:
            continue
        c = Check()
        try:
            fn(c)
        except Exception as e:  # noqa: BLE001 テスト自体の失敗も 1 件の失敗として数える
            c.failures.append(f"例外: {e!r}")
        ok = not c.failures
        print(f"RESULT\t{'PASS' if ok else 'FAIL'}\t{feature}\t{kind}\t{name}")
        if not ok:
            failed += 1
            for m in c.failures[:5]:
                print(f"    {m}")
    for d in _CLEANUP:
        shutil.rmtree(d, ignore_errors=True)
    print(f"\nsetup.sh: 合計 {len(TESTS)} 件 / 失敗 {failed} 件 (FUZZ_SEED={SEED} SHELL_N={SHELL_N})")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
