"""karabiner.json の網羅的な検査。python3 -I tests/test_karabiner_spec.py で回す。

tests/test_karabiner.py (過去に壊れた操作の確認) の上に、次を足す:
  1. 判定表 — 88 個のマニピュレーターの出力を、アプリ (Finder / Chrome / draw.io / Parallels の VM 本体・
     Coherence のアプリ) × 押している修飾キー × 入力ソース の組で、期待値を書き下して確かめる。
     期待値は README の表から起こしたもの (karabiner.json から機械的に作ったものではない)
  2. 状態遷移 — F13・英数・スペース右・F13+C 2回・Cmd+C 2回・左Cmd 2回の、押す/離す順の重なり・
     時間切れ・取り消しと、途中と後の変数
  3. 性質 (乱数) — 広いキーの集合で押す/離す・アプリ切替・入力切替を流し、
     途中の不変条件 (変数と押しているキー・待ちの対応) / 参照の期待値と出力の一致 /
     全部離して待った後に変数・押しっぱなし・待ちが残らないこと
  4. 構造 — 動かしても当たらない設定、別のルールに隠される組、repeat:false の付き方、変数の戻し方
  5. README との整合 — 表のキーと設定のキー、送出キー、時間の数字、物理キーの置き換え
  6. 網羅 — 上の 1・2 がシミュレーター上で当てたマニピュレーターの数

見出しの印:
  「現状仕様として固定」 仕様が決まっていない所は今の動きを固定した。変えるならここも直す
  「不具合」             期待値は正しい動き。今は落ちる (直すのは製品側。検査を緩めない)

シミュレーターで分からないこと (lazy / repeat / キーリピート / to の修飾キーを押したままにするか /
マウスの機種の絞り込み) はここでは確かめない。最後の報告と karabiner_sim.py の冒頭を参照。

乱数の回数と種は PROP_N / PROP_SEED で変えられる (既定 3000 回、種 1)。
"""

import itertools
import os
import random
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True

import karabiner_sim as ks  # noqa: E402

KARABINER_JSON = os.environ.get("KARABINER_JSON") or os.path.join(ROOT, "karabiner", "karabiner.json")
README = os.path.join(ROOT, "README.md")
CFG = None
HITS = set()          # 判定表・状態遷移が当てたマニピュレーター (id)


def use_config(path):
    """検査する karabiner.json を切り替える (設定を壊して検出力を測る karabiner_mutate.py から使う)。"""
    global CFG
    CFG = ks.Config(path)
    HITS.clear()


use_config(KARABINER_JSON)


def read(path):
    with open(path, encoding="utf-8") as fp:
        return fp.read()


def M(rule, index):
    """'R4#33' のような名前で引く。"""
    return next(m for m in CFG.manipulators if m.rule_index == rule and m.index == index)


def name(m):
    return f"R{m.rule_index}#{m.index}"


# 物理キーの名前 (simple_modifications の前)
EISUU = "japanese_eisuu"   # → f13 (F13 レイヤー)
TAB = "tab"                # → japanese_eisuu (英数レイヤー)
KANA = "japanese_kana"     # → f21 (スペース右)
PCTRL = "left_control"     # 物理 Ctrl → left_command
PCMD = "left_command"      # 物理 Cmd → left_control
RO = "international1"
FINDER, CHROME, DRAWIO = ks.FINDER, ks.CHROME, ks.DRAWIO
PCON, PWIN = ks.PARALLELS_CONSOLE, ks.PARALLELS_WINAPP
APPS = [FINDER, CHROME, DRAWIO, PCON, PWIN]
PARALLELS = {PCON, PWIN}
JP, ROMAN = ks.JAPANESE, ks.ROMAN

ORDER = "⌃⌥⇧⌘"


def add_mod(token, sym):
    """'⌘w' に '⇧' を足すと '⇧⌘w'。押している修飾キーがそのまま出力に乗る (optional any) のを期待値に足す。"""
    i = 0
    while i < len(token) and token[i] in ORDER:
        i += 1
    mods = set(token[:i]) | set(sym)
    return "".join(sorted(mods, key=ORDER.index)) + token[i:]


# 修飾キーを押したままレイヤーを使った時に出力へ乗る記号。物理 Ctrl は Mac では ⌘、
# draw.io (Cmd↔Ctrl の入れ替えを打ち消す) と Parallels (左Cmd を Ctrl 化) では ⌃
def mod_symbol(mod, app):
    if mod is None:
        return ""
    if mod == "left_shift":
        return "⇧"
    if mod == "left_option":
        return "⌥"
    if mod == PCTRL:
        return "⌃" if app in PARALLELS or app == DRAWIO else "⌘"
    raise ValueError(mod)


class Sim(ks.Simulator):
    """当てたマニピュレーターを HITS に足していくだけのシミュレーター。"""

    def down(self, phys, t=None):
        n = len(self.hits)
        super().down(phys, t)
        HITS.update(id(m) for m in self.hits[n:])


def play(app=FINDER, inp=JP, steps=(), settle=True):
    """steps を流して、全部離して 5 秒待つ。(taps, 最後の変数 (0 以外), sim) を返す。

    steps の要素:
      ("down", 物理キー, 前からの ms) / ("up", 物理キー, ms) / ("tap", 物理キー, ms[, 押す長さ])
      ("app", bundle id) / ("input", 入力ソース) / ("wait", ms) / ("vars", {名前: 値}) … その時点の変数を確かめる
    """
    sim = Sim(CFG, app, inp)
    for st in steps:
        kind = st[0]
        if kind == "down":
            sim.down(st[1], sim.now + st[2])
        elif kind == "up":
            sim.up(st[1], sim.now + st[2])
        elif kind == "tap":
            sim.tap(st[1], sim.now + st[2], st[3] if len(st) > 3 else 30)
        elif kind == "app":
            sim.env.app = st[1]
        elif kind == "input":
            sim.env.input = st[1]
        elif kind == "wait":
            sim.advance(sim.now + st[1])
        elif kind == "vars":
            got = {k: sim.env.vars.get(k, 0) for k in st[1]}
            if got != st[1]:
                raise AssertionError(f"t={sim.now} の変数 {got} != 期待 {st[1]}")
        else:
            raise ValueError(st)
    if settle:
        sim.release_all()
        sim.idle(5000)
    return sim.taps(), {k: v for k, v in sim.env.vars.items() if v}, sim


def D(k, gap=40):
    return ("down", k, gap)


def U(k, gap=40):
    return ("up", k, gap)


def T(k, gap=40, hold=30):
    return ("tap", k, gap, hold)


# ---------------------------------------------------------------------------
# 1. 判定表
# ---------------------------------------------------------------------------

SAME = object()


def row(phys, mac, chrome=SAME, par=SAME, note=""):
    return (phys, {"mac": mac, "chrome": mac if chrome is SAME else chrome,
                   "par": mac if par is SAME else par}, note)


def expect_for(r, app):
    exp = r[1]
    if app in PARALLELS:
        return exp["par"]
    if app == CHROME:
        return exp["chrome"]
    return exp["mac"]   # Finder / draw.io


