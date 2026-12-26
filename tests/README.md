# テストの流し方と仕組み

進め方のルール (いつ何をテストするか、期待値の決め方) はリポジトリ直下の CLAUDE.md。ここは流し方・道具・安全のための決まり。

## 流し方

| やること | コマンド | 時間の目安 |
|---|---|---|
| 全部 (FortiVPNMenu 以外) | `sh tests/run.sh` | 約 75 秒 |
| FortiVPNMenu | `sh fortivpn-menu/tests/run.sh` | 約 90 秒 |

`tests/run.sh` は 1 つ落ちても最後まで回し、落ちたものの名前をまとめて出して exit 1 で終わる。最後に、配布先 (`~/.config/karabiner`、`~/.hammerspoon`) がリポジトリと違えば「注意」を出す (検査はリポジトリ側に対してするので、配り忘れがあると実機と食い違う)。

部品ごとに回すとき:

| 部品 | コマンド |
|---|---|
| Karabiner | `python3 -I tests/test_karabiner.py` / `test_karabiner_sim.py` / `test_karabiner_spec.py` |
| AHK (静的な照合だけ) | `python3 -I tests/test_ahk_static.py` |
| Chrome 拡張 | `node --test tests/chrome/*.test.mjs` |
| Hammerspoon | `HOME=一時フォルダ lua5.4 tests/test_taskbar.lua` (test_notify / test_taskbar_defense / test_notify_defense / test_init も同じ)。lua は `/opt/homebrew/opt/lua@5.4/bin` |
| DownloadsShelf | `tests/run.sh` の DownloadsShelf の段と同じく、`swiftc -O -parse-as-library` で ShelfLogic.swift・TransferFiles.swift・RenameFile.swift・ds_testkit.swift とテストを一時フォルダにビルドし、`TMPDIR=一時フォルダ/` で動かす。別ボリュームへの移動のテストは `DS_XVOL=` に小さな APFS のディスクイメージを付けた場所を渡す (無ければそのテストだけ飛ばす) |

乱数を使うテストは種を固定してある。`FUZZ_SEED` (既定 20261219) と `FUZZ_N` で変えられる。FortiVPNMenu は `SHELL_N` (osascript / sh / setup.sh を呼ぶ回数) と `TEST_FILTER` も使える。

DownloadsShelf のアプリ全体の型の確認 (ビルドはしない):

```sh
cd downloads-shelf
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk swiftc -typecheck -parse-as-library \
  DownloadsShelf.swift FilerPane.swift ShelfLogic.swift TransferFiles.swift RenameFile.swift \
  CutterView.swift PlayerView.swift VideoTrimmer.swift
```

## ファイル

| ファイル | 中身 |
|---|---|
| `run.sh` | 全部を回す入口 |
| `karabiner_sim.py` | karabiner.json を読んで Karabiner の判定を真似るシミュレーター。この設定が使う機能だけを真似て、知らない機能が出ると止まる。時間の扱いの前提はファイル冒頭 |
| `test_karabiner.py` | 過去に壊れた操作・静的な検査・ファイル間の整合・キー操作のファズ |
| `test_karabiner_sim.py` | シミュレーター自体のテスト |
| `test_karabiner_spec.py` | 全設定の判定表、押す順番の状態遷移、全部離したら変数が残らない性質、構造、README との整合 |
| `test_ahk_static.py` | AHK のホットキーを Karabiner・README と突き合わせる (AHK は Mac で動かせない) |
| `chrome/*.test.mjs`、`chrome/harness.mjs` | 偽の `chrome` / `window` の上で Chrome 拡張を動かす (node:test) |
| `hs_fake.lua` | 偽の `hs` (手で進める時計、ディスプレイ、窓とアプリ、描画要素を溜めるだけの canvas、watcher の発火口) |
| `lua_test.lua`、`json_mini.lua` | Lua のテストの共通の道具と、小さな JSON |
| `test_taskbar.lua`、`test_taskbar_defense.lua` | taskbar.lua (タスクバー・時計・通知の小窓) |
| `test_notify.lua`、`test_notify_defense.lua` | notify.lua (通知の受け口。認証の組み合わせ、ファズ、セキュリティ) |
| `test_init.lua` | init.lua を偽の `hs` の上で読み込み、ホットキーのコールバックを通して確かめる |
| `test_winlist.lua` | winlist.lua (F13+R の窓一覧。集める窓、並べ方、出す・選ぶ・閉じる、× で窓を閉じる、Tsuzuri → それ以外 → 閉じるの段、前に撮った絵と次の段の準備) |
| `rename_fuzz.swift`、`transfer_test.swift` | DownloadsShelf の名前の変更のファズ、コピー・移動 |
| `ds_testkit.swift` | DownloadsShelf のテストの共通の道具 (印、機能 × 種類の件数表、子プロセスで回す仕組み) |
| `shelf_logic_test.swift`、`transfer_more_test.swift`、`rename_more_test.swift` | DownloadsShelf の箱・検索・並び・ファイラー・コピー・移動・名前の変更 (exFAT のディスクイメージでの変更も) |
| `video_trimmer_test.swift` | 動画の切り出し。合成した動画を本物の書き出しに通し、残ったコマが元の何コマ目かまで見る。「縞を消す」は縞にする前の絵と比べる (ffmpeg が無ければ飛ばす) |
| `movie_player_test.swift` | 動画の再生 (再生・一時停止・シーク・リピート・次と前・音量の引き継ぎ・読めない形式)。音の無い 1 秒の動画を本物の AVPlayer で再生する (画面と取り出した窓は試さない。ffmpeg が無ければ飛ばす) |
| `drag_tray_test.swift` | DragTray の一覧 (検査用のクリップボードから)・持ち出し (コピー・移動・ショートカット)・出す場所・隠れ方 (本物のマウスとホットキーは試さない) |
| `TEST-PLAN.md`、`TEST-REPORT.md` | 前回のフルテストの計画と結果 |
| `fortivpn-menu/tests/` | FortiVPNMenu のテスト (独立したサブプロジェクトなので別置き。中身は同フォルダの run.sh の冒頭) |

