#!/bin/sh
# コミット前に回す検査。全部通れば exit 0。
# 1 つ落ちても最後まで回し、落ちた検査の名前をまとめて出して exit 1 する。
# ファズの回数・乱数の種を変えるとき: FUZZ_N=100000 FUZZ_SEED=7 tests/run.sh
#
# 重いので普段は回さない物 (網羅率・変異検査):
#   Swift (DownloadsShelf) : python3 -I tests/mutate_swift.py
#   Lua (Hammerspoon)      : python3 -I tests/mutate_hs.py / 網羅率は tests/lua_cov.lua (使い方はファイル冒頭)
#   Karabiner              : python3 -I tests/karabiner_mutate.py (約 2 分)
#   Chrome 拡張            : node tests/chrome/mutate.mjs / node --test --experimental-test-coverage tests/chrome/*.test.mjs
# FortiVPNMenu は独立したサブプロジェクトなので、ここからは回さない: fortivpn-menu/tests/run.sh
cd "$(dirname "$0")/.."

FAILED=""
# 使い方: check 名前 コマンド...   (落ちても止めずに名前を控える)
check() {
    name=$1; shift
    echo "== $name"
    if ! "$@"; then FAILED="$FAILED $name"; fi
}

BIN=$(mktemp -d)
WORK=$(mktemp -d)
DS_VOL=""
EX_VOL=""
cleanup() {
    if [ -n "$DS_VOL" ]; then hdiutil detach "$DS_VOL" -quiet -force 2>/dev/null || true; fi
    if [ -n "$EX_VOL" ]; then hdiutil detach "$EX_VOL" -quiet -force 2>/dev/null || true; fi
    chmod -R u+rwx "$WORK" 2>/dev/null || true
    rm -rf "$BIN" "$WORK"
}
trap cleanup EXIT

# --- Karabiner・AHK (静的)・Chrome 拡張 ---
check karabiner        python3 -I tests/test_karabiner.py
check karabiner_sim    python3 -I tests/test_karabiner_sim.py
check karabiner_spec   python3 -I tests/test_karabiner_spec.py
check ahk_static       python3 -I tests/test_ahk_static.py
check chrome_ext       /opt/homebrew/bin/node --test tests/chrome/*.test.mjs

# --- Hammerspoon。Hammerspoon が内蔵する Lua と同じ 5.4 で回す (brew install lua@5.4) ---
# 通知の受け口は link.txt を、撮影は一時ファイルを HOME の下に作るので、HOME を一時フォルダにして回す
LUA=/opt/homebrew/opt/lua@5.4/bin
check hs_syntax "$LUA/luac5.4" -p hammerspoon/init.lua hammerspoon/taskbar.lua hammerspoon/notify.lua hammerspoon/winlist.lua
mkdir "$WORK/hshome"
for t in test_taskbar test_notify test_taskbar_defense test_notify_defense test_init test_winlist; do
    check "$t" env HOME="$WORK/hshome" "$LUA/lua5.4" "tests/$t.lua"
done

# --- DownloadsShelf (一時フォルダの中だけで試す。ビルドも一時フォルダ) ---
check build_rename_fuzz   swiftc -O -parse-as-library -o "$BIN/rename_fuzz" downloads-shelf/RenameFile.swift tests/rename_fuzz.swift
check rename_fuzz         "$BIN/rename_fuzz"
check build_transfer_test swiftc -O -parse-as-library -o "$BIN/transfer_test" downloads-shelf/TransferFiles.swift tests/transfer_test.swift
check transfer_test       "$BIN/transfer_test"

DS_SRC="downloads-shelf/ShelfLogic.swift downloads-shelf/TransferFiles.swift downloads-shelf/RenameFile.swift tests/ds_testkit.swift"
for t in shelf_logic_test transfer_more_test rename_more_test; do
    # shellcheck disable=SC2086
    check "build_$t" swiftc -O -parse-as-library -o "$BIN/$t" $DS_SRC "tests/$t.swift"
done
# 別ボリュームへの移動を試すための小さなディスクイメージ (作れなければその検査だけ飛ばす)
if hdiutil create -size 8m -fs APFS -volname dsxvol -quiet "$WORK/x.dmg" && mkdir "$WORK/xvol" \
    && hdiutil attach -nobrowse -noverify -mountpoint "$WORK/xvol" "$WORK/x.dmg" >/dev/null; then
    DS_VOL="$WORK/xvol"
fi
# 上書き禁止の付け替え (RENAME_EXCL) に対応しないボリュームとして exFAT (同上)
if hdiutil create -size 8m -fs ExFAT -volname dsexfat -quiet "$WORK/e.dmg" && mkdir "$WORK/evol" \
    && hdiutil attach -nobrowse -noverify -mountpoint "$WORK/evol" "$WORK/e.dmg" >/dev/null; then
    EX_VOL="$WORK/evol"
fi
mkdir "$WORK/t"
check shelf_logic   env TMPDIR="$WORK/t/" "$BIN/shelf_logic_test"
check transfer_more env TMPDIR="$WORK/t/" DS_XVOL="$DS_VOL" "$BIN/transfer_more_test"
check rename_more   env TMPDIR="$WORK/t/" DS_EXFAT="$EX_VOL" "$BIN/rename_more_test"
check build_video_trimmer_test swiftc -O -parse-as-library -o "$BIN/video_trimmer_test" downloads-shelf/VideoTrimmer.swift downloads-shelf/TransferFiles.swift tests/ds_testkit.swift tests/video_trimmer_test.swift
check video_trimmer env TMPDIR="$WORK/t/" "$BIN/video_trimmer_test"
check build_movie_player_test swiftc -O -parse-as-library -o "$BIN/movie_player_test" downloads-shelf/MoviePlayer.swift downloads-shelf/TransferFiles.swift tests/ds_testkit.swift tests/movie_player_test.swift
check movie_player env TMPDIR="$WORK/t/" "$BIN/movie_player_test"

# --- DragTray (画面には出さない) ---
check build_drag_tray_test swiftc -O -parse-as-library -o "$BIN/drag_tray_test" drag-tray/TrayLogic.swift drag-tray/DragTray.swift downloads-shelf/TransferFiles.swift tests/ds_testkit.swift tests/drag_tray_test.swift
check drag_tray env TMPDIR="$WORK/t/" "$BIN/drag_tray_test"

# 配り忘れの確認 (検査はリポジトリ側に対して行うため、配布先が古いと実機と食い違う)
if ! cmp -s karabiner/karabiner.json "$HOME/.config/karabiner/karabiner.json"; then
    echo "注意: karabiner/karabiner.json が配布先 (~/.config/karabiner/) と違う" >&2
fi
for f in init.lua taskbar.lua notify.lua; do
    if ! cmp -s "hammerspoon/$f" "$HOME/.hammerspoon/$f"; then
        echo "注意: hammerspoon/$f が配布先 (~/.hammerspoon/) と違う" >&2
    fi
done

if [ -n "$FAILED" ]; then
    echo "落ちた検査:$FAILED" >&2
    exit 1
fi
echo "全部通った"