# F13 レイヤー (README「F13レイヤー」「F13 記号サブレイヤー」の表、送出キーの表、セットアップ 4 のクリック)
F13_ROWS = [
    row("h", "left_arrow"), row("j", "down_arrow"), row("k", "up_arrow"), row("l", "right_arrow"),
    row("1", "f17"), row("2", "f18"), row("x", "f20"), row("c", "f19"),
    row("3", "⌘up_arrow", par="⌃home"), row("4", "⌘down_arrow", par="⌃end"),
    row("7", "⌘left_arrow", par="home"), row("8", "⌘right_arrow", par="end"),
    row(KANA, "delete_forward"),
    row("q", "⌘close_bracket", par="⌃⌥⌘h"), row("w", "⌘backslash", par="⌃⌥⌘l"),
    row("e", "⌘w"),
    row("a", "⌃⇧tab", par="⌃⌥⌘u"), row("s", "⌃tab", par="⌃⌥⌘o"),
    row("d", "⇧⌘t"), row("f", "⌘r", par="f5"), row("r", "⌃⌥⌘f18"),
    row("g", "vk_none", chrome="⌥⇧g"),
    row("z", "vk_none", chrome="⌥⇧z", par="⌃⌥⌘z"),
    row("v", "vk_none", chrome="⌥⇧v"),
    # 記号サブレイヤー (物理キー名。open_bracket は JIS の @ キー = 置き換え後 quote、quote は : キー = hyphen)
    row("n", "⇧8"), row("m", "⇧9"), row("comma", "⇧comma"), row("period", "⇧period"),
    row("y", "international3"), row("u", "⇧2"), row("i", "⇧7"), row("o", "⇧3"), row("p", "⇧5"),
    row("open_bracket", "⇧6"), row("quote", "open_bracket"), row("slash", "⇧1"),
    row("close_bracket", "equal_sign"), row("equal_sign", "⌃⇧⌘p"), row("backslash", "⇧4"),
    row(RO, "⇧international3"), row("international3", "⌃⌥⌘f17"),
    # F13+クリックは Chrome だけ Cmd+Shift。ほかは素のクリック
    row("button1", "button1", chrome="⇧⌘button1"), row("button2", "button2", chrome="⇧⌘button2"),
    # 現状仕様として固定: F13 レイヤーに受け皿の無いキーは素通り (F13+T → t)
    row("t", "t", note="素通り"), row("b", "b", note="素通り"), row("5", "5", note="素通り"),
    row("6", "6", note="素通り"), row("9", "9", note="素通り"), row("0", "0", note="素通り"),
    row("spacebar", "spacebar", note="素通り"),
    row("hyphen", "open_bracket", note="素通り (物理 - は置き換えで open_bracket)"),
    row("semicolon", "return_or_enter", note="素通り (物理 ; は Enter)"),
    row("right_command", "semicolon", note="素通り (物理 右Cmd は ;)"),
    row("delete_or_backspace", "delete_forward", note="素通り (物理 BS は Delete)"),
    row("right_shift", "tab", note="素通り (物理 右Shift は Tab)"),
]

# 英数 (Tab) レイヤー (README「英数(Tab)レイヤー」の表)。英数を押した瞬間の出力が先に出る
TAB_ROWS = [
    row("q", "escape"), row("1", "period"), row("3", "delete_or_backspace"),
    row("4", "return_or_enter"), row("w", "⌘f14"), row("e", "⌃⌥⌘f16"),
    row("d", "⌃⌥⌘f20"),
    row(EISUU, "japanese_kana", par="⌃⌥⌘k"),
    # 現状仕様として固定: 英数レイヤーに受け皿の無いキーは素通り
    row("j", "j", note="素通り"), row("2", "2", note="素通り"), row("t", "t", note="素通り"),
]
TAB_ALONE = row(TAB, "japanese_eisuu", par="⌃f19")

# 何も押していない時。物理キーの置き換え (README「物理キー単位」の表) と、素のキー
BASE_ROWS = [
    row("delete_or_backspace", "delete_forward"), row("hyphen", "open_bracket"),
    row("open_bracket", "quote"), row("quote", "hyphen"), row("semicolon", "return_or_enter"),
    row("right_command", "semicolon"), row("right_shift", "tab"),
    row(TAB, "japanese_eisuu", par="⌃f19"), row(EISUU, []), row(KANA, [], note="1回目は何も出さない"),
    row(RO, "international1", par="⇧international1"),
    row("h", "h"), row("j", "j"), row("c", "c"), row("i", "i"), row("v", "v"), row("z", "z"),
    row("international3", "international3"), row("button1", "button1"), row("button2", "button2"),
    row(PCTRL, [], note="修飾キーだけ (出力の押下は taps に出さない)"), row(PCMD, []),
]

MODS = [None, "left_shift", "left_option", PCTRL]
BUTTONS = {"button1", "button2"}


def as_list(v):
    return v if isinstance(v, list) else [v]


def f13_case(app, inp, mod, phys):
    steps = ([D(mod)] if mod else []) + [D(EISUU), T(phys)]
    return play(app, inp, steps)


def tab_case(app, inp, mod, phys):
    steps = ([D(mod)] if mod else []) + [D(TAB), T(phys)]
    return play(app, inp, steps)


