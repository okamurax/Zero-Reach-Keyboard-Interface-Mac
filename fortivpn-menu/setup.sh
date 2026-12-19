#!/bin/sh
# /etc/fortivpn-menu の接続先を、渡した設定ファイルの組にそっくり置き換え、sudoers をそれに合わせて書き直す。
# メニューの「追加・編集・削除」から管理者権限で呼ばれる。手で使うときは:
#   sudo ./setup.sh "$USER" ~/.config/fortivpn-menu/*.conf
# ファイル名 (拡張子 .conf を除く) がメニューに出る名前になる。渡さなかった接続先は消える。
#
# 設定ファイルを root 所有にするのは、openfortivpn の設定項目 (pppd-plugin など) で root として
# 任意のものを動かせるため。利用者が書き換えられる場所の設定を root で実行させない。
set -eu
[ "$(id -u)" = 0 ] || { echo "管理者権限で実行してください" >&2; exit 1; }
[ $# -ge 1 ] || { echo "使い方: sudo $0 <ユーザー名> [設定ファイル...]" >&2; exit 1; }
USER_NAME=$1; shift
id "$USER_NAME" >/dev/null 2>&1 || { echo "ユーザーがいません: $USER_NAME" >&2; exit 1; }
DIR=/etc/fortivpn-menu
BIN=/opt/homebrew/bin/openfortivpn
SUDOERS=/etc/sudoers.d/fortivpn-menu

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
for f in "$@"; do
    name=$(basename "$f")
    case "$name" in *.conf) ;; *) echo "拡張子 .conf にしてください: $f" >&2; exit 1 ;; esac
    # 空白と sudoers で意味を持つ記号は名前に使わせない ([ ] はワイルドカードになって別のパスにも当たり、# はそこで行が切れる)
    case "$name" in *[[:space:]]*|*[],:=\\\"\'*?[#]*) echo "名前に空白や記号 , : = \\ \" ' * ? [ ] # は使えません: $name" >&2; exit 1 ;; esac
    if grep -qiE '^[[:space:]]*password[[:space:]]*=' "$f"; then
        echo "設定ファイルにパスワードを書かないでください (キーチェーンに保存します): $f" >&2; exit 1
    fi
    cp "$f" "$STAGE/$name"
    # 引数を完全一致で 1 行ずつ許す (ワイルドカードだと余計な引数を足せてしまう)
    echo "$USER_NAME ALL=(root) NOPASSWD: $BIN -c $DIR/$name" >> "$STAGE/sudoers"
done

# sudoers の文法は /etc に触る前に確かめる (後で落ちると、設定だけ入れ替わって sudoers が古いまま残る)
if [ -f "$STAGE/sudoers" ]; then
    visudo -cf "$STAGE/sudoers" >/dev/null
fi

mkdir -p "$DIR"
chown root:wheel "$DIR"; chmod 755 "$DIR"
find "$DIR" -maxdepth 1 -name '*.conf' -type f -delete
for f in "$STAGE"/*.conf; do
    [ -e "$f" ] || continue
    install -o root -g wheel -m 644 "$f" "$DIR/$(basename "$f")"
done
if [ -f "$STAGE/sudoers" ]; then
    install -o root -g wheel -m 440 "$STAGE/sudoers" "$SUDOERS"
else
    rm -f "$SUDOERS"
fi
