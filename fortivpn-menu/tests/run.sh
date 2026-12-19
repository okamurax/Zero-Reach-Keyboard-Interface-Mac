#!/bin/sh
# FortiVPNMenu のテスト。このフォルダの中だけで完結する (リポジトリ本体の tests/ とは別)。
# アプリはビルドも起動もしない (build.sh は動いているアプリを止めるので使わない)。root も sudo も VPN も使わない。
#
#   tests/run.sh              アプリの型検査 + FortiVPNCore.swift の単体テスト + setup.sh のテスト
#   tests/run.sh --coverage   上に加えて FortiVPNCore.swift の分岐網羅を出す
#   tests/run.sh --mutation   ミューテーションテスト (FortiVPNCore.swift の写しを 1 か所ずつ変えて試す。数分かかる)
#
# 環境変数: FUZZ_SEED (乱数の種) FUZZ_N (ファズ・性質テストの回数) SHELL_N (osascript / sh / setup.sh を呼ぶ回数) TEST_FILTER
# 直っていない欠陥のテスト ([欠陥 …] の付いたもの) は落ちるので、終了コードは 1 になる。
set -u
cd "$(dirname "$0")/.."
export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk   # build.sh と同じ
WORK=$(mktemp -d "${TMPDIR:-/tmp}/fortivpn-tests.XXXXXX")
trap 'chmod -R u+w "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
export TMPDIR="$WORK/"
mode=${1:-}
status=0

echo "== アプリの型検査 (build.sh と同じファイルの組) =="
srcs=$(sed -n 's/^swiftc .* -o "[^"]*" //p' build.sh)
[ -n "$srcs" ] || { echo "build.sh から swiftc のファイルを読めません" >&2; exit 2; }
# shellcheck disable=SC2086 # ファイル名は空白を含まない
if swiftc -typecheck -swift-version 5 $srcs; then echo "OK: $srcs"; else status=1; fi

echo
echo "== FortiVPNCore.swift の単体テスト =="
if [ "$mode" = --coverage ]; then
    cov="-profile-generate -profile-coverage-mapping"
else
    cov=""
fi
# shellcheck disable=SC2086
swiftc -Onone -swift-version 5 $cov -o "$WORK/coretests" FortiVPNCore.swift tests/TestKit.swift tests/SiteTests.swift \
    tests/ValidationTests.swift tests/TunnelTests.swift tests/ScriptTests.swift tests/main.swift || exit 2
LLVM_PROFILE_FILE="$WORK/core.profraw" "$WORK/coretests" > "$WORK/core.out"; rc=$?
grep -v '^RESULT	PASS' "$WORK/core.out"
[ $rc -eq 0 ] || status=1
# SIGPIPE などで落ちると何も出さずに終わるので、そう書く (最後に PASS した次のテストで落ちている)
[ $rc -gt 128 ] && echo "単体テストが途中で落ちた (シグナル $((rc - 128)))。最後に通ったテスト: $(grep '^RESULT' "$WORK/core.out" | tail -1 | cut -f5)"

echo
echo "== setup.sh のテスト (身代わりのコマンドと sandbox-exec で /etc に触れずに) =="
python3 -I tests/test_setup.py > "$WORK/setup.out"; rc=$?
grep -v '^RESULT	PASS' "$WORK/setup.out"
[ $rc -eq 0 ] || status=1

if [ "$mode" = --coverage ]; then
    echo
    echo "== FortiVPNCore.swift の分岐網羅 =="
    xcrun llvm-profdata merge -o "$WORK/core.profdata" "$WORK/core.profraw"
    xcrun llvm-cov report "$WORK/coretests" -instr-profile="$WORK/core.profdata" -show-branch-summary FortiVPNCore.swift
    xcrun llvm-cov export "$WORK/coretests" -instr-profile="$WORK/core.profdata" -format=text FortiVPNCore.swift > "$WORK/cov.json"
    python3 -I tests/coverage_gaps.py "$WORK/cov.json" FortiVPNCore.swift
fi

if [ "$mode" = --mutation ]; then
    echo
    echo "== ミューテーションテスト =="
    python3 -I tests/mutate.py || status=1
fi
exit $status