class DecisionTable(unittest.TestCase):

    def test_f13_layer(self):
        """F13 + キー × 5 アプリ × 修飾キー (無し / Shift / Option / 物理Ctrl) × 入力 2 種。
        修飾キーは出力に乗る (現状仕様として固定: F13+Shift+E → ⇧⌘W)。"""
        bad = []
        for r in F13_ROWS:
            for app, inp, mod in itertools.product(APPS, [JP, ROMAN], MODS):
                taps, left, _ = f13_case(app, inp, mod, r[0])
                exp = [add_mod(t, mod_symbol(mod, app)) for t in as_list(expect_for(r, app))]
                if mod and r[0] in BUTTONS:
                    # 現状仕様として固定: R4#56/#57 の from に modifiers が無い (= 修飾キー無しの時だけ当たる) ので、
                    # F13+修飾キー+クリックは Chrome でも素のクリック (修飾キー付き)
                    exp = [add_mod(r[0], mod_symbol(mod, app))]
                if taps != exp or left:
                    bad.append(f"F13+{mod or ''}+{r[0]} @{app} {inp['language']}: {taps} 期待 {exp} 残り {left}")
        self.assertEqual(bad, [])

    def test_tab_layer(self):
        bad = []
        for r in TAB_ROWS:
            for app, inp, mod in itertools.product(APPS, [JP, ROMAN], MODS):
                taps, left, _ = tab_case(app, inp, mod, r[0])
                sym = mod_symbol(mod, app)
                exp = [add_mod(expect_for(TAB_ALONE, app), sym)] + \
                      [add_mod(t, sym) for t in as_list(expect_for(r, app))]
                if taps != exp or left:
                    bad.append(f"英数+{mod or ''}+{r[0]} @{app}: {taps} 期待 {exp} 残り {left}")
        self.assertEqual(bad, [])

    def test_base_layer_and_simple_modifications(self):
        bad = []
        for r in BASE_ROWS:
            for app, inp in itertools.product(APPS, [JP, ROMAN]):
                taps, left, _ = play(app, inp, [T(r[0])])
                exp = as_list(expect_for(r, app))
                if taps != exp or left:
                    bad.append(f"{r[0]} @{app}: {taps} 期待 {exp} 残り {left}")
        self.assertEqual(bad, [])

    def test_layer_keys_without_layer(self):
        """レイヤーのキーを、レイヤー無しで押すと素のキー (置き換えだけ)。どのアプリ・入力でも。"""
        bad = []
        for r in F13_ROWS + TAB_ROWS:
            phys = r[0]
            for app, inp in itertools.product(APPS, [JP, ROMAN]):
                if phys == KANA:
                    exp = []
                elif phys == EISUU:
                    exp = []
                elif phys == RO:
                    exp = ["⇧international1" if app in PARALLELS else "international1"]
                else:
                    exp = [SIMPLE_EXPECTED.get(phys, phys)]
                taps, left, _ = play(app, inp, [T(phys)])
                if taps != exp or left:
                    bad.append(f"{phys} @{app}: {taps} 期待 {exp}")
        self.assertEqual(bad, [])

    def test_ro_key_with_modifiers(self):
        """ろキー (R2)。Shift だけ (と caps_lock) が \\ に化け、ほかの修飾キーが混ざると素のまま。"""
        cases = [
            # (先に押す修飾キー, Mac, draw.io, Parallels)
            ([], "international1", "international1", "⇧international1"),
            (["left_shift"], "⌥international3", "⌥international3", "international3"),
            (["left_shift", "caps_lock"], "⌥international3", "⌥international3", "international3"),
            (["caps_lock"], "international1", "international1", "⇧international1"),
            (["left_option"], "⌥international1", "⌥international1", "⌥international1"),
            ([PCTRL], "⌘international1", "⌃international1", "⌃international1"),
            (["left_shift", "left_option"], "⌥⇧international1", "⌥⇧international1", "⌥⇧international1"),
        ]
        bad = []
        for mods, mac, drawio, par in cases:
            for app in APPS:
                exp = par if app in PARALLELS else drawio if app == DRAWIO else mac
                taps, left, _ = play(app, JP, [D(m) for m in mods] + [T(RO)])
                if taps != [exp] or left:
                    bad.append(f"{mods}+ろ @{app}: {taps} 期待 {[exp]}")
        self.assertEqual(bad, [])

    def test_cmd_i_input_sources(self):
        """Cmd+I = F7 (R8)。入力ソースの条件は正規表現の部分一致。
        現状仕様として固定: 'com.apple.inputmethod.Japanese' で始まる全角英字 (FullWidthRoman) でも F7 になる。"""
        sources = [
            ({"input_mode_id": "com.apple.inputmethod.Japanese"}, "f7"),            # ひらがな (実機の ID)
            ({"input_mode_id": "com.apple.inputmethod.Japanese.Hiragana"}, "f7"),   # シミュレーターの既定
            ({"input_mode_id": "com.apple.inputmethod.Japanese.Katakana"}, "f7"),
            ({"input_mode_id": "com.apple.inputmethod.Japanese.FullWidthRoman"}, "f7"),
            ({"input_mode_id": "com.apple.inputmethod.Roman"}, "⌘i"),               # 英数
            ({"input_mode_id": ""}, "⌘i"),                                           # ABC など
            ({}, "⌘i"),
        ]
        bad = []
        for src, exp in sources:
            for app in [FINDER, CHROME]:
                taps, _, _ = play(app, src, [D(PCTRL), T("i")])
                if taps != [exp]:
                    bad.append(f"{src} @{app}: {taps} 期待 {[exp]}")
            # draw.io と Parallels では物理 Ctrl が Ctrl なので R8 は当たらない
            for app in [DRAWIO, PCON, PWIN]:
                taps, _, _ = play(app, src, [D(PCTRL), T("i")])
                if taps != ["⌃i"]:
                    bad.append(f"{src} @{app}: {taps} 期待 ['⌃i']")
        self.assertEqual(bad, [])
        # 修飾キーの組
        combos = [
            ([PCTRL, "caps_lock"], ["f7"]),
            ([PCTRL, "left_shift"], ["⇧⌘i"]),
            ([PCTRL, "left_option"], ["⌥⌘i"]),
            ([PCMD], ["⌃i"]),
            (["left_shift"], ["⇧i"]),
        ]
        for mods, exp in combos:
            taps, _, _ = play(FINDER, JP, [D(m) for m in mods] + [T("i")])
            self.assertEqual(taps, exp, mods)

    def test_drawio_swap(self):
        """R0: draw.io では物理キーどおり (物理 Ctrl = ⌃、物理 Cmd = ⌘)。ほかのアプリでは入れ替え。"""
        cases = [
            (DRAWIO, PCTRL, "a", ["⌃a"]), (DRAWIO, PCMD, "a", ["⌘a"]),
            (FINDER, PCTRL, "a", ["⌘a"]), (FINDER, PCMD, "a", ["⌃a"]),
            (CHROME, PCTRL, "a", ["⌘a"]), (PWIN, PCTRL, "a", ["⌃a"]), (PWIN, PCMD, "a", ["⌃a"]),
        ]
        for app, mod, key, exp in cases:
            taps, left, _ = play(app, JP, [D(mod), T(key)])
            self.assertEqual((taps, left), (exp, {}), (app, mod, key))
        # 先に別の修飾キーを押していても同じ (R0 / R7 / R9 の from は optional any)
        cases = [
            (DRAWIO, PCTRL, ["⌃⇧a"]), (DRAWIO, PCMD, ["⇧⌘a"]),
            (FINDER, PCTRL, ["⇧⌘a"]), (PCON, PCTRL, ["⌃⇧a"]), (PWIN, PCTRL, ["⌃⇧a"]),
        ]
        for app, mod, exp in cases:
            taps, left, _ = play(app, JP, [D("left_shift"), D(mod), T("a")])
            self.assertEqual((taps, left), (exp, {}), ("Shift", app, mod))

    def test_variable_decision_table(self):
        """同じキーに条件違いの設定が重なる所を、変数の組 × アプリで first_match に直接聞く。
        R1#1 (奇数回目) は動かすと当たらない (Structure 参照) が、変数だけ立てた時の当たり方はここで固定する。"""
        table = [
            # (complex のキー, 変数, アプリ, 修飾キー, 当たる設定 or None)
            ("j", {}, FINDER, set(), None),
            ("j", {"bs_held": 1}, FINDER, set(), "R1#3"),
            ("j", {"f13_pressed": 1}, FINDER, set(), "R4#7"),
            ("j", {"bs_held": 1, "f13_pressed": 1}, FINDER, set(), "R1#3"),   # 現状仕様として固定 (#6)
            ("k", {"bs_held": 1, "f13_pressed": 1}, PWIN, set(), "R1#4"),
            ("l", {"bs_held": 1, "f13_pressed": 1}, CHROME, set(), "R1#5"),
            ("f21", {}, FINDER, set(), "R1#2"),
            ("f21", {"f21_tap_a": 1}, FINDER, set(), "R1#0"),
            ("f21", {"f21_tap_b": 1}, FINDER, set(), "R1#1"),
            ("f21", {"f21_tap_a": 1, "f21_tap_b": 1}, FINDER, set(), "R1#0"),
            ("f21", {"f13_pressed": 1}, FINDER, set(), "R4#18"),
            ("f21", {"f13_pressed": 1, "f21_tap_a": 1}, FINDER, set(), "R4#18"),
            ("f13", {}, FINDER, set(), "R4#0"),
            ("f13", {"tab_held": 1}, FINDER, set(), "R3#8"),
            ("f13", {"tab_held": 1}, PCON, set(), "R3#7"),
            ("f13", {"tab_held": 1}, PWIN, {"left_shift"}, "R3#7"),
            ("japanese_eisuu", {}, FINDER, set(), "R3#10"),
            ("japanese_eisuu", {}, PWIN, set(), "R3#9"),
            ("japanese_eisuu", {"f13_pressed": 1}, PCON, set(), "R3#9"),
            ("q", {"tab_held": 1}, FINDER, set(), "R3#0"),
            ("q", {"tab_held": 1, "f13_pressed": 1}, FINDER, set(), "R4#20"),
            ("q", {"tab_held": 1, "f13_pressed": 1}, PWIN, set(), "R4#19"),
            ("1", {"tab_held": 1}, PWIN, set(), "R3#1"),
            ("1", {"tab_held": 1, "f13_pressed": 1}, PWIN, set(), "R4#3"),
            ("3", {"tab_held": 1}, CHROME, set(), "R3#2"),
            ("4", {"tab_held": 1}, CHROME, set(), "R3#3"),
            ("w", {"tab_held": 1}, CHROME, set(), "R3#4"),
            ("e", {"tab_held": 1}, CHROME, set(), "R3#5"),
            ("d", {"tab_held": 1}, PWIN, set(), "R3#6"),
            ("d", {"tab_held": 1, "f13_pressed": 1}, PWIN, set(), "R4#28"),
            ("c", {"f13_pressed": 1}, FINDER, set(), "R4#33"),
            ("c", {"f13_pressed": 1, "f13_c_tapped": 1}, FINDER, set(), "R4#32"),
            ("c", {"f13_c_tapped": 1}, FINDER, set(), None),
            ("c", {"f13_pressed": 1}, FINDER, {"left_command"}, "R4#33"),         # F13 が勝つ
            ("c", {}, FINDER, {"left_command"}, "R5#1"),
            ("c", {"cmd_c_tapped": 1}, CHROME, {"left_command"}, "R5#0"),
            ("c", {"cmd_c_tapped": 1}, PWIN, {"left_command"}, None),
            ("c", {}, PWIN, {"left_control"}, "R6#1"),
            ("c", {"ctrl_c_tapped_win": 1}, PCON, {"left_control"}, "R6#0"),
            ("c", {"ctrl_c_tapped_win": 1}, FINDER, {"left_control"}, None),
            ("c", {}, FINDER, {"left_command", "left_shift"}, None),
            ("i", {}, FINDER, {"left_command"}, "R8#0"),
            ("i", {"f13_pressed": 1}, FINDER, {"left_command"}, "R4#45"),
            ("left_command", {}, FINDER, set(), "R7#1"),
            ("left_command", {"cmd_double_tap_pending": 1}, FINDER, set(), "R7#0"),
            ("left_command", {}, PWIN, set(), "R9#1"),
            ("left_command", {"cmd_double_tap_pending": 1}, PCON, set(), "R9#0"),
            ("left_command", {"cmd_double_tap_pending": 1}, DRAWIO, set(), "R0#0"),
            ("left_control", {}, DRAWIO, set(), "R0#1"),
            ("left_control", {}, FINDER, set(), None),
            ("international1", {}, PWIN, {"left_shift"}, "R2#0"),
            ("international1", {}, FINDER, {"left_shift"}, "R2#1"),
            ("international1", {}, PCON, set(), "R2#2"),
            ("international1", {}, FINDER, set(), None),
            ("international1", {"f13_pressed": 1}, PWIN, {"left_shift"}, "R4#54"),
            ("button1", {"f13_pressed": 1}, CHROME, set(), "R4#56"),
            ("button1", {"f13_pressed": 1}, FINDER, set(), None),
            ("button2", {"f13_pressed": 1}, CHROME, set(), "R4#57"),
            ("button2", {"f13_pressed": 1}, CHROME, {"left_shift"}, None),   # 現状仕様として固定 (modifiers 無し)
        ]
        bad = []
        for key, variables, app, mods, exp in table:
            m, _ = ks.first_match(CFG.manipulators, key, set(mods), ks.Env(app, JP, variables))
            got = name(m) if m else None
            if got != exp:
                bad.append(f"{key} {variables} @{app} {sorted(mods)}: {got} 期待 {exp}")
        self.assertEqual(bad, [])


