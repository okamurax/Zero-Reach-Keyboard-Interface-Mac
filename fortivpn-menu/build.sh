#!/bin/sh
# FortiVPNMenu.app をビルドして ~/Applications へ置く。Xcode 不要 (コマンドラインツールの swiftc のみ)。
# 署名は DownloadsShelf と同じ自己署名証明書があればそれを使う (キーチェーンの読み出し許可が再ビルドで消えないように)。
# 無ければアドホック署名 (再ビルドのたびにキーチェーンの許可を聞かれる)。
set -eu
cd "$(dirname "$0")"

APP=build/FortiVPNMenu.app
DEST="$HOME/Applications/FortiVPNMenu.app"
SIGN_ID="DownloadsShelf Local Signing"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/"
mkdir -p "$APP/Contents/Resources"
cp setup.sh "$APP/Contents/Resources/"   # メニューからの保存で管理者権限で動かす
export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/FortiVPNMenu" FortiVPNMenu.swift FortiVPNCore.swift
if security find-certificate -c "$SIGN_ID" >/dev/null 2>&1; then
    codesign --force --sign "$SIGN_ID" "$APP"
else
    codesign --force --sign - "$APP"
fi

pkill -x FortiVPNMenu 2>/dev/null || true
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
echo "deployed: $DEST"
