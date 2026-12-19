"""karabiner.json の検査の検出力を測る (設定の変異)。python3 -I tests/karabiner_mutate.py

karabiner.json を読み、写しに 1 か所だけ変異を入れて一時ファイルへ書き、
既存の tests/test_karabiner.py と tests/test_karabiner_spec.py・tests/test_ahk_static.py を
その写しに向けて回す。本物の karabiner.json・配布先 (~/.config/karabiner) には触らない。
変異前から落ちる検査 (不具合の検査) は除き、新しく落ちる検査があれば「検出」。

変異の種類:
  条件の反転 (_if ↔ _unless) / 条件の削除 / to のキーの差し替え / to の修飾キーの削除 /
  set_variable の値の反転 / 待ち時間・単押し時間の倍化 / from の optional の削除 /
  from の mandatory の差し替え (left_command ↔ left_control 等) / 同じルール内で隣と順番を入れ替え /
  simple_modifications の 1 行削除

Karabiner 付属の lint (karabiner_cli) は回さない (変異ごとに外部プロセスになるため)。
回数を減らすため FUZZ_N / PROP_N を 300 にする。並列数は MUTATE_JOBS (既定は CPU 数)。
"""

import copy
import io
import json
import multiprocessing
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
os.environ.setdefault("FUZZ_N", "300")
os.environ.setdefault("PROP_N", "300")

SRC = os.environ.get("KARABINER_JSON") or os.path.join(ROOT, "karabiner", "karabiner.json")
SKIP = {"test_karabiner_lint"}
OTHER_MOD = {"left_command": "left_control", "left_control": "left_command", "shift": "option",
             "command": "control", "control": "command", "option": "shift"}


def profile(data):
    return next(p for p in data["profiles"] if p.get("selected"))