# ---------------------------------------------------------------------------
# 2. 状態遷移
# ---------------------------------------------------------------------------

BS = "delete_or_backspace"
BSJ = [BS, "vk_none"]   # スペース右+J/K/L の出力

# (名前, アプリ, steps, 期待 taps)。全部離して 5 秒待った後は変数が全部 0 であることも確かめる
# T(キー, 間隔) の間隔は前の離し (既定で押してから 30ms) から数えるので、押下どうしの間は 間隔+30ms
TRANSITIONS = [
    # --- スペース右 (R1) ---
    ("かな 2 回 (150ms 間隔) は BS 1 回", FINDER,
     [T(KANA), ("vars", {"f21_tap_a": 1, "bs_held": 0}), T(KANA, 150),
      ("vars", {"f21_tap_a": 0, "f21_tap_b": 1})], [BS]),
    ("かな 2 回 (押下から 350ms) は 1 回目扱い", FINDER, [T(KANA), T(KANA, 320)], []),
    ("かなの待ちは 300ms で切れる", FINDER,
     [T(KANA), ("wait", 200), ("vars", {"f21_tap_a": 1}), ("wait", 100), ("vars", {"f21_tap_a": 0})], []),
    ("かな 3 回は BS 1 回 (偶数回目だけ)", FINDER, [T(KANA), T(KANA, 100), T(KANA, 100)], [BS]),
    ("かな 5 回は BS 2 回", PWIN, [T(KANA, 100) for _ in range(5)], [BS, BS]),
    ("かな押したまま J K L は BS 3 回", FINDER,
     [D(KANA), ("vars", {"bs_held": 1}), T("j"), T("k"), T("l"), U(KANA), ("vars", {"bs_held": 0})], BSJ * 3),
    ("かな 1 秒押したままでも J は BS", CHROME, [D(KANA), ("wait", 1000), T("j")], BSJ),
    ("かなを離した後の J は j", FINDER, [T(KANA), T("j")], ["j"]),
    ("かな+Shift+J は ⇧BS (修飾キーが乗る。現状仕様として固定)", FINDER,
     [D(KANA), D("left_shift"), T("j")], ["⇧" + BS, "⇧vk_none"]),
    ("Shift を押したまま かな 2 回は ⇧BS (現状仕様として固定)", FINDER,
     [D("left_shift"), T(KANA), T(KANA, 100)], ["⇧" + BS]),
    ("かな+Shift+K / L も ⇧BS", FINDER, [D(KANA), D("left_shift"), T("k"), T("l")],
     ["⇧" + BS, "⇧vk_none", "⇧" + BS, "⇧vk_none"]),
    ("2 回目のかなを押したまま J は BS 2 回", FINDER, [T(KANA), D(KANA, 100), T("j")], [BS] + BSJ),
    ("F13+かな は Delete で、かなの変数は立たない", FINDER,
     [D(EISUU), D(KANA), ("vars", {"bs_held": 0, "f21_tap_a": 0, "f13_pressed": 1})], ["delete_forward"]),
    ("かな → F13 → J は BS (bs_held が F13 より勝つ。現状仕様として固定 #6)", FINDER,
     [D(KANA), D(EISUU), ("vars", {"bs_held": 1, "f13_pressed": 1}), T("j")], BSJ),
    ("かな → F13 → H は ←", FINDER, [D(KANA), D(EISUU), T("h")], ["left_arrow"]),
    ("F13 → かな → F13 を離す → J は j", FINDER, [D(EISUU), D(KANA), U(EISUU), T("j")],
     ["delete_forward", "j"]),
    ("かなを叩いて 300ms 以内に F13+かな は Delete だけ", FINDER,
     [T(KANA), D(EISUU, 60), T(KANA, 40)], ["delete_forward"]),
    ("かなの後のクリックは待ちを取り消す (シミュレーターの前提)", FINDER,
     [T(KANA), T("button1", 50), T(KANA, 50)], ["button1"]),
    ("かなの後の別キーは待ちを取り消す", FINDER, [T(KANA), T("x", 50), T(KANA, 50)], ["x"]),

    # --- 英数 (R3) と F13 (R4) の重なり ---
    ("英数 → F13 は かな (F13 レイヤーは始まらない)", FINDER,
     [D(TAB), D(EISUU), ("vars", {"tab_held": 1, "f13_pressed": 0})], ["japanese_eisuu", "japanese_kana"]),
    ("英数 → F13 (Parallels) は ⌃⌥⌘K", PCON, [D(TAB), D(EISUU)], ["⌃f19", "⌃⌥⌘k"]),
    ("英数 → F13 → J は j (現状仕様として固定)", FINDER,
     [D(TAB), D(EISUU), T("j")], ["japanese_eisuu", "japanese_kana", "j"]),
    ("英数 → F13 → 英数を離す → J は j (現状仕様として固定)", FINDER,
     [D(TAB), D(EISUU), U(TAB), ("vars", {"tab_held": 0, "f13_pressed": 0}), T("j")],
     ["japanese_eisuu", "japanese_kana", "j"]),
    ("F13 → 英数 → Q は F13 レイヤーの戻る (現状仕様として固定)", FINDER,
     [D(EISUU), D(TAB), ("vars", {"tab_held": 1, "f13_pressed": 1}), T("q")],
     ["japanese_eisuu", "⌘close_bracket"]),
    ("F13 → 英数 → Q (Parallels) は ⌃⌥⌘H", PWIN, [D(EISUU), D(TAB), T("q")], ["⌃f19", "⌃⌥⌘h"]),
    ("F13 → 英数 → 1 は F17", FINDER, [D(EISUU), D(TAB), T("1")], ["japanese_eisuu", "f17"]),
    ("英数を 2 秒押して離しても英数は押した瞬間の 1 回だけ", FINDER, [D(TAB), ("wait", 2000)], ["japanese_eisuu"]),
    ("英数を押したまま Parallels へ切り替えて離すと tab_held は戻る", FINDER,
     [D(TAB), ("app", PWIN), U(TAB), ("vars", {"tab_held": 0}), T("q")], ["japanese_eisuu", "q"]),
    ("F13 を押したまま Chrome へ切り替えると V は Chrome 用", FINDER,
     [D(EISUU), T("v"), ("app", CHROME), T("v")], ["vk_none", "⌥⇧v"]),
    ("F13 を離した後の H は h", FINDER, [D(EISUU), U(EISUU), ("vars", {"f13_pressed": 0}), T("h")], ["h"]),

    # --- F13+C 2 回 (R4#32/#33) ---
    ("F13+C 2 回 (押下の間 380ms) は上へ", FINDER,
     [D(EISUU), T("c"), ("vars", {"f13_c_tapped": 1}), T("c", 350), ("vars", {"f13_c_tapped": 0})],
     ["f19", "⌃⌥⌘f19"]),
    ("F13+C 2 回 (押下の間 420ms) は 2 回とも中央", FINDER, [D(EISUU), T("c"), T("c", 390)], ["f19", "f19"]),
    ("F13+C 3 回は 中央・上・中央", PWIN, [D(EISUU), T("c"), T("c", 100), T("c", 100)],
     ["f19", "⌃⌥⌘f19", "f19"]),
    ("F13+C 4 回は 中央・上・中央・上", FINDER, [D(EISUU)] + [T("c", 100) for _ in range(4)],
     ["f19", "⌃⌥⌘f19", "f19", "⌃⌥⌘f19"]),
    ("F13+C、F13 を押し直して C は中央 (押し直しが待ちを取り消す。現状仕様として固定)", FINDER,
     [D(EISUU), T("c"), U(EISUU), D(EISUU, 40), T("c", 40)], ["f19", "f19"]),
    ("F13+C、F13 を離して素の C は c", FINDER, [D(EISUU), T("c"), U(EISUU), T("c", 40)], ["f19", "c"]),
    ("F13+C → X → C は 中央・リサイズ・中央", FINDER, [D(EISUU), T("c"), T("x"), T("c")], ["f19", "f20", "f19"]),
    ("F13+物理Ctrl+C は ⌘F19 (F13 が Cmd+C より勝つ。現状仕様として固定)", FINDER,
     [D(EISUU), D(PCTRL), T("c")], ["⌘f19"]),

    # --- Cmd+C 2 回 (R5 / R6) ---
    ("Cmd+C 2 回 (450ms) は行選択コピー", FINDER, [D(PCTRL), T("c"), ("vars", {"cmd_c_tapped": 1}), T("c", 420)],
     ["⌘c", "⌘right_arrow", "⇧⌘left_arrow", "⌘c"]),
    ("Cmd+C 2 回 (550ms) は 2 回コピー", FINDER, [D(PCTRL), T("c"), T("c", 520)], ["⌘c", "⌘c"]),
    ("Chrome の Cmd+C 2 回は ⌘→ を送る (現状仕様として固定 #3: ページ上では「進む」になり得る)", CHROME,
     [D(PCTRL), T("c"), T("c", 150)], ["⌘c", "⌘right_arrow", "⇧⌘left_arrow", "⌘c"]),
    ("Cmd+C 3 回は 行選択の後に普通のコピー", FINDER, [D(PCTRL), T("c"), T("c", 100), T("c", 100)],
     ["⌘c", "⌘right_arrow", "⇧⌘left_arrow", "⌘c", "⌘c"]),
    ("Cmd を離して押し直すと 2 回目扱いにならない (現状仕様として固定)", FINDER,
     [D(PCTRL), T("c"), U(PCTRL), D(PCTRL, 30), T("c", 30)], ["⌘c", "⌘c"]),
    ("Cmd+C → Cmd+V → Cmd+C は取り消し", FINDER, [D(PCTRL), T("c"), T("v"), T("c")], ["⌘c", "⌘v", "⌘c"]),
    ("Cmd+Shift+C は素通り (R5 は Cmd だけ)", FINDER, [D(PCTRL), D("left_shift"), T("c"), T("c", 100)],
     ["⇧⌘c", "⇧⌘c"]),
    ("draw.io の物理 Ctrl+C 2 回は ⌃c 2 回", DRAWIO, [D(PCTRL), T("c"), T("c", 100)], ["⌃c", "⌃c"]),
    ("draw.io の物理 Cmd+C 2 回は行選択コピー", DRAWIO, [D(PCMD), T("c"), T("c", 100)],
     ["⌘c", "⌘right_arrow", "⇧⌘left_arrow", "⌘c"]),
    ("Parallels の物理 Ctrl+C 2 回は End → Shift+Home → Ctrl+C", PCON,
     [D(PCTRL), T("c"), ("vars", {"ctrl_c_tapped_win": 1}), T("c", 420)], ["⌃c", "end", "⇧home", "⌃c"]),
    ("Parallels の物理 Cmd (= Ctrl) +C 2 回も同じ (現状仕様として固定)", PWIN,
     [D(PCMD), T("c"), T("c", 100)], ["⌃c", "end", "⇧home", "⌃c"]),
    ("Parallels の Ctrl+C 2 回 (550ms) は 2 回コピー", PWIN, [D(PCTRL), T("c"), T("c", 520)], ["⌃c", "⌃c"]),
    ("Cmd+C の後に Parallels へ切り替えて Ctrl+C は 1 回目扱い", FINDER,
     [D(PCTRL), T("c"), U(PCTRL), ("app", PWIN), D(PCTRL, 20), T("c", 20)], ["⌘c", "⌃c"]),

    # --- 左Cmd (物理 Ctrl) 2 回 (R7 / R9) ---
    ("左Cmd 2 回 (80ms) は ⇧⌘V", CHROME,
     [T(PCTRL, 0), ("vars", {"cmd_double_tap_pending": 1}), T(PCTRL, 80), ("vars", {"cmd_double_tap_pending": 0})],
     ["⇧⌘v"]),
    ("Parallels の左Cmd 2 回も ⇧⌘V", PCON, [T(PCTRL, 0), T(PCTRL, 80)], ["⇧⌘v"]),
    ("左Cmd 2 回 (押下の間 350ms) は何も出ない", FINDER, [T(PCTRL, 0), T(PCTRL, 320)], []),
    ("左Cmd の 1 回目を 260ms 押すと単押しにならない", FINDER, [T(PCTRL, 0, 260), T(PCTRL, 30)], []),
    ("左Cmd の 2 回目を 1.1 秒押すと出ない (2 回目の単押しは既定の 1000ms)", FINDER,
     [T(PCTRL, 0), T(PCTRL, 80, 1100)], []),
    ("Shift を押したまま左Cmd 2 回も ⇧⌘V (現状仕様として固定)", FINDER,
     [D("left_shift"), T(PCTRL, 0), T(PCTRL, 80)], ["⇧⌘v"]),
    ("Parallels で Shift を押したまま左Cmd 2 回も ⇧⌘V", PWIN,
     [D("left_shift"), T(PCTRL, 0), T(PCTRL, 80)], ["⇧⌘v"]),
    ("左Cmd 4 回は ⇧⌘V 2 回", FINDER, [T(PCTRL, 50) for _ in range(4)], ["⇧⌘v", "⇧⌘v"]),
    ("左Cmd 3 回は ⇧⌘V 1 回", FINDER, [T(PCTRL, 50) for _ in range(3)], ["⇧⌘v"]),
    ("左Cmd を叩いて Cmd+C は ⌘c だけ", FINDER, [T(PCTRL, 0), D(PCTRL, 50), T("c")], ["⌘c"]),
    ("左Cmd の後の別キーで取り消し", FINDER, [T(PCTRL, 0), T("x", 30), T(PCTRL, 30)], ["x"]),
    ("draw.io では左Cmd 2 回が効かない (R0 が先。現状仕様として固定)", DRAWIO, [T(PCTRL, 0), T(PCTRL, 80)], []),
    ("Finder で 1 回、Parallels で 2 回目は効かない", FINDER, [T(PCTRL, 0), ("app", PWIN), T(PCTRL, 80)], []),

    # --- 英数レイヤーと Cmd+I など ---
    ("英数+Shift+1 は ⇧. (修飾キーが乗る。現状仕様として固定)", FINDER, [D(TAB), D("left_shift"), T("1")],
     ["japanese_eisuu", "⇧period"]),
    ("英数 → F13 は F13 を何度押しても かな", FINDER, [D(TAB), T(EISUU), T(EISUU)],
     ["japanese_eisuu", "japanese_kana", "japanese_kana"]),
    ("F13+Cmd+I は ' (F13 が Cmd+I より勝つ)", FINDER, [D(EISUU), D(PCTRL), T("i")], ["⇧⌘7"]),
    ("F13+クリックを Chrome で続けて 2 回", CHROME, [D(EISUU), T("button1"), T("button1", 100)],
     ["⇧⌘button1", "⇧⌘button1"]),
    ("F13+Shift+クリック (Chrome) は素の ⇧クリック (R4#56 に from.modifiers が無い。現状仕様として固定)", CHROME,
     [D(EISUU), D("left_shift"), T("button1")], ["⇧button1"]),
]


