"""シミュレーター (tests/karabiner_sim.py) 自身の検査。python3 -I tests/test_karabiner_sim.py

知らない機能を黙って無視せず UnsupportedFeature で止まること (真似の漏れに気づくための作り) と、
設定の読み込み・時間の扱いの端を確かめる。karabiner.json は読まず、小さな設定をその場で作る。
"""

import json
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True

import karabiner_sim as ks  # noqa: E402


def manip(**kw):
    raw = {"type": "basic", "from": {"key_code": "a"}, "to": [{"key_code": "b"}]}
    raw.update(kw)
    return raw


def config(manipulators, profile_extra=None):
    data = {"profiles": [{"selected": True, "complex_modifications": {"rules": [
        {"description": "t", "manipulators": manipulators}]}, **(profile_extra or {})}]}
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as fp:
        json.dump(data, fp)
    try:
        return ks.Config(fp.name)
    finally:
        os.unlink(fp.name)


class Unsupported(unittest.TestCase):

    def test_unknown_manipulator_key(self):
        with self.assertRaises(ks.UnsupportedFeature):
            ks.Manipulator(manip(to_if_held_down=[{"key_code": "c"}]), 0, "", 0)

    def test_unknown_type(self):
        with self.assertRaises(ks.UnsupportedFeature):
            ks.Manipulator(manip(type="mouse_motion_to_scroll"), 0, "", 0)

    def test_unknown_from_key(self):
        with self.assertRaises(ks.UnsupportedFeature):
            ks.Manipulator(manip(**{"from": {"simultaneous": [{"key_code": "a"}]}}), 0, "", 0)

    def test_unknown_parameter(self):
        with self.assertRaises(ks.UnsupportedFeature):
            ks.Manipulator(manip(parameters={"basic.to_if_held_down_threshold_milliseconds": 1}), 0, "", 0)

    def test_unknown_to_key(self):
        with self.assertRaises(ks.UnsupportedFeature):
            ks.Manipulator(manip(to=[{"shell_command": "say hi"}]), 0, "", 0)

    def test_frontmost_with_file_paths(self):
        c = {"type": "frontmost_application_if", "file_paths": ["x"], "bundle_identifiers": ["y"]}
        with self.assertRaises(ks.UnsupportedFeature):
            ks.condition_match(c, ks.Env())

    def test_unknown_condition_type(self):
        with self.assertRaises(ks.UnsupportedFeature):
            ks.condition_match({"type": "device_if", "identifiers": []}, ks.Env())


class Basics(unittest.TestCase):

    def test_profile_and_keyboard_simple_modifications(self):
        """プロフィール直下と is_keyboard だけの機器の simple_modifications を両方読む。機器の方が後で上書き。
        is_keyboard 以外の識別子を持つ機器 (特定の機種) は読まない。"""
        cfg = config([manip()], {
            "simple_modifications": [{"from": {"key_code": "x"}, "to": [{"key_code": "y"}]},
                                     {"from": {"key_code": "p"}, "to": [{"key_code": "q"}]}],
            "devices": [
                {"identifiers": {"is_keyboard": True}, "simple_modifications": [
                    {"from": {"key_code": "p"}, "to": [{"key_code": "r"}]}]},
                {"identifiers": {"is_keyboard": True, "vendor_id": 1}, "simple_modifications": [
                    {"from": {"key_code": "z"}, "to": [{"key_code": "w"}]}]},
            ]})
        self.assertEqual(cfg.simple, {"x": "y", "p": "r"})

    def test_time_cannot_go_backwards(self):
        sim = ks.Simulator(config([manip()]))
        sim.advance(100)
        with self.assertRaises(ValueError):
            sim.advance(99)

    def test_to_event_without_key_is_skipped(self):
        """キーも変数も無い to の要素 (repeat だけ等) は何も出さない。"""
        sim = ks.Simulator(config([manip(to=[{"repeat": False}, {"key_code": "b"}])]))
        sim.tap("a", 10)
        self.assertEqual(sim.taps(), ["b"])

    def test_defaults(self):
        """parameters が無い時の既定値 (Karabiner の既定: 待ち 500ms、単押し 1000ms)。"""
        m = ks.Manipulator(manip(), 0, "", 0)
        self.assertEqual((m.delay_ms, m.alone_ms), (500, 1000))

    def test_mandatory_and_optional(self):
        m = ks.Manipulator(manip(**{"from": {"key_code": "a", "modifiers": {
            "mandatory": ["command"], "optional": ["shift"]}}}), 0, "", 0)
        self.assertEqual(ks.modifiers_match(m, {"left_command"}), {"left_command"})
        self.assertEqual(ks.modifiers_match(m, {"right_command", "left_shift"}), {"right_command"})
        self.assertIsNone(ks.modifiers_match(m, {"left_command", "left_option"}))
        self.assertIsNone(ks.modifiers_match(m, {"left_shift"}))
        bare = ks.Manipulator(manip(), 0, "", 0)   # modifiers が無い from は修飾キー無しの時だけ
        self.assertEqual(ks.modifiers_match(bare, set()), set())
        self.assertIsNone(ks.modifiers_match(bare, {"left_shift"}))

    def test_to_if_alone_timeout(self):
        cfg = config([manip(to=[{"key_code": "left_shift"}], to_if_alone=[{"key_code": "escape"}],
                            parameters={"basic.to_if_alone_timeout_milliseconds": 200})])
        sim = ks.Simulator(cfg)
        sim.tap("a", 0, hold_ms=200)
        sim.tap("a", 300, hold_ms=201)
        self.assertEqual(sim.taps(), ["escape"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