def mutants(data):
    """(説明, 変異を入れる関数) を並べる。関数は data の写しを受けて書き換える。"""
    out = []
    rules = profile(data)["complex_modifications"]["rules"]
    for ri, rule in enumerate(rules):
        for mi, m in enumerate(rule["manipulators"]):
            tag = f"R{ri}#{mi}"

            def at(d, ri=ri, mi=mi):
                return profile(d)["complex_modifications"]["rules"][ri]["manipulators"][mi]

            for ci, c in enumerate(m.get("conditions", [])):
                flipped = c["type"].replace("_if", "_unless") if c["type"].endswith("_if") else c["type"].replace("_unless", "_if")
                what = c.get("name") or c["type"].split("_")[0]
                out.append((f"{tag} 条件 {ci} ({what}) を {flipped} に",
                            lambda d, at=at, ci=ci, f=flipped: at(d)["conditions"][ci].__setitem__("type", f)))
                out.append((f"{tag} 条件 {ci} ({what}) を削除",
                            lambda d, at=at, ci=ci: at(d)["conditions"].pop(ci)))
            for seq in ("to", "to_after_key_up", "to_if_alone"):
                for ei, e in enumerate(m.get(seq, [])):
                    k = e.get("key_code") or e.get("pointing_button")
                    if k:
                        field = "key_code" if "key_code" in e else "pointing_button"
                        new = ("button3" if field == "pointing_button" else "a" if k != "a" else "b")
                        out.append((f"{tag} {seq}[{ei}] のキー {k} → {new}",
                                    lambda d, at=at, seq=seq, ei=ei, f=field, n=new: at(d)[seq][ei].__setitem__(f, n)))
                    if e.get("modifiers"):
                        out.append((f"{tag} {seq}[{ei}] の修飾キー {e['modifiers'][0]} を削除",
                                    lambda d, at=at, seq=seq, ei=ei: at(d)[seq][ei]["modifiers"].pop(0)))
                    if "set_variable" in e:
                        sv = e["set_variable"]
                        out.append((f"{tag} {seq}[{ei}] {sv['name']}={sv['value']} → {1 - sv['value']}",
                                    lambda d, at=at, seq=seq, ei=ei: at(d)[seq][ei]["set_variable"].__setitem__(
                                        "value", 1 - at(d)[seq][ei]["set_variable"]["value"])))
            for branch in (m.get("to_delayed_action") or {}):
                for ei, e in enumerate(m["to_delayed_action"][branch]):
                    if "set_variable" in e:
                        out.append((f"{tag} {branch}[{ei}] {e['set_variable']['name']} の値を反転",
                                    lambda d, at=at, b=branch, ei=ei: at(d)["to_delayed_action"][b][ei]["set_variable"].__setitem__(
                                        "value", 1 - at(d)["to_delayed_action"][b][ei]["set_variable"]["value"])))
            for pk, pv in (m.get("parameters") or {}).items():
                out.append((f"{tag} {pk.split('.')[-1]} {pv} → {pv * 2}",
                            lambda d, at=at, pk=pk, pv=pv: at(d)["parameters"].__setitem__(pk, pv * 2)))
            mods = m["from"].get("modifiers", {})
            if mods.get("optional"):
                out.append((f"{tag} from の optional {mods['optional']} を削除",
                            lambda d, at=at: at(d)["from"]["modifiers"].pop("optional")))
            for i, mm in enumerate(mods.get("mandatory", [])):
                out.append((f"{tag} from の mandatory {mm} → {OTHER_MOD[mm]}",
                            lambda d, at=at, i=i, mm=mm: at(d)["from"]["modifiers"]["mandatory"].__setitem__(i, OTHER_MOD[mm])))
            if mi + 1 < len(rule["manipulators"]):
                def swap(d, ri=ri, mi=mi):
                    ms = profile(d)["complex_modifications"]["rules"][ri]["manipulators"]
                    ms[mi], ms[mi + 1] = ms[mi + 1], ms[mi]
                out.append((f"R{ri} の #{mi} と #{mi + 1} の順番を入れ替え", swap))
    dev = next(d for d in profile(data)["devices"] if d["identifiers"] == {"is_keyboard": True})
    for si, sm in enumerate(dev["simple_modifications"]):
        def drop(d, si=si):
            next(x for x in profile(d)["devices"] if x["identifiers"] == {"is_keyboard": True})["simple_modifications"].pop(si)
        out.append((f"simple_modifications {sm['from']['key_code']} → {sm['to'][0]['key_code']} を削除", drop))
    return out


_MODS = {}


def _init():
    import karabiner_sim as ks
    import test_karabiner as old
    import test_karabiner_spec as spec
    import test_ahk_static as ahk
    _MODS.update(ks=ks, old=old, spec=spec, ahk=ahk)


def _run_suites(path):
    ks, old, spec, ahk = _MODS["ks"], _MODS["old"], _MODS["spec"], _MODS["ahk"]
    failed = {}
    try:
        spec.use_config(path)
        cfg = ks.Config(path)
    except Exception as e:   # 読み込めない設定 (シミュレーターが知らない形) は全部の検査で検出扱い
        return {"old": {f"読み込み失敗 {e}"}, "new": {f"読み込み失敗 {e}"}}
    old.CFG = cfg
    ahk.CFG = cfg
    for label, mods in (("old", [old]), ("new", [spec, ahk])):
        suite = unittest.TestSuite()
        for mod in mods:
            for t in unittest.defaultTestLoader.loadTestsFromModule(mod):
                for case in t:
                    if case._testMethodName not in SKIP:
                        suite.addTest(case)
        err, sys.stderr = sys.stderr, io.StringIO()   # 検査が出す計測の表示を黙らせる
        try:
            res = unittest.TextTestRunner(stream=io.StringIO(), verbosity=0).run(suite)
        finally:
            sys.stderr = err
        failed[label] = {c.id() for c, _ in res.failures + res.errors}
    return failed


def _job(args):
    desc, text = args
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as fp:
        fp.write(text)
    try:
        return desc, _run_suites(fp.name)
    finally:
        os.unlink(fp.name)