class Transitions(unittest.TestCase):

    def test_transitions(self):
        bad = []
        for title, app, steps, exp in TRANSITIONS:
            try:
                taps, left, sim = play(app, JP, steps)
            except AssertionError as e:
                bad.append(f"{title}: {e}")
                continue
            if taps != exp:
                bad.append(f"{title}: {taps} 期待 {exp}")
            if left or sim.held or sim.pending:
                bad.append(f"{title}: 全部離して待った後に残った 変数 {left} 押下 {list(sim.held)} 待ち {sim.pending}")
        self.assertEqual(bad, [], "\n".join(bad))


# ---------------------------------------------------------------------------
# 3. 性質 (乱数)
# ---------------------------------------------------------------------------

PROP_KEYS = [EISUU, TAB, KANA, PCTRL, PCMD, "left_shift", "left_option", "right_shift", "right_command",
             "caps_lock", RO, "international3", "button1", "button2", "spacebar", "semicolon",
             "delete_or_backspace", "hyphen", "open_bracket", "quote", "close_bracket", "equal_sign",
             "backslash", "slash", "comma", "period"] + list("abcdefghijklmnopqrstuvwxyz") + list("1234567890")
PROP_GAPS = [1, 5, 30, 80, 150, 240, 260, 290, 310, 350, 390, 410, 450, 480, 520, 900, 1100]
MOD_PHYS = {PCTRL, PCMD, "left_shift", "left_option", "caps_lock"}

