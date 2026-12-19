"""VM 内 AHK (karabiner/assets/ahk/parallels_window_move.ahk) の静的な検査。python3 -I tests/test_ahk_static.py

AHK は Windows でしか動かないので、ここでは読むだけ:
  - ホットキーの一覧と、それぞれの動作 (Send の中身・呼ぶ関数)
  - Karabiner が Parallels 前面で送るトンネル ⇔ AHK のホットキー ⇔ README の表
  - 修飾キーの完全一致: AHK v2 のホットキーは先頭に * (ワイルドカード) が無いと、余分な修飾キーが
    押されている時は発火しない (AutoHotkey v2 ドキュメント「Hotkeys」の Modifier Symbols、
    * = "Wildcard: Fire the hotkey even if extra modifiers are being held down")。
    Karabiner の F13 / 英数レイヤーは押している修飾キーを出力に乗せる (optional any) ので、
    F13+Shift+W などは ⌃⌥⇧⌘L になり AHK を素通りする。これを現状仕様として固定し報告する (#8)

見出しの印は test_karabiner_spec.py と同じ (「現状仕様として固定」/「不具合」)。
"""

import os
import re
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True

import karabiner_sim as ks  # noqa: E402

AHK = os.path.join(ROOT, "karabiner", "assets", "ahk", "parallels_window_move.ahk")
README = os.path.join(ROOT, "README.md")
KARABINER_JSON = os.environ.get("KARABINER_JSON") or os.path.join(ROOT, "karabiner", "karabiner.json")
CFG = ks.Config(KARABINER_JSON)



def read(path):
    with open(path, encoding="utf-8") as fp:
        return fp.read()


SRC = read(AHK)
AHK_MOD = {"^": "ctrl", "!": "alt", "#": "win", "+": "shift"}
# Mac 側の修飾キーが Parallels で Windows の何になるか (Ctrl→Ctrl、Opt→Alt、Cmd→Win)
MAC_TO_WIN = {"⌃": "ctrl", "⌥": "alt", "⌘": "win", "⇧": "shift"}


def hotkeys():
    """[(前置記号, 修飾キーの集合, キー (小文字), 右辺)]"""
    out = []
    for line in SRC.splitlines():
        m = re.match(r"\s*([*~$]*)([\^!#+]*)(\w+)::(.*)$", line)
        if m:
            body = re.sub(r"\s*;.*$", "", m.group(4)).strip()
            out.append((m.group(1), frozenset(AHK_MOD[c] for c in m.group(2)), m.group(3).lower(), body))
    return out


def functions():
    return re.findall(r"^(\w+)\(\)\s*\{", SRC, re.M)


def token_to_win(token):
    """'⌃⌥⌘h' → (frozenset({'ctrl','alt','win'}), 'h')"""
    i = 0
    while i < len(token) and token[i] in MAC_TO_WIN:
        i += 1
    return frozenset(MAC_TO_WIN[c] for c in token[:i]), token[i:]


def ahk_fires(token):
    """AHK v2 の判定 (ワイルドカードが無ければ修飾キーの完全一致) で、発火するホットキーの右辺を返す。"""
    mods, key = token_to_win(token)
    for prefix, hmods, hkey, body in hotkeys():
        if hkey != key:
            continue
        if hmods == mods or ("*" in prefix and hmods <= mods):
            return body
    return None


def parallels_taps(steps, app=ks.PARALLELS_WINAPP):
    sim = ks.Simulator(CFG, app, ks.JAPANESE)
    for kind, k in steps:
        (sim.down if kind == "d" else sim.up)(k, sim.now + 40)
    sim.release_all()
    return sim.taps()


EISUU, TAB, PCTRL, PCMD = "japanese_eisuu", "tab", "left_control", "left_command"

# Parallels 前面でトンネルを送る操作 (README のトンネル表の「送出元」)
TUNNEL_OPS = {
    "英数": [("d", TAB)],
    "英数+F13": [("d", TAB), ("d", EISUU)],
    "F13+Q": [("d", EISUU), ("d", "q")],
    "F13+W": [("d", EISUU), ("d", "w")],
    "F13+A": [("d", EISUU), ("d", "a")],
    "F13+S": [("d", EISUU), ("d", "s")],
    "F13+Z": [("d", EISUU), ("d", "z")],
}


