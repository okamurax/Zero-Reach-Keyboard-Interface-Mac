#!/bin/sh
# DragTray.app をビルドして ~/Applications へ配布する。Xcode 不要 (コマンドラインツールの swiftc のみ)。
# 署名は DownloadsShelf と同じ自己署名証明書 (downloads-shelf/make-cert.sh)
set -eu
cd "$(dirname "$0")"

APP=build/DragTray.app
DEST="$HOME/Applications/DragTray.app"
SIGN_ID="DownloadsShelf Local Signing"

if ! security find-certificate -c "$SIGN_ID" >/dev/null 2>&1; then
    echo "署名用の証明書がありません。先に downloads-shelf/make-cert.sh を実行してください" >&2
    exit 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/"
swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/DragTray" main.swift DragTray.swift TrayLogic.swift
codesign --force --sign "$SIGN_ID" "$APP"

# 起動中なら終了させてから差し替え、裏で起動し直す
pkill -x DragTray 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
open -g "$DEST"
echo "deployed: $DEST"