F13_REF = {r[0]: r for r in F13_ROWS}
TAB_REF = {r[0]: r for r in TAB_ROWS}
# README「物理キー単位 (simple_modifications)」の表 (参照の期待値は設定から作らない)
SIMPLE_EXPECTED = {
    "delete_or_backspace": "delete_forward", "hyphen": "open_bracket", "open_bracket": "quote",
    "quote": "hyphen", "semicolon": "return_or_enter", "right_command": "semicolon", "right_shift": "tab",
    "tab": "japanese_eisuu", "japanese_eisuu": "f13", "japanese_kana": "f21",
    "left_command": "left_control", "left_control": "left_command",
}
# 何も押していない時に素通りするキー (置き換え後の名前)
PLAIN = {k: SIMPLE_EXPECTED.get(k, k) for k in PROP_KEYS
         if k not in {EISUU, TAB, KANA, RO} | MOD_PHYS}


REF_CHECKS = {"base": 0, "f13": 0, "tab": 0}   # 参照と突き合わせた回数 (空振りしていないかの確認)


def reference(sim, phys, held_before):
    """参照の期待値 (README の表から)。定義できない状態なら None。"""
    app, v = sim.env.app, sim.env.vars
    hold = {k: h.manip for k, h in held_before.items()}
    kind = ("base" if hold == {} else
            "f13" if list(hold) == [EISUU] and hold[EISUU] is M(4, 0) and v.get("bs_held", 0) == 0
            and phys in F13_REF else
            "tab" if list(hold) == [TAB] and hold[TAB] in (M(3, 9), M(3, 10)) and phys in TAB_REF else None)
    if kind:
        REF_CHECKS[kind] += 1
    if hold == {}:
        if phys in MOD_PHYS:
            return []
        if phys == KANA:
            return [BS] if v.get("f21_tap_a", 0) == 1 else []
        if phys == EISUU:
            return []
        if phys == TAB:
            return [expect_for(TAB_ALONE, app)]
        if phys == RO:
            return ["⇧international1" if app in PARALLELS else "international1"]
        return [PLAIN[phys]]
    if list(hold) == [EISUU] and hold[EISUU] is M(4, 0) and v.get("bs_held", 0) == 0 and phys in F13_REF:
        if phys == "c" and v.get("f13_c_tapped", 0) == 1:
            return ["⌃⌥⌘f19"]
        return as_list(expect_for(F13_REF[phys], app))
    if list(hold) == [TAB] and hold[TAB] in (M(3, 9), M(3, 10)) and phys in TAB_REF:
        return as_list(expect_for(TAB_REF[phys], app))
    return None


def invariants(sim):
    """変数と、押しているキー・待ちの対応。破れていたら説明の文字列を返す。"""
    v = sim.env.vars
    pend = {name(m) for _, m in sim.pending}
    heldm = {k: (name(h.manip) if h.manip else None) for k, h in sim.held.items()}
    errs = []

    def need(cond, msg):
        if not cond:
            errs.append(msg)
    need((v.get("f13_pressed", 0) == 1) == (heldm.get(EISUU) == "R4#0"), "f13_pressed ⇔ F13 を R4#0 で押している")
    need((v.get("tab_held", 0) == 1) == (heldm.get(TAB) in ("R3#9", "R3#10")), "tab_held ⇔ 英数を押している")
    need((v.get("bs_held", 0) == 1) == (heldm.get(KANA) in ("R1#0", "R1#1", "R1#2")), "bs_held ⇔ かなを押している")
    need(v.get("f21_tap_b", 0) == 0 or "R1#0" in pend, "f21_tap_b ⇒ R1#0 の待ち")
    need(v.get("f21_tap_a", 0) == 0 or pend & {"R1#1", "R1#2"}, "f21_tap_a ⇒ R1#1/#2 の待ち")
    need(v.get("f13_c_tapped", 0) == 0 or "R4#33" in pend, "f13_c_tapped ⇒ R4#33 の待ち")
    need(v.get("cmd_c_tapped", 0) == 0 or "R5#1" in pend, "cmd_c_tapped ⇒ R5#1 の待ち")
    need(v.get("ctrl_c_tapped_win", 0) == 0 or "R6#1" in pend, "ctrl_c_tapped_win ⇒ R6#1 の待ち")
    need(v.get("cmd_double_tap_pending", 0) == 0 or pend & {"R7#1", "R9#1"}, "cmd_double_tap_pending ⇒ R7#1/R9#1 の待ち")
    need(len(pend) == len(sim.pending), "同じ設定の待ちが 2 つある")
    return errs


def random_actions(rnd):
    actions, held = [], set()
    for _ in range(rnd.randint(1, 40)):
        r = rnd.random()
        gap = rnd.choice(PROP_GAPS)
        if r < 0.10 and not held:
            # レイヤーを押したまま何個か叩く塊 (参照と突き合わせる機会を増やす)
            layer, ref = rnd.choice([(EISUU, F13_REF), (TAB, TAB_REF)])
            actions.append(("down", layer, gap))
            for _ in range(rnd.randint(1, 6)):
                k = rnd.choice(sorted(ref))
                actions.append(("down", k, rnd.choice(PROP_GAPS)))
                actions.append(("up", k, rnd.choice([5, 30, 80])))
            actions.append(("up", layer, rnd.choice(PROP_GAPS)))
        elif r < 0.16:
            actions.append(("app", rnd.choice(APPS), gap))
        elif r < 0.19:
            actions.append(("input", rnd.choice([JP, ROMAN])["input_mode_id"], gap))
        elif held and r < 0.55:
            k = rnd.choice(sorted(held))
            held.discard(k)
            actions.append(("up", k, gap))
        else:
            # レイヤーキーとスペース右・左Cmd を多めに
            k = rnd.choice([EISUU, TAB, KANA, PCTRL]) if rnd.random() < 0.3 else rnd.choice(PROP_KEYS)
            held.add(k)
            actions.append(("down", k, gap))
    return actions


def replay(actions):
    """失敗の説明 (文字列) を返す。問題が無ければ None。"""
    sim = Sim(CFG, FINDER, JP)
    inputs = {i["input_mode_id"]: i for i in [JP, ROMAN]}
    for i, (kind, arg, gap) in enumerate(actions):
        t = sim.now + gap
        sim.advance(t)
        if kind == "app":
            sim.env.app = arg
        elif kind == "input":
            sim.env.input = inputs[arg]
        elif kind == "down":
            if arg in sim.held:
                continue
            before = dict(sim.held)
            exp = reference(sim, arg, before)
            n = len(sim.taps())
            sim.down(arg, t)
            got = sim.taps()[n:]
            if exp is not None and got != exp:
                return f"{i} 番目 {arg} @{sim.env.app}: 出力 {got} 参照 {exp}"
        else:
            sim.up(arg, t)
        errs = invariants(sim)
        if errs:
            return f"{i} 番目の後で不変条件が破れた: {errs} 変数 {sim.env.vars}"
    sim.release_all()
    errs = invariants(sim)
    if errs:
        return f"全部離した後で不変条件が破れた: {errs}"
    sim.idle(5000)
    left = {k: v for k, v in sim.env.vars.items() if v}
    if left or sim.held or sim.pending or sim.held_modifiers():
        return f"全部離して待った後に残った: 変数 {left} 押下 {list(sim.held)} 待ち {sim.pending}"
    return None


def shrink(actions):
    changed = True
    while changed:
        changed = False
        for i in range(len(actions)):
            cand = actions[:i] + actions[i + 1:]
            if replay(cand):
                actions, changed = cand, True
                break
    return actions


