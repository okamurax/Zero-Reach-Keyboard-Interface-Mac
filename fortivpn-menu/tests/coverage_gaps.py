"""llvm-cov export の JSON から、分岐ごとの「真・偽それぞれ何回通ったか」を出す (python3 -I)。

Swift の網羅情報には llvm の分岐 (branch) 領域が入らない (llvm-cov report の Branches が 0 になる) ので、
領域 (region) の回数から分岐の両側を割り出す:
  * if / guard / while の本体 `{`: 真 = 本体の回数、偽 = 直前の領域の回数 - 本体の回数
  * `a || b` の b: a が偽 = b の回数、a が真 = 直前 - b
  * `a && b` の b: a が真 = b の回数、a が偽 = 直前 - b
  * `x ?? y` の y: nil = y の回数、nil でない = 直前 - y
  * `c ? x : y` の x と y: それぞれの回数
  * switch の case: その case に来た回数 (0 なら通っていない)
`if let a = x, b, c {` のようなカンマ区切りの条件は Swift が条件ごとの領域を作らないので、まとめて 1 つの分岐として数える。
使い方: coverage_gaps.py <export.json> <ファイル名の末尾>
"""
import json
import re
import sys


def main():
    data = json.load(open(sys.argv[1]))
    want = sys.argv[2]
    f = next(x for x in data["data"][0]["files"] if x["filename"].endswith(want))
    src = open(f["filename"], encoding="utf-8").read().split("\n")
    segs = f["segments"]
    outcomes = []   # (行, 種類, 側, 回数)
    unknown_zero = []
    for i, (line, col, count, has_count, entry, gap) in enumerate(segs):
        if not (has_count and entry) or gap or i == 0:
            continue
        parent = segs[i - 1][2]
        text = src[line - 1]
        before = text.encode("utf-8")[:col - 1].decode("utf-8", "ignore")
        here = text.encode("utf-8")[col - 1:].decode("utf-8", "ignore")
        b = before.rstrip()
        closure = before.count("(") > before.count(")")   # 括弧の中の { は閉包で、if の本体ではない
        if here.startswith("{") and not closure and re.search(r"\b(if|guard|while)\b", before) and count <= parent:
            kind = re.search(r"\b(if|guard|while)\b", before).group(1)
            outcomes += [(line, kind, "真", count), (line, kind, "偽", parent - count)]
        elif here.startswith("{") and b.endswith("else"):
            outcomes += [(line, "else", "通過", count)]
        elif b.endswith("||") and count <= parent:
            outcomes += [(line, "||", "左が偽", count), (line, "||", "左が真", parent - count)]
        elif b.endswith("&&") and count <= parent:
            outcomes += [(line, "&&", "左が真", count), (line, "&&", "左が偽", parent - count)]
        elif b.endswith("??") and count <= parent:
            outcomes += [(line, "??", "nil", count), (line, "??", "nil でない", parent - count)]
        elif b.endswith("?") and not b.endswith("??"):
            outcomes += [(line, "?:", "真", count)]
        elif b.endswith(":") and " ? " in before:
            outcomes += [(line, "?:", "偽", count)]
        elif re.match(r"\s*(case\b|default\b)", here):
            outcomes += [(line, "case", here.strip().split(":")[0][:40], count)]
        elif count == 0:
            unknown_zero.append((line, col, here.strip()[:60]))
    total = len(outcomes)
    covered = sum(1 for o in outcomes if o[3] > 0)
    print(f"分岐の側 (領域から割り出し): {covered}/{total} = {100.0 * covered / max(total, 1):.1f}%")
    missing = [o for o in outcomes if o[3] <= 0]
    if missing:
        print("通っていない分岐の側:")
        for line, kind, side, _ in missing:
            print(f"  {want}:{line} {kind} {side}    {src[line - 1].strip()[:90]}")
    else:
        print("通っていない分岐の側: なし")
    if unknown_zero:
        print("通っていない領域 (分岐以外):")
        for line, col, t in unknown_zero:
            print(f"  {want}:{line}:{col} {t}")
    if "-v" in sys.argv:
        for o in outcomes:
            print("   ", o)


if __name__ == "__main__":
    main()
