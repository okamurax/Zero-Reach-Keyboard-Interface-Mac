# FortiVPNMenu

FortiGate の SSL-VPN に、メニューバーから接続・切断するだけの小さなアプリ。中身は [openfortivpn](https://github.com/adrienverge/openfortivpn) で、FortiClient の代わりに使う。

- 複数の拠点に同時に接続できる。拠点ごとに別の openfortivpn プロセスを動かす。
- パスワードはログインキーチェーンに保存する。初回の接続時に聞き、認証に失敗したら消して次回聞き直す。
- 接続先の追加・編集・削除もメニューから行う。
- アプリを終了すると全部の接続を切る。`build.sh` の作り直しや `kill` で止められたときも同じ (作り直した後はつなぎ直す)。強制終了 (SIGKILL) やクラッシュのときだけは openfortivpn が残る。
- 本体 (Hammerspoon / DownloadsShelf) とは独立している。要らなくなったら下の「片付け」で消せる。

## 準備

1. `brew install openfortivpn`
2. `./build.sh` を実行すると `~/Applications/FortiVPNMenu.app` ができる。ログイン時に起動したいなら、システム設定の「ログイン項目」に足す。
3. メニューの「接続先を追加…」で、名前・ホスト・ポート・ユーザー名・パスワードを入れて保存する。
   - **証明書の確認**: 保存のとき、ゲートウェイの証明書を取りに行き、指紋を見せて信用するか聞く。信用すると `trusted-cert` に書く。
   - **管理者パスワード**: 続けて管理者パスワードを聞かれる。同梱の `setup.sh` が、設定ファイルを root 所有で `/etc/fortivpn-menu/` に置く。あわせて「openfortivpn をその設定ファイルで動かす」組み合わせだけ、sudo のパスワードを要らなくする (`/etc/sudoers.d/fortivpn-menu`)。
   - **パスワード**: VPN のパスワードはキーチェーンに入る。設定ファイルには書かない。
   - **編集と削除**: 「接続先を編集」「接続先を削除」も、保存のときに同じ流れで書き直す。

## 注意

- **root で動く**: openfortivpn は経路を書き換えるので root で動く。
- **sudo の規則で実質 root を渡している**: Homebrew の openfortivpn は利用者のアカウントで書き換えられる場所にある。なので、上の sudo の規則は、このアカウントで動くものに root を渡しているのとほぼ同じになる。
- **DNS は変えない**: 設定例では DNS を変えない (`set-dns = 0`)。2 拠点が取り合わないようにするため。拠点内の名前を引く必要があれば足す。
- **番号帯の重なり**: 2 拠点の番号帯が重なると、後からつないだ側の経路が勝つ。

## 片付け

```sh
sudo rm -r /etc/fortivpn-menu /etc/sudoers.d/fortivpn-menu
rm -r ~/Applications/FortiVPNMenu.app
security delete-generic-password -s fortivpn-menu   # 拠点の数だけ繰り返す
brew uninstall openfortivpn
```