class Property(unittest.TestCase):

    def test_random_sequences(self):
        n = int(os.environ.get("PROP_N", "3000"))
        seed = int(os.environ.get("PROP_SEED", "1"))
        rnd = random.Random(seed)
        for k in REF_CHECKS:
            REF_CHECKS[k] = 0
        for i in range(n):
            actions = random_actions(rnd)
            err = replay(actions)
            if err:
                small = shrink(actions)
                lines = "\n".join(f"  +{g}ms {k} {a}" for k, a, g in small)
                self.fail(f"{replay(small)}\n(PROP_SEED={seed} の {i} 回目。縮めた操作列)\n{lines}")
        # 参照との突き合わせが空振りしていないこと (既定の 3000 回・種 1 で base 約 9000・f13 約 2000・tab 約 1900)
        print(f"\n  参照と突き合わせた回数 {REF_CHECKS}", file=sys.stderr)
        if n >= 3000:
            self.assertGreater(REF_CHECKS["base"], 5000)
            self.assertGreater(REF_CHECKS["f13"], 1000)
            self.assertGreater(REF_CHECKS["tab"], 1000)


# ---------------------------------------------------------------------------
# 4. 構造
# ---------------------------------------------------------------------------

def bfs_reachable(keys, gaps, max_depth=14):
    """keys の押す/離すを gaps の間隔で並べた全部の列を、状態が新しくなる限り広げる。
    (当てたマニピュレーターの名前の集合, 調べ切ったか) を返す。"""
    def state(sim):
        return (tuple(sorted((k, v) for k, v in sim.env.vars.items() if v)),
                tuple(sorted((k, name(h.manip) if h.manip else None) for k, h in sim.held.items())),
                tuple(sorted((d - sim.now, name(m)) for d, m in sim.pending)))

    def run(seq):
        sim = ks.Simulator(CFG, FINDER, JP)
        for kind, k, g in seq:
            (sim.down if kind == "down" else sim.up)(k, sim.now + g)
        return sim

    seen = {state(run(()))}
    frontier = [()]
    hits = set()
    for _ in range(max_depth):
        nxt = []
        for seq in frontier:
            base = run(seq)
            for k in keys:
                kind = "up" if k in base.held else "down"
                for g in gaps:
                    s2 = seq + ((kind, k, g),)
                    sim = run(s2)
                    hits.update(name(m) for m in sim.hits)
                    st = state(sim)
                    if st not in seen:
                        seen.add(st)
                        nxt.append(s2)
        if not nxt:
            return hits, True
        frontier = nxt
    return hits, False


class Structure(unittest.TestCase):

    def test_r1_odd_tap_is_runtime_unreachable(self):
        """現状仕様として固定 (#1): R1#1 (奇数回目) は動かすと当たらない死に設定。
        f21_tap_b が 1 の時は必ず R1#0 の待ちがあり、次のかなの押下でまずその取り消しが
        f21_tap_b を 0 にするため (README「3回目は1回目扱い」のとおり)。
        かな・F13・J・別のキーの押す/離すを 4 通りの間隔で、状態が増えなくなるまで全部試す。"""
        hits, done = bfs_reachable([KANA, EISUU, "j", "x"], [20, 150, 290, 400])
        self.assertTrue(done, "状態を調べ切れなかった")
        r1 = {h for h in hits if h.startswith("R1#")}
        self.assertEqual(r1, {"R1#0", "R1#2", "R1#3"})

    def test_cross_rule_shadowing(self):
        """別のルールに先を取られる組 (勝つ設定, 負ける設定, キー) を固定する。
        どれも現状仕様として固定。#6 は R1#3〜5 > R4#7〜9 (かな押したままの F13+J/K/L が BS)。"""
        mods_all = ["left_command", "left_control", "left_option", "left_shift", "caps_lock"]
        pairs = set()
        for key in sorted({m.from_key for m in CFG.manipulators}):
            ms = CFG.by_key(key)
            names = sorted({c["name"] for m in ms for c in m.conditions if c["type"].startswith("variable_")})
            for combo in itertools.product([0, 1], repeat=len(names)):
                for app in APPS:
                    for inp in [JP, ROMAN]:
                        env = ks.Env(app, inp, dict(zip(names, combo)))
                        for r in range(len(mods_all) + 1):
                            for mods in itertools.combinations(mods_all, r):
                                hit = [m for m in ms if ks.modifiers_match(m, set(mods)) is not None
                                       and all(ks.condition_match(c, env) for c in m.conditions)]
                                for loser in hit[1:]:
                                    if loser.rule_index != hit[0].rule_index:
                                        pairs.add((name(hit[0]), name(loser), key))
        self.assertEqual(sorted(pairs), sorted([
            ("R0#0", "R7#0", "left_command"), ("R0#0", "R7#1", "left_command"),   # draw.io で左Cmd 2 回が効かない
            ("R1#3", "R4#7", "j"), ("R1#4", "R4#8", "k"), ("R1#5", "R4#9", "l"),  # #6
            ("R3#7", "R4#0", "f13"), ("R3#8", "R4#0", "f13"),                     # 英数+F13 = かな
            ("R4#32", "R5#0", "c"), ("R4#32", "R5#1", "c"), ("R4#32", "R6#0", "c"), ("R4#32", "R6#1", "c"),
            ("R4#33", "R5#0", "c"), ("R4#33", "R5#1", "c"), ("R4#33", "R6#0", "c"), ("R4#33", "R6#1", "c"),
            ("R4#45", "R8#0", "i"),                                               # F13+Cmd+I は '
        ]))

    def test_repeat_false_placement(self):
        """現状仕様として固定: repeat:false はウィンドウ移動の 5 つ (F13+1/2/X/C/C 2回) と、押すたびに開閉する F13+R (窓一覧)・英数+D (DragTray) だけ。
        F13+E (⌘W タブを閉じる)・F13+D (⇧⌘T)・英数+3 (BS) などは押しっぱなしで連打になり得る
        (キーリピートはシミュレーターで真似られないので、付き方だけを固定する)。"""
        with_false = sorted(name(m) for m in CFG.manipulators
                            if any(t.get("repeat") is False for t in m.to))
        self.assertEqual(with_false, ["R3#6", "R4#3", "R4#31", "R4#32", "R4#33", "R4#4", "R4#5"])
        self.assertNotIn("repeat", M(4, 23).to[0])   # F13+E = ⌘W
        self.assertEqual(M(4, 23).to, [{"key_code": "w", "modifiers": ["left_command"]}])
        self.assertNotIn("repeat", M(4, 28).to[0])   # F13+D = ⇧⌘T

    def test_every_flag_has_reset_path(self):
        """0 以外を立てる変数は、同じ設定の to_after_key_up か、待ちの両方 (invoked / canceled) で 0 に戻す。"""
        bad = []
        for m in CFG.manipulators:
            sets = [e["set_variable"] for seq in (m.to, m.to_if_alone) for e in seq if "set_variable" in e]
            for sv in sets:
                if sv["value"] == 0:
                    continue
                zero = {"name": sv["name"], "value": 0}
                after = any(e.get("set_variable") == zero for e in m.to_after_key_up)
                delayed = m.delayed and all(
                    any(e.get("set_variable") == zero for e in m.delayed.get(k, []))
                    for k in ("to_if_invoked", "to_if_canceled"))
                if not (after or delayed):
                    bad.append(f"{name(m)} {sv}")
        self.assertEqual(bad, [])

    def test_delayed_actions_have_both_branches(self):
        bad = [name(m) for m in CFG.manipulators
               if m.delayed and set(m.delayed) != {"to_if_invoked", "to_if_canceled"}]
        self.assertEqual(bad, [])

    def test_timing_parameters(self):
        """時間の数字を固定する (README の 300ms / 400ms / 500ms と、左Cmd の 300ms / 250ms)。"""
        got = {name(m): (m.raw.get("parameters") or {}) for m in CFG.manipulators if m.raw.get("parameters")}
        d, a = "basic.to_delayed_action_delay_milliseconds", "basic.to_if_alone_timeout_milliseconds"
        self.assertEqual(got, {
            "R1#0": {d: 300}, "R1#1": {d: 300}, "R1#2": {d: 300},
            "R4#33": {d: 400},
            "R5#1": {d: 500}, "R6#1": {d: 500},
            "R7#1": {d: 300, a: 250}, "R9#1": {d: 300, a: 250},
        })

    def test_parallels_branches_use_same_bundle_list(self):
        """Parallels の if / unless で分ける設定は、全部同じ bundle の並びを使う (片方だけ直す漏れを防ぐ)。"""
        lists = set()
        for m in CFG.manipulators:
            for c in m.conditions:
                if c["type"].startswith("frontmost_application") and any("parallels" in b for b in c["bundle_identifiers"]):
                    lists.add(tuple(c["bundle_identifiers"]))
        self.assertEqual(lists, {("^com\\.parallels\\.desktop\\.console$", "^com\\.parallels\\.winapp\\.")})

    def test_bundle_patterns_are_anchored(self):
        bad = [f"{name(m)} {b}" for m in CFG.manipulators for c in m.conditions
               if c["type"].startswith("frontmost_application") for b in c["bundle_identifiers"]
               if not b.startswith("^") or not (b.endswith("$") or b.endswith("\\."))]
        self.assertEqual(bad, [])

    def test_lazy_only_on_left_command_roles(self):
        lazy = sorted((name(m), t["key_code"]) for m in CFG.manipulators for t in m.to if t.get("lazy"))
        self.assertEqual(lazy, [("R7#0", "left_command"), ("R7#1", "left_command"),
                                ("R9#0", "left_control"), ("R9#1", "left_control")])

    def test_simple_modifications(self):
        self.assertEqual(CFG.simple, SIMPLE_EXPECTED)

    def test_counts(self):
        self.assertEqual([len(r["manipulators"]) for r in CFG.rules], [2, 6, 3, 11, 58, 2, 2, 2, 1, 2])