class AhkStatic(unittest.TestCase):

    def test_directives(self):
        self.assertTrue(SRC.startswith("#Requires AutoHotkey v2.0\n"))
        self.assertIn("\n#SingleInstance Force\n", SRC)

    def test_hotkey_list(self):
        """ホットキーと動作の一覧を固定する。"""
        self.assertEqual([(p, sorted(m), k, b) for p, m, k, b in hotkeys()], [
            ("", ["ctrl"], "f19", "ImeOff()"),
            ("", ["alt", "ctrl", "win"], "k", 'Send("{vkF2}")'),
            ("", ["alt", "ctrl", "win"], "l", 'Send("!{Right}")'),
            ("", ["alt", "ctrl", "win"], "u", "SwitchTabPrev()"),
            ("", ["alt", "ctrl", "win"], "o", "SwitchTabNext()"),
            ("", ["alt", "ctrl", "win"], "h", 'Send("!{Left}")'),
            ("", ["alt", "ctrl", "win"], "z", "CloseTabsToRight()"),
        ])

    def test_no_wildcard_prefix(self):
        """現状仕様として固定 (#8): どのホットキーにも * が無い (余分な修飾キーがあると発火しない)。"""
        self.assertEqual([k for p, _, k, _ in hotkeys() if "*" in p], [])

    def test_functions_defined_once(self):
        called = set(re.findall(r"::\s*(\w+)\(\)", SRC))
        defs = functions()
        self.assertEqual(sorted(defs), sorted(set(defs)), "同じ名前の関数が 2 つある")
        self.assertEqual(called - set(defs), set(), "定義されていない関数を呼んでいる")
        self.assertEqual(set(defs), {"ImeOff", "SwitchTabPrev", "SwitchTabNext", "CloseTabsToRight"})

    def test_function_bodies(self):
        """関数の中身 (README / AHK 冒頭のコメントに書いてある動作)。"""
        def body(name):
            return re.search(rf"^{name}\(\)\s*\{{(.*?)^\}}", SRC, re.M | re.S).group(1)
        prev, nxt, close, ime = body("SwitchTabPrev"), body("SwitchTabNext"), body("CloseTabsToRight"), body("ImeOff")
        # Explorer = Ctrl+Shift+Tab / Ctrl+Tab、ほか = Ctrl+PgUp / Ctrl+PgDn (README の F13 レイヤー表)
        self.assertIn('if WinActive("ahk_class CabinetWClass")\n        Send("^+{Tab}")\n    else\n        Send("^{PgUp}")', prev)
        self.assertIn('if WinActive("ahk_class CabinetWClass")\n        Send("^{Tab}")\n    else\n        Send("^{PgDn}")', nxt)
        # Tsuzuri にだけ Alt+Shift+Z、ほかでは何もしない (README の F13+Z の Parallels 列)
        self.assertEqual(re.sub(r"\s+", " ", close).strip(), 'if WinActive("ahk_exe Tsuzuri.exe") Send("!+z")')
        # IME OFF は WM_IME_CONTROL(0x283) / IMC_SETOPENSTATUS(0x006) / 0 を、SMTO_ABORTIFHUNG(0x2) 200ms で
        self.assertIn('"UInt", 0x283, "Ptr", 0x006, "Ptr", 0', ime)
        self.assertIn('"UInt", 0x2, "UInt", 200', ime)
        self.assertIn('Send("{vkF2}{vk19}")', ime)   # IME 窓が取れない時だけキー送出

    def test_header_comment_matches_hotkeys(self):
        """AHK 冒頭のコメントの一覧 = ホットキーの一覧。"""
        names = {"Ctrl": "ctrl", "Alt": "alt", "Win": "win"}
        listed = set()
        for m in re.finditer(r"^;\s+((?:(?:Ctrl|Alt|Win)\+)+)(\w+)\s+=", SRC, re.M):
            listed.add((frozenset(names[x] for x in m.group(1).strip("+").split("+")), m.group(2).lower()))
        self.assertEqual(listed, {(m, k) for _, m, k, _ in hotkeys()})

    def test_no_digit_tunnels(self):
        """README: トンネルのキーに数字は使わない。"""
        self.assertEqual([k for _, m, k, _ in hotkeys() if {"ctrl", "win"} <= m and k.isdigit()], [])

    def test_parallels_tunnels_reach_ahk(self):
        """修飾キー無しで操作した時、Karabiner の出力に AHK のホットキーが過不足なく当たる。"""
        fired = {}
        for op, steps in TUNNEL_OPS.items():
            for app in (ks.PARALLELS_CONSOLE, ks.PARALLELS_WINAPP):
                taps = parallels_taps(steps, app)
                fired[(op, app)] = [ahk_fires(t) for t in taps]
        want = {
            "英数": ["ImeOff()"],
            "英数+F13": ["ImeOff()", 'Send("{vkF2}")'],
            "F13+Q": ['Send("!{Left}")'], "F13+W": ['Send("!{Right}")'],
            "F13+A": ["SwitchTabPrev()"], "F13+S": ["SwitchTabNext()"], "F13+Z": ["CloseTabsToRight()"],
        }
        for (op, app), got in fired.items():
            self.assertEqual(got, want[op], (op, app))
        used = {b for v in want.values() for b in v}
        self.assertEqual(used, {b for _, _, _, b in hotkeys()}, "使われないホットキーがある")

    def test_extra_modifier_falls_through(self):
        """現状仕様として固定 (#8): 修飾キーを足すと AHK が発火しない組の一覧。
        Shift は全トンネルで素通り (Windows に ⌃⌥⇧Win+英字 が届く)。Option は Alt を含むトンネルでは
        元から Alt なので発火し、⌃F19 (英数) だけ素通り。物理 Ctrl / 物理 Cmd は Parallels では Ctrl なので発火する。"""
        mods = {"Shift": "left_shift", "Option": "left_option", "物理Ctrl": PCTRL, "物理Cmd": PCMD}
        miss = []
        for op, steps in TUNNEL_OPS.items():
            for label, mod in mods.items():
                taps = parallels_taps([("d", mod)] + steps)
                for t in taps:
                    if ahk_fires(t) is None:
                        miss.append(f"{label}+{op}: {t}")
        self.assertEqual(sorted(miss), sorted([
            "Shift+英数: ⌃⇧f19",
            "Shift+英数+F13: ⌃⇧f19", "Shift+英数+F13: ⌃⌥⇧⌘k",
            "Shift+F13+Q: ⌃⌥⇧⌘h", "Shift+F13+W: ⌃⌥⇧⌘l", "Shift+F13+A: ⌃⌥⇧⌘u",
            "Shift+F13+S: ⌃⌥⇧⌘o", "Shift+F13+Z: ⌃⌥⇧⌘z",
            "Option+英数: ⌃⌥f19", "Option+英数+F13: ⌃⌥f19",
        ]))

    def test_readme_tunnel_table_lists_every_hotkey(self):
        """README は「現在の割り当ては下表のとおり」と書くので、AHK のホットキーが全部表にある (#12 で ⌃⌥⌘Z の行を足した)。"""
        text = read(README)
        sec = text[text.index("| トンネルキー | 送出元 | VM 内 AHK の動作 |"):]
        sec = sec[:sec.index("\n\n")]
        listed = set()
        for cell in re.findall(r"^\| `([^`]+)` \|", sec, re.M):
            mods, key = token_to_win(cell.lower())
            listed.add((mods, key))
        self.assertEqual(listed, {(m, k) for _, m, k, _ in hotkeys()})

    def test_readme_tunnel_actions(self):
        """README のトンネル表の各行の動作が AHK の右辺と合う。"""
        text = read(README)
        want = {
            "`⌃F19`": ("英数 (Parallels前面)", "Win IME OFF", "ImeOff()"),
            "`⌃⌥⌘K`": ("英数+F13 (Parallels前面)", "Win IME ON (ひらがな)", 'Send("{vkF2}")'),
            "`⌃⌥⌘H`": ("F13+Q", "Alt+Left (戻る)", 'Send("!{Left}")'),
            "`⌃⌥⌘L`": ("F13+W", "Alt+Right (進む)", 'Send("!{Right}")'),
            "`⌃⌥⌘U`": ("F13+A", "前タブ", "SwitchTabPrev()"),
            "`⌃⌥⌘O`": ("F13+S", "次タブ", "SwitchTabNext()"),
        }
        bodies = {(m, k): b for _, m, k, b in hotkeys()}
        for cell, (src, action, body) in want.items():
            line = next(l for l in text.splitlines() if l.startswith(f"| {cell} |"))
            cells = [c.strip() for c in line.strip("|").split("|")]
            self.assertEqual(cells[1], src, cell)
            self.assertTrue(cells[2].startswith(action), cell)
            self.assertEqual(bodies[token_to_win(cell.strip("`").lower())], body, cell)


if __name__ == "__main__":
    unittest.main(verbosity=2)