def static_equivalent(a, b):
    """2 つの設定で、どのキー・変数の組 (0/1)・アプリ・入力・修飾キーでも当たる設定の中身が同じか。
    同じなら、その変異は検査では見分けようがない (同値の変異)。"""
    import itertools
    ks = _MODS["ks"]
    if a.simple != b.simple:
        return False
    mods_all = ["left_command", "left_control", "left_option", "left_shift", "caps_lock"]
    keys = {m.from_key for m in a.manipulators} | {m.from_key for m in b.manipulators}
    for key in keys:
        names = sorted({c["name"] for cfg in (a, b) for m in cfg.by_key(key)
                        for c in m.conditions if c["type"].startswith("variable_")})
        for combo in itertools.product([0, 1], repeat=len(names)):
            for app in ks.APPS:
                for inp in ks.INPUTS:
                    env = ks.Env(app, inp, dict(zip(names, combo)))
                    for r in range(len(mods_all) + 1):
                        for mods in itertools.combinations(mods_all, r):
                            ma, _ = ks.first_match(a.by_key(key), key, set(mods), env)
                            mb, _ = ks.first_match(b.by_key(key), key, set(mods), env)
                            # 当たった設定の動き (条件は「当たったか」に既に効いているので比べない)
                            ra = None if ma is None else {k: v for k, v in ma.raw.items() if k not in ("description", "conditions")}
                            rb = None if mb is None else {k: v for k, v in mb.raw.items() if k not in ("description", "conditions")}
                            if ra != rb:
                                return False
    return True


def main():
    with open(SRC, encoding="utf-8") as fp:
        data = json.load(fp)
    jobs = []
    for desc, fn in mutants(data):
        d = copy.deepcopy(data)
        fn(d)
        jobs.append((desc, json.dumps(d, ensure_ascii=False)))
    _init()
    base = _run_suites(SRC)
    print(f"変異前から落ちる検査: 既存 {sorted(base['old'])} / 新 {sorted(base['new'])}")
    ctx = multiprocessing.get_context("fork")
    with ctx.Pool(int(os.environ.get("MUTATE_JOBS", os.cpu_count() or 4)), initializer=_init) as pool:
        results = pool.map(_job, jobs, chunksize=4)
    old_k = new_k = 0
    survivors, old_only = [], []
    by_test = {}
    for desc, f in results:
        o = bool(f["old"] - base["old"])
        n = bool(f["new"] - base["new"])
        old_k += o
        new_k += n
        for t in f["new"] - base["new"]:
            by_test[t.split(".")[-2]] = by_test.get(t.split(".")[-2], 0) + 1
        if not (o or n):
            survivors.append(desc)
        elif o and not n:
            old_only.append(desc)
    total = len(results)
    print(f"変異 {total} 個")
    print(f"  既存の test_karabiner.py だけで検出: {old_k}/{total}")
    print(f"  新しい検査 (spec + ahk) で検出:      {new_k}/{total}")
    print(f"  どちらかで検出:                      {total - len(survivors)}/{total}")
    print("  新しい検査の class ごとの検出数:", dict(sorted(by_test.items())))
    if old_only:
        print("既存だけが検出した変異:")
        for s in old_only:
            print("  ", s)
    ks = _MODS["ks"]
    orig = ks.Config(SRC)
    texts = dict(jobs)
    equiv, dead, other = [], [], []
    for desc in survivors:
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8") as fp:
            fp.write(texts[desc])
        try:
            same = static_equivalent(orig, ks.Config(fp.name))
        finally:
            os.unlink(fp.name)
        if same:
            equiv.append(desc)
        elif desc.startswith("R1#1 "):
            dead.append(desc)
        else:
            other.append(desc)
    print(f"生き残り {len(survivors)} 個 = 静的に同値 {len(equiv)} + 動かすと当たらない R1#1 の変異 {len(dead)}"
          f" + 見分けられるはずの物 {len(other)}")
    for title, xs in (("静的に同値", equiv), ("R1#1 (死に設定) の変異", dead), ("見分けられるはずの物", other)):
        if xs:
            print(f"{title}:")
            for x in xs:
                print("  ", x)


if __name__ == "__main__":
    main()