# ---------------------------------------------------------------------------
# 5. README との整合
# ---------------------------------------------------------------------------

def readme_table(title_cells):
    """見出し行が title_cells で始まる表の行 (セルのリスト) を返す。"""
    lines = read(README).splitlines()
    head = next(i for i, l in enumerate(lines)
                if [c.strip() for c in l.strip().strip("|").split("|")][:len(title_cells)] == title_cells)
    rows = []
    for l in lines[head + 2:]:
        if not l.startswith("|"):
            break
        rows.append([c.strip() for c in re.split(r"(?<!\\)\|", l.strip())[1:-1]])
    return rows


# README の表のキーの書き方 → complex で使うキー名 (simple_modifications の後)
README_KEY = {
    "`H` `J` `K` `L`": ["h", "j", "k", "l"],
    "`Q`": ["q"], "`W`": ["w"], "`E`": ["e"], "`A`": ["a"], "`S`": ["s"], "`D`": ["d"], "`F`": ["f"],
    "`R`": ["r"], "`1`": ["1"], "`2`": ["2"], "`C`": ["c"], "`X`": ["x"], "`3`": ["3"], "`4`": ["4"],
    "`7`": ["7"], "`8`": ["8"], "`¥`": ["international3"], "`^`": ["equal_sign"], "スペース右": ["f21"],
    "`G`": ["g"], "`Z`": ["z"], "`V`": ["v"],
    "`N`": ["n"], "`M`": ["m"], "`,`": ["comma"], "`.`": ["period"], "`Y`": ["y"], "`U`": ["u"],
    "`I`": ["i"], "`O`": ["o"], "`P`": ["p"], "`:`": ["quote"], "`-`": ["hyphen"], "`/`": ["slash"],
    "`[`": ["close_bracket"], "`]`": ["backslash"], "`_`": ["international1"],
    "`F13` (= 英数+F13)": ["f13"], "単押し": ["japanese_eisuu"],
}


def layer_keys(var):
    return {m.from_key for m in CFG.manipulators
            if {"type": "variable_if", "name": var, "value": 1} in m.conditions}


class Readme(unittest.TestCase):

    def test_f13_tables_cover_config(self):
        """README の F13 レイヤーの表と記号サブレイヤーの表のキー = 設定の F13 レイヤーのキー
        (クリックはセットアップ 4 に書いてあるので足す)。"""
        keys = set()
        for title in (["キー", "Mac 前面", "Parallels 前面 (Coherence Winアプリ)"], ["キー", "出力", "内訳 (JIS)"]):
            for cells in readme_table(title):
                keys |= set(README_KEY[cells[0]])
        self.assertEqual(keys | {"button1", "button2"}, layer_keys("f13_pressed"))

    def test_tab_table_covers_config(self):
        keys = set()
        for cells in readme_table(["キー", "機能"]):
            keys |= set(README_KEY.get(cells[0], [cells[0].strip("`").lower()]))
        self.assertEqual(keys - {"japanese_eisuu"}, layer_keys("tab_held"))

    def test_send_key_table(self):
        """README「F13レイヤー | 送出キー」の表 = 設定の出力。"""
        sym = {"⌃": "left_control", "⌥": "left_option", "⌘": "left_command"}
        want = {"`1`": (4, 3), "`2`": (4, 4), "`C`": (4, 33), "`C` 2回 (400ms 以内)": (4, 32), "`X`": (4, 5),
                "英数+`E`": (3, 5), "英数+`D`": (3, 6), "`¥`": (4, 55)}
        rows = readme_table(["F13レイヤー", "送出キー", "処理"])
        self.assertEqual({c[0] for c in rows}, set(want))
        for cells in rows:
            text = cells[1]
            mods = sorted(sym[ch] for ch in text if ch in sym)
            key = text.lstrip("⌃⌥⌘").lower()
            outs = [(k, sorted(m)) for k, m in M(*want[cells[0]]).outputs()]
            self.assertEqual(outs, [(key, mods)], cells)

    def test_simple_modifications_table(self):
        label = {"`Backspace`": "delete_or_backspace", "`Forward Delete`": "delete_forward",
                 "`-`": "hyphen", "`[`": "open_bracket", "`'`": "quote", "`;`": "semicolon",
                 "`Enter`": "return_or_enter", "右`Cmd`": "right_command", "右`Shift`": "right_shift",
                 "`Tab`": "tab", "英数": "japanese_eisuu", "かな": "japanese_kana"}
        out_label = {"英数 (= 英数(Tab)レイヤーのトリガ)": "japanese_eisuu", "`F13` (= F13レイヤーのトリガ)": "f13"}
        got = {}
        for src, dst in readme_table(["物理キー", "出力"]):
            if src == "左`Cmd` ⇔ 左`Ctrl`":
                got["left_command"], got["left_control"] = "left_control", "left_command"
                continue
            if src == "かな":
                got["japanese_kana"] = "f21" if dst.startswith("`F21`") else dst
                continue
            got[label[src]] = out_label.get(dst) or label[dst]
        self.assertEqual(got, CFG.simple)

    def test_timing_numbers_in_readme(self):
        text = read(README)
        self.assertIn("かな | `F21` (試し中: 300ms 以内", text)
        self.assertEqual(M(1, 2).delay_ms, 300)
        self.assertIn("`C` 2回 (400ms 以内)", text)
        self.assertEqual(M(4, 33).delay_ms, 400)
        self.assertIn("行選択+コピー (500ms以内)", text)
        self.assertEqual((M(5, 1).delay_ms, M(6, 1).delay_ms), (500, 500))


# ---------------------------------------------------------------------------
# 6. 網羅 (シミュレーターで当てたマニピュレーターの数)
# ---------------------------------------------------------------------------

def replay_scenarios():
    """判定表と状態遷移を流し直して、当てたマニピュレーターの集合を返す。"""
    HITS.clear()
    for r in F13_ROWS:
        for app in APPS:
            for mod in MODS:
                f13_case(app, JP, mod, r[0])
    for r in TAB_ROWS:
        for app in APPS:
            tab_case(app, JP, None, r[0])
    for r in BASE_ROWS:
        for app in APPS:
            play(app, JP, [T(r[0])])
    for mods in ([], ["left_shift"]):
        for app in APPS:
            play(app, JP, [D(m) for m in mods] + [T(RO)])
    for app in APPS:
        play(app, JP, [D(PCTRL), T("i")])
        play(app, JP, [D(PCMD), T("a")])
    for _, app, steps, _ in TRANSITIONS:
        try:
            play(app, JP, steps)
        except AssertionError:
            pass
    return set(HITS)


class Coverage(unittest.TestCase):

    def test_manipulator_hit_coverage(self):
        """判定表と状態遷移で、R1#1 (動かすと当たらない) 以外の 87 個を全部当てる。"""
        hit = replay_scenarios()
        missing = [name(m) for m in CFG.manipulators if id(m) not in hit]
        print(f"\n  当てたマニピュレーター {len(CFG.manipulators) - len(missing)}/{len(CFG.manipulators)}"
              f" 当たらない {missing}", file=sys.stderr)
        self.assertEqual(missing, ["R1#1"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