## テストの印

| 意味 | DownloadsShelf (Swift) | FortiVPNMenu (Swift / Python) | Lua | Python・JS |
|---|---|---|---|---|
| 既知のバグ (正しい期待値で書き、直るまで落ちる) | `bug: "B4"` | `defect: "B3"` / `defect="S1"` | 名前に `【不具合 HS-S1】` | 名前に `不具合 (#9)` |
| 今の動きを固定 (仕様が決まらず「現状のまま」とした所) | `pinned: true` | `pinned: true` / `pinned=True` | 名前に `【現状仕様として固定】` | 名前かコメントに `現状仕様として固定` |

既知のバグを直したら印を外す (DownloadsShelf は、印があるのに通ったものを「直った?」と知らせる。ほかは知らせないので、直したときに自分で外す)。固定した動きを変えるときは、ユーザーが OK した新しい動きに期待値を直す。

## カバレッジとミューテーション (普段は回さない)

カバレッジ:

| 部品 | やり方 |
|---|---|
| DownloadsShelf | `swiftc -profile-generate -profile-coverage-mapping` でビルドして回し、`xcrun llvm-profdata merge` → `xcrun llvm-cov report`。Swift は分岐の数字が出ないので領域 (region) の割合で代える |
| FortiVPNMenu | `sh fortivpn-menu/tests/run.sh --coverage` (`coverage_gaps.py` が領域の回数から分岐の両側を割り出す) |
| Hammerspoon | `lua5.4 tests/lua_cov.lua run 記録.cov tests/test_taskbar.lua` → `lua5.4 tests/lua_cov.lua report 記録.cov ...` (使い方と限界はファイル冒頭) |
| Chrome 拡張 | `node --test --experimental-test-coverage tests/chrome/*.test.mjs` |
| Karabiner シミュレーター | coverage.py が要る (リポジトリには入れない。一時の venv に入れて使う) |

ミューテーション (写しに 1 か所ずつ変異を入れてテストを回し、落ちなかった変異を出す)。**普段は直した行だけに絞る。** 全体を回すと DownloadsShelf だけで数十分かかる。

| 部品 | コマンド | 行の絞り方 |
|---|---|---|
| DownloadsShelf | `python3 -I tests/mutate_swift.py --target TF,RF,SL --jobs 4` (TF = TransferFiles、RF = RenameFile、SL = ShelfLogic 全体、quote = ShelfLogic の引用符の部分だけ) | `--target SL --only 39,40,42` (対象ごとに行番号が違うので 1 対象ずつ) |
| Hammerspoon | `python3 -I tests/mutate_hs.py --only taskbar` (対象の範囲はファイル冒頭の `ranges`) | `--lines 675,676` |
| FortiVPNMenu | `python3 -I fortivpn-menu/tests/mutate.py` | `MUT_FILTER=122,123` (行番号か演算子名の一部) |
| Chrome 拡張 | `node tests/chrome/mutate.mjs` | `MUT_LINES="split-tabs/background.js:14,15"` |
| Karabiner | `python3 -I tests/karabiner_mutate.py` (約 2 分) | — |

生き残った変異は、テストの抜けか、結果が変わらない (等価な) 変異かを人が見て分ける。

## 安全のための決まり

- **本物に触れない**: テストは一時フォルダの中だけで動かす。Hammerspoon のテストは HOME を一時フォルダにする (notify.lua が link.txt を書くため)。DownloadsShelf は TMPDIR を一時フォルダにする。配布先 (`~/.config/karabiner`、`~/.hammerspoon`) には書かない。
- **ミューテーションは写しだけ**: どの道具も本物のファイルは読むだけで、写しを変える。
- **root と /etc**: FortiVPNMenu の setup.sh のテストは身代わりのコマンドと sandbox-exec で動かし、/etc に触れない。sudo・root・VPN の接続は使わない。
- **アプリを止めない**: `downloads-shelf/build.sh` と `fortivpn-menu/build.sh` は動いているアプリを止める (DownloadsShelf はターミナルごと、FortiVPNMenu は VPN が切れることがある) ので、テストでは使わず配布のときだけ回す。型の確認は上の `-typecheck` で。
- **シェルに渡す文字列**: シェルの引用符を試すテストに入れる命令は、一時フォルダに印のファイルを作るだけのものにする (以前、変異で引用符が壊れて `$(touch x)` がリポジトリ直下で動いたため)。
- **ディスクイメージ**: 別ボリュームの移動のテストで付けたイメージは、終わったら必ず外す (`run.sh` と `mutate_swift.py` は trap で外す)。

## テストできない所

- AHK の実際の動き (Windows でしか動かない)
- Karabiner の実機での細かい動き (キーリピート、lazy、修飾キーを押したままにしておくか)。EventViewer で手で確かめる
- 画面そのもの (QuickLook、動画の切り出し、ターミナルの表示、メニュー)、本物の Chrome、Hammerspoon の本物の描画と HTTP サーバー
- 実際の VPN 接続と root での setup.sh
- APFS 以外のディスク (HFS+、大文字小文字を区別するディスク、SMB。exFAT は名前の変更だけ試している)。RenameFile の書き方違いのやり直しの処理は HFS+ でしか通らない
