# Zero-Reach Keyboard Interface Mac

Karabiner-Elements + Hammerspoon による macOS キーボードカスタマイズ。
[Zero-Reach-AHK](https://github.com/okamurax/Zero-Reach-AHK) (Windows + AutoHotkey) の Mac 移植版。

## 設計思想

**Zero-Reach** — 手をホームポジションから離さない。
矢印・タブ操作・ウィンドウ管理など頻繁に使う機能を、Tab キー / 英数キー (= F13) を保持しながら別キーで発火する **レイヤー方式** に集約し、ホームポジション周辺で完結させる。

## 構成

- **Karabiner-Elements** — キー再定義の本体 (`karabiner/`)
- **Hammerspoon** — ウィンドウ管理 / 自作 Win 風タスクバー / Parallels 連携 (`hammerspoon/`)
- **AutoHotkey v2** (Parallels VM 内) — Windows アプリ向け companion スクリプト (`karabiner/assets/ahk/parallels_window_move.ahk`)

3者は Karabiner が送る F16〜F20 等のホットキーや `Ctrl+Opt+Cmd+英字` トンネルを経由して連携する (Karabiner → Parallels → VM内AHK の経路で Windows アプリを操作)。

トンネルのキーに**数字は使わない**。Finder が `⌃⌘0` = スタックを使用、`⌃⌥⌘0`〜`⌃⌥⌘8` = 表示順序 (0:なし 1:名前 2:種類 3:最後に開いた日 4:追加日 5:変更日 6:作成日 7:サイズ 8:タグ) を予約しており、0〜8 が丸ごと埋まっているため。Karabiner 側は Parallels 前面のときだけ送出しているが、コヒーレンスのフォーカス固着で前面判定が Windows アプリのまま残ることがあり、その状態で押すとデスクトップに素通りする。実際に `⌃⌘0` でスタックが有効化し、`⌃⌥⌘4` でデスクトップが追加日順に化けた。現在の割り当ては下表のとおり。

| トンネルキー | 送出元 | VM 内 AHK の動作 |
|---|---|---|
| `⌃F19` | 英数 (Parallels前面) | Win IME OFF。Alt/Win を含むトンネルだと AHK の Send が Alt を離した瞬間に Win11 メモ帳がアクセスキー表示を出すため、これだけ Alt/Win 無しにしている (vkE8 によるマスクでは消えなかった) |
| `⌃⌥⌘K` | 英数+F13 (Parallels前面) | Win IME ON (ひらがな) |
| `⌃⌥⌘H` | F13+Q | Alt+Left (戻る) |
| `⌃⌥⌘L` | F13+W | Alt+Right (進む) |
| `⌃⌥⌘U` | F13+A | 前タブ |
| `⌃⌥⌘O` | F13+S | 次タブ |

## 移行元 (Zero-Reach-AHK) からの主な変更点

| 項目 | Win (AHK) | Mac (本リポ) |
|---|---|---|
| メインレイヤーキー | 右Shift | F13 (= 英数キーを物理リマップ) |
| サブレイヤーキー | 無変換 | 英数 (= Tabキーを物理リマップ、`tab_held` 変数) |
| ウィンドウ操作 | AHK 直接 | Hammerspoon (Karabiner からホットキー経由) |
| タスクバー | Windows標準 / uBar | Hammerspoon 自作 (`taskbar.lua`) |
| Parallels内 Windowsアプリ操作 | (該当なし) | VM内に AHK companion 常駐、Karabiner→Parallels→AHK で操作トンネリング (ウィンドウ移動は Parallels 前面でも Hammerspoon が直接処理) |
| IME 切替 | 無変換 単押し → IME OFF | 英数 単押し → 英数 / 英数+F13 → かな (Parallels時は Win-IME ON/OFF に分岐) |
| Cmd/Ctrl の関係 | (Win単独) | macOS 標準動作 ⇔ Parallels前面時は左Cmdを左Ctrl化する分岐 |

## 機能

### レイヤー
- **英数(Tab)レイヤー** — Tab を保持しながら他キー押下で発火。単押しは英数キー / 英数+F13 でかな切替 (Parallels前面時は Win-IME ON/OFF 動作)。かな切替は Karabiner 側で HID レベル出力する (Hammerspoon の合成キー送出は酷使下で不安定なため移行)。
- **F13(英数)レイヤー** — F13 を保持しながら他キー押下で発火。矢印・タブ操作・ウィンドウ移動など多数。

### ウィンドウ管理 (Hammerspoon)
- `moveToDisplay(role, dockw)` — role のディスプレイに移動+最大化。role は位置で選ぶ: `left` = 左端が一番左の画面、`right` = 右端が一番右の画面、`center` = 主画面 (メニューバーのある母艦)、`top` = 上端が一番上の画面。`fullFrame` ベース計算で Dock auto-hide 状態に依存しない。自作タスクバーの高さは `taskbar.lua` の `BAR_H` を直接参照する (値の二重管理を避けるため)。
- `resizeModerate` — 1200x750 固定リサイズ (位置維持)。
- DownloadsShelf (`downloads-shelf/`) を起動時に裏で立ち上げて常駐させる。英数+E の出し入れはアプリ自身が受ける (下記)。

**Karabiner からの起動は F16〜F20 の送出**で行う (`hs.hotkey` で受ける)。以前は `open -g 'hammerspoon://...'` を叩いており、1押下ごとに sh と open の fork + LaunchServices への IPC が走っていた。連打時のプロセス生成が WindowServer を固める一因だったため経路ごと廃止し、URL ハンドラも (`hammerspoon://reload` 以外) 撤去した。F16 以降を選んだのは macOS 標準ホットキーが F14/F15 までしか使っておらず、かつ Parallels が F14 系以降をグラブしないため。修飾キーは原則付けない (Karabiner の `from` が物理修飾キーを素通しするため、修飾付きだとホットキーの完全一致から外れて不発になる)。素の F16 は空き (旧 F13+V の直前ウィンドウ)。F17〜F20 は埋まっており macOS に F21 以降のキーコードが無いため、英数レイヤーのように物理修飾キーを併用しない操作に限り修飾付き (`⌃⌥⌘F16`) で増やす。英数+E の `⌃⌥⌘F16` は HS ではなく DownloadsShelf が Carbon ホットキーで直接受け、F13+¥ の `⌃⌥⌘F17` は HS が受けて撮影し、F13+C 2回の `⌃⌥⌘F19` は HS が受けて上のディスプレイへ移す。

| F13レイヤー | 送出キー | 処理 |
|---|---|---|
| `1` | F17 | `moveToDisplay("left")` (左端が一番左の画面) |
| `2` | F18 | `moveToDisplay("right")` (右端が一番右の画面) |
| `C` | F19 | `moveToDisplay("center", 61)` (母艦 = メニューバーのある主画面) |
| `C` 2回 (400ms 以内) | ⌃⌥⌘F19 | `moveToDisplay("top")` (上端が一番上の画面)。2回押しの判定は Karabiner |
| `X` | F20 | `resizeModerate` |
| 英数+`E` | ⌃⌥⌘F16 | DownloadsShelf (アプリ自身) |
| `¥` | ⌃⌥⌘F17 | 範囲指定スクリーンショット (`screencapture -i` で撮った後、マウス位置に出る2行のメニューでクリップボードか ~/Downloads への保存かをクリックで選ぶ。選ばずに閉じると破棄) |

### 自作Win風タスクバー (`taskbar.lua`)
画面下に貼り付くタスクバーをディスプレイごとに表示。

- **左クリック** — 常に「最前面 + フォーカス」(最小化トグルはしない。最小化すると AX 列挙から落ちてバーから消えるアプリが多いため)。最小化/hide 中なら復元してから最前面化。
- **クローズ操作は持たない** — 以前は右側に × を出していたが、アプリ切替のクリックで誤って踏む事故が多く廃止した。`CLOSE_W` が 21px 固定なのに対しボタン幅は窓数に応じて `MIN_ITEM_W` (60px) まで縮むため、窓が増えるほど右端の当たり判定に占める × の割合が上がっていた (210px で 10%、下限では約 1/3)。ホバー時のみ表示する案は、出た瞬間にポインタが載っている位置へ描かれる以上事故が消えないため不採用。閉じるのは各アプリの ⌘W / ⌘Q。
- **空き領域ダブルクリック** — 「デスクトップを表示」をトグル (`hs.spaces.toggleShowDesktop`、キー送出を使わない)。最小化と違いウィンドウは非最小化のまま退避するのでバーから消えない。
- **空き領域右クリック** — Mission Control をトグル (F13+R と同じ。`hs.spaces.toggleMissionControl`、キー送出を使わない)。
- 並び順は「アプリ名 → ウィンドウID (生成順)」の2段キーで固定 (同じアプリの窓が隣り合い、フォーカスしてもアクティブ窓が左へ飛ばない)。アクティブ項目の色付けはなし。

差分 render + アイコンキャッシュで負荷軽減。windowMoved は購読せず、windowFilter の取りこぼし (Adobe / Parallels) とディスプレイ間移動は 8 秒のフォールバックポーリング + focus/title イベントで拾う。各イベントは 200ms の debounce でまとめ、連射が続いて発火し続ける場合もバースト開始から最長 1 秒で必ず 1 回 flush する (starvation 防止)。

### マウスボタン入れ替え (Chrome 限定)
中ボタンと右クリックを入れ替え。トラックパッド対応のため Karabiner ではなく Hammerspoon (`hs.eventtap`) で実装。

トラックパッドの中クリックは別アプリ **MiddleClick** が供給している。その **"Tap to click" は必ず OFF** (3本指の物理押し込みを要求) にすること。ON だと3本指タップで中クリックが合成され、文字入力中に手のひらが3点触れただけで Chrome にコンテキストメニューが暴発する。macOS 側の「タップでクリック」設定とは無関係に発火するので OS 側では止められない。

### 自己復旧・死活監視
この構成は「壊れる」より「静かに効かなくなる」失敗が多いため、2つの watchdog を置いている。

- **eventtap の再有効化** (1秒間隔) — メインスレッドが詰まると macOS がクリック変換のタップを無効化する。`CGEventTapIsEnabled` で検出して復帰させる。Hammerspoon 自身は自動再有効化しないため、この間隔がそのまま「無言で死んでいる最大時間」になる。
- **タスクバーの停止検出** (30秒間隔) — windowFilter 購読・ポーリング・各 watcher には生存確認 API が無いので、機構ごとではなく「描画が更新され続けているか」(`taskbar.secondsSinceRefresh`) という結果側の一点で見る。止まっていれば watcher 一式を作り直す。

AX の応答待ちは `hs.window.timeout(1)` で1秒に制限している。既定 (約6秒) のままだと、AX が詰まったアプリ1つでメインスレッドが数秒止まり、上記のタップ無効化を誘発するため。

### その他
- **Cmd+C ダブルタップ** — 500ms 以内に再度 Cmd+C で行選択+コピー。
- **左Cmd ダブルタップ** — Cmd+Shift+V (Clipy 起動)。Parallels 前面でも Mac 側で動く。
- **Parallels 前面時の左Cmd多重役割化** — 単独tapは無効化 (スタートメニュー誤爆防止)、修飾時は左Ctrl化、ダブルtapはClipy。

## リマップ一覧

### 物理キー単位 (simple_modifications)

| 物理キー | 出力 |
|---|---|
| `Backspace` | `Forward Delete` |
| `-` | `[` |
| `[` | `'` |
| `'` | `-` |
| `;` | `Enter` |
| 右`Cmd` | `;` |
| 右`Shift` | `Tab` |
| `Tab` | 英数 (= 英数(Tab)レイヤーのトリガ) |
| 英数 | `F13` (= F13レイヤーのトリガ) |
| かな | `F21` (試し中: 300ms 以内に続けて叩いた2回目が Backspace。3回目は1回目扱いに戻るので、続けて叩くと偶数回目だけ Backspace。押したまま J/K/L も Backspace。F13 と一緒なら押した瞬間に Delete) |
| 左`Cmd` ⇔ 左`Ctrl` | 役割入れ替え |

### 英数(Tab)レイヤー

| キー | 機能 |
|---|---|
| `Q` | ESC |
| `1` | `.` (ピリオド) |
| `3` | Backspace |
| `4` | Enter |
| `W` | Cmd+F14 (Spotlight、Mac/Parallels両対応) |
| `E` | ダウンロードフォルダの置き場 (DownloadsShelf) をトグル (Mac/Parallels両対応) |
| `F13` (= 英数+F13) | かな (Parallels時: Win-IME ON) |
| 単押し | 英数 (Parallels時: Win-IME OFF) |

### F13レイヤー

| キー | Mac 前面 | Parallels 前面 (Coherence Winアプリ) |
|---|---|---|
| `H` `J` `K` `L` | ← ↓ ↑ → | (同左) |
| `Q` | Cmd+[ (戻る) | Alt+Left (Explorer/ブラウザ、AHK経由) |
| `W` | Cmd+] (進む) | Alt+Right (Explorer/ブラウザ、AHK経由) |
| `E` | Cmd+W (タブを閉じる) | (同左) |
| `A` | Ctrl+Shift+Tab (前タブ) | Explorer=Ctrl+Shift+Tab / 他=Ctrl+PgUp (AHK経由) |
| `S` | Ctrl+Tab (次タブ) | Explorer=Ctrl+Tab / 他=Ctrl+PgDn (AHK経由) |
| `D` | Cmd+Shift+T (閉じたタブを再開) | (同左) |
| `F` | Cmd+R (更新) | F5 |
| `R` | Mission Control (`mission_control` キー送出。Parallels問わず Mac 全体) | (同左) |
| `1` | 左ディスプレイに移動+最大化 | (同左。Hammerspoon が直接処理) |
| `2` | 右ディスプレイに移動+最大化 | (同左。Hammerspoon が直接処理) |
| `C` | Mac 本体ディスプレイ (中央) に移動+最大化。400ms 以内にもう一度押すと上のディスプレイへ | (同左。Hammerspoon が直接処理) |
| `X` | 1200x750 リサイズ (位置維持) | (同左。Hammerspoon が直接処理) |
| `3` | Cmd+↑ (ドキュメント先頭) | Ctrl+Home |
| `4` | Cmd+↓ (ドキュメント末尾) | Ctrl+End |
| `7` | Cmd+← (行頭) | Home |
| `8` | Cmd+→ (行末) | End |
| `¥` | 範囲指定スクリーンショット (撮った後にクリップボードかファイルかを選ぶ) | (同左) |
| `^` | Ctrl+Shift+Cmd+P (Presentify の画面への書き込みを開始/終了。Presentify 側のグローバルショートカットに登録しておく) | (同左) |
| スペース右 | Forward Delete | (同左) |
| `G` | Opt+Shift+G (Chrome 拡張用)。Chrome 以外では何もしない | (同左) |
| `Z` | Opt+Shift+Z (Chrome 拡張用)。Chrome 以外では何もしない | (同左) |
| `V` | Opt+Shift+V。Chrome 拡張 `split-tabs` が受けて、今のタブと右隣のタブをタブ分割表示で左右に並べる (分割中なら解除)。Chrome 以外では何もしない | (同左) |

#### F13 記号サブレイヤー (Mac/Parallels 共通)

ホームポジション周辺で JIS の記号を直接打つためのサブレイヤー。出力は Mac / Parallels 同一。

| キー | 出力 | 内訳 (JIS) |
|---|---|---|
| `N` | `(` | Shift+8 |
| `M` | `)` | Shift+9 |
| `,` | `<` | Shift+, |
| `.` | `>` | Shift+. |
| `Y` | `¥` | international3 |
| `U` | `"` | Shift+2 |
| `I` | `'` | Shift+7 |
| `O` | `#` | Shift+3 |
| `P` | `%` | Shift+5 |
| `:` | `&` | Shift+6 |
| `-` | `@` | open_bracket |
| `/` | `!` | Shift+1 |
| `[` | `^` | equal_sign |
| `]` | `$` | Shift+4 |
| `_` | `\|` | Shift+international3 |

F13 を押していない時の Shift+`_` (ろキー) は `\` (Mac: Option+international3 / Parallels: international3)。ろキー単独は Mac・Parallels とも `_` (Parallels では Windows の JIS 配列に合わせて Shift+ろ を送る)。

### その他

| 操作 | 機能 |
|---|---|
| Cmd+C ダブルタップ | 行選択+コピー (500ms以内)。Parallels 前面では End → Shift+Home → Ctrl+C |
| 左Cmd ダブルタップ (Mac) | Cmd+Shift+V (Clipy) |
| 左Cmd ダブルタップ (Parallels前面) | Cmd+Shift+V (Mac側 Clipy) |
| 左Cmd 修飾時 (Parallels前面) | 左Ctrl として送出 |
| 左Ctrl(=Cmd) + I | F7 (カタカナ変換)。日本語入力モード中のみ。英数モードでは素の Cmd+I が通る (Finder の「情報を見る」等)。他の修飾キーと一緒 (Cmd+Opt+I 等) なら置き換えない |
| draw.io 前面 | 左Cmd ⇔ 左Ctrl の入れ替えを打ち消し、物理キーどおりに戻す |

## セットアップ

```sh
git clone https://github.com/okamurax/Zero-Reach-Keyboard-Interface-Mac.git
cd Zero-Reach-Keyboard-Interface-Mac
cp -R karabiner/*   ~/.config/karabiner/
cp -R hammerspoon/* ~/.hammerspoon/
mkdir -p ~/.config/zero-reach-chrome && cp -R chrome-extension/* ~/.config/zero-reach-chrome/
```

**symlink にしないこと。** Karabiner-Elements は GUI を操作するたび `~/.config/karabiner/karabiner.json` を書き戻して JSON を再整形するため、symlink だとリポジトリのファイルが直接上書きされて意図しない差分が入る。リポジトリ → 実行先は常にコピーで配布し、変更はリポジトリ側で編集してから配り直す。

その後:
1. Karabiner-Elements の GUI から complex_modifications の rule を有効化
2. Hammerspoon を再起動 (`init.lua` 自動読込)
3. (Parallels Windows 連携を使う場合) VM 内で `karabiner/assets/ahk/parallels_window_move.ahk` を AutoHotkey v2 で実行
4. Chrome の `chrome://extensions` でデベロッパーモードを ON →「パッケージ化されていない拡張機能を読み込む」で `~/.config/zero-reach-chrome/link-to-new-tab` を指定。F13+クリック (Chrome) でリンク先へ今のタブを遷移させ、F13+ミドルクリックで新しいタブ (バックグラウンド、フォーカスは元タブのまま) に開く。両者の違いは渡し先だけで、リンクの探し方は共通 (クリップボードへのコピーはしない。透明オーバーレイや same-origin の透明 iframe 越しでも下のリンクを拾う)。ここでのミドルクリックは Chrome での機能上の中ボタン (物理は右ボタン。Hammerspoon の右⇔中入れ替えが修飾キーを引き継いで中ボタンにする)。Karabiner は F13+左/右クリックを Cmd+Shift+同じボタンに変えるだけで、本体は拡張側。ページのスクリプトより先にイベントを捕まえて握りつぶすので、広告がクリックを横取りしない。内蔵トラックパッドのクリックは Karabiner が掴めないため外部マウスのみ (トラックパッドでは物理的に Cmd+Shift+クリックすれば同じ動作)。拡張を更新したら配り直して `chrome://extensions` で再読み込み
5. 同じ手順で `~/.config/zero-reach-chrome/split-tabs` も読み込む (Chrome 155 以降)。F13+V で今のタブと右隣のタブを Chrome のタブ分割表示にし、分割中のタブで押すと解除する。右隣が無い、グループや固定の状態が違うなど Chrome が分割を断る場合は何もしない。ショートカットが付かないときは `chrome://extensions/shortcuts` で Opt+Shift+V を割り当てる

## 検査 (`tests/`)

コミット前に `tests/run.sh` を回す (Python 標準機能と swiftc だけ。ビルド込みで数秒)。karabiner.json を読んで Karabiner の判定を真似るシミュレーター (`tests/karabiner_sim.py`) の上で、次を確かめる。

- **動作** — 過去に壊れた操作を押して出力を見る (Parallels のろ、Cmd+I、スペース右の BS、F13+C 2回、左Cmd 2回、Cmd+C 2回、F13+V が Chrome だけ など)
- **静的** — Karabiner 付属の lint / 前の設定に隠されてどの状態でも当たらない設定 / F13・英数レイヤーで使うキーがアプリや入力によって素通りしないか / ⌃⌘ を含む出力に数字を使っていないか
- **ファイル間の整合** — Karabiner が送る F15〜F20・`⌃⌥⌘英字`・`⌃F19` と、受け手 (Hammerspoon の TRIGGERS、DownloadsShelf の Carbon ホットキー、AHK) が過不足なく対応しているか。Chrome 拡張のショートカットを Chrome 前面で送っているか
- **ファズ** — 押す/離す・アプリ切替・入力切替を乱数で 1 万通り流し、全部離して待った後に変数 (f13_pressed など) が残らないか。失敗したら再現する操作列を縮めて表示する。`FUZZ_N` / `FUZZ_SEED` で回数と種を変えられる

- **DownloadsShelf の名前変更のファズ** (`tests/rename_fuzz.swift`) — 一時フォルダに中身の違うファイルを作り、乱数の名前 (大文字小文字・濁点やアクセントの合成/分解の違い、他のファイルと同じ名前扱いになる名前、`/` `:`・先頭の `.`、255 バイト前後、絵文字、見えない文字、改行・NUL など) に変える。ファイルが消えない・上書きされないこと、変えられなかった時は何も変わらないこと、結果 (変えた / 使えない名前 / 同じ名前がある) が期待どおりかを確かめる。名前変更の中身は画面から切り離して `downloads-shelf/RenameFile.swift` に置いてあり、ファズはそれだけを一時フォルダでビルドして回す (アプリは再ビルドしない)

シミュレーターが真似るのはこの karabiner.json が使う機能だけで、知らない機能が出てくると止まる。時間の扱い (ダブルタップ判定の取り消しの順序など) はドキュメントに無い部分を実機の動きに合わせて決めており、その前提は `karabiner_sim.py` の冒頭に書いてある。実際のキー入力・Parallels・IME・Hammerspoon の画面処理は対象外で、手で確かめる。`KARABINER_JSON=~/.config/karabiner/karabiner.json python3 tests/test_karabiner.py` で配布先を検査することもできる。

## 前提環境

- macOS (Apple Silicon で確認)
- [Karabiner-Elements](https://karabiner-elements.pqrs.org/)
- [Hammerspoon](https://www.hammerspoon.org/)
- (任意) Parallels Desktop + Windows VM + [AutoHotkey v2](https://www.autohotkey.com/)

## 関連

- 移行元 (Windows + AHK): [okamurax/Zero-Reach-AHK](https://github.com/okamurax/Zero-Reach-AHK)

## DownloadsShelf (`downloads-shelf/`)

英数+E で出す `~/Downloads` 専用の置き場。Finder 窓でサイドバー等を隠すと次に開く Finder 窓にも引き継がれるため、普段使いの Finder と見た目を分ける目的で自作した。

- 対象は `~/Downloads` と Dropbox の `カメラアップロード` (`~/Library/CloudStorage/Dropbox/カメラアップロード`)。2つは区別せず1つの一覧にまとめる (箱の正規表現もファイル名だけに当てる)。カメラアップロードのファイルをゴミ箱へ入れると Dropbox 上からも消える

- 追加日の新しい順に並べ、フォルダの変更を監視して自動更新
- 他アプリへドラッグで渡せる (複数選択可、範囲選択も可)。常にコピー扱いで、Finder 窓へ落としても移動にならない。ダブルクリックで既定アプリで開く
- 英数+E: 手前にあれば隠す / 後ろにあれば手前に出す / 隠れていれば一番右の画面の右端 (幅は左の列 6 列分・シェルフ 4 列分・自作タスクバーを除いた全高) に置いて出す。配置してから表示するので、古い位置に一瞬出ることはない
- 普通の窓なので他の窓の後ろにも回る。Esc / 閉じるボタンでアプリごと隠す。Dock アイコン・自作タスクバーには出さない
- Hammerspoon が起動時に裏で立ち上げて常駐させる (出すたびの起動待ちが無い)
- 一覧は上下に並ぶ「箱」に分かれる。箱ごとに表示するファイル名を見出しの欄に正規表現で指定する (`\.xlsx?$`、`^IMG_` など。部分一致・大文字小文字は区別しない・空欄で全部。書き方が誤っていると赤字になり何も出ない)
  - 箱は見え方だけなので、同じファイルが複数の箱に出てよい。指定は欄からフォーカスが外れた時点 (Enter 含む) で反映
  - 横幅いっぱい・高さはファイル数なり。見出しのクリックで開閉、見出しの空き部分を上下にドラッグで並べ替え
  - 件数は入力欄の区切り線のすぐ右。見出しの右は「名前・日付・表示切替」、間を空けて「×」。表示切替で箱ごとにサムネイル / リスト表示、× で箱を削除 (箱のファイルを全部ゴミ箱へ入れるボタンは、押し間違いが危険すぎるので外した)
  - 見出しの「名前」「日付」で箱ごとに並び順を切替。今の並びの方を押すと昇順/降順が入れ替わる (矢印で表示。切り替えた直後は名前なら昇順、日付なら新しい順)
  - 構成 (正規表現・開閉・箱の並び・表示・並び順) は UserDefaults に保存され、再起動しても残る
- サムネイルの横の数は枠 (104px) が入るだけ詰め、余りをセル幅に均等に配る
- 窓の左の列 (サムネイル 6 個分の幅) の上半分はターミナル。Claude Code を動かすためのもの
  - 画面は WKWebView の中の xterm.js (`downloads-shelf/terminal/`。Windows 側の Tsuzuri の AI の欄と同じ部品を持ってきた)。中のシェルとは疑似端末 (forkpty) でつなぐ
  - ~/Downloads でログインシェルを起動し、そのまま claude を動かす (アプリの起動 = ログイン時から)。claude を終えると普通のシェルになる。窓を隠しても動き続け、シェルが終わったら次にキーを押した時に起動し直す (また claude から)
  - claude には Tsuzuri と同じく、起動時に「ここが DownloadsShelf のターミナルで、左下がプレビュー」という指示 (`--append-system-prompt-file`) を、話しかけるたびにフック (`UserPromptSubmit`) で「今の状態」(プレビュー中のファイルのフルパス。無ければ無いと) を渡す。「これ」と言えばプレビュー中のファイルのこと。ファイルは `~/Library/Application Support/local.zero-reach.downloads-shelf/` の `instructions.md`・`settings.json` (起動のたびに書き直す)・`state.md` (プレビューが変わるたびに書き直す)。claude を終えてから手で打った `claude` にはこれらが付かない
  - キーは Windows Terminal と同じ感覚になるよう Cmd を読み替える (Karabiner で物理 Ctrl が Cmd のため): Cmd+C は選んでいればコピー・無ければ中断、Cmd+V は貼り付け (画像だけなら Claude Code が自分で読む ^V)、ほかの Cmd+英字は Ctrl+英字、Cmd+Backspace は直前の 1 単語を消す。Shift+Enter は改行。右クリックは選んでいればコピー・無ければ貼り付け。Esc は窓を隠さず中のプログラムへ
  - シェルフや Finder からファイルを落とすとパスを貼り付ける。端末の中のリンクは既定のブラウザで開く
- 左の列の下半分はプレビュー欄。シェルフでファイルを 1 つ選ぶと、Space を押さなくてもクイックルックと同じ表示で中身が出る (音声は再生、PDF はスクロールできる)。複数選択・選択無しの時は空
- 動画を選ぶと、プレビュー欄は MovieCutter (同じ Workspace の別リポジトリ) の切り出し画面になる。開始・終了をキーフレーム単位で決めて「書き出す」(範囲だけ) か「範囲を消して書き出す」(前後をつなぐ) で、元と同じフォルダに「名前_」で書き出す (再エンコードなし)。画面の上でスクロールすると音量が変わる。切り出し画面をクリックしてから外をクリックするまでの間は、← → ↑ ↓ / Space が切り出し画面の操作になる (それ以外の時は今までどおり一覧の操作)
- 箱の上の検索欄で、全部の箱をファイル名で絞り込む (打つたびに反映、空白区切りは AND)。× か Esc で消すと元に戻る
- タイトルバー右に「すべて開く」「すべて閉じる」「箱を追加」「名前を変更」「ゴミ箱に入れる」(選択中をゴミ箱へ。Finder の「戻す」が効く)。それ以外のファイル操作は持たない (Finder で行う)
- 選択が 1 つの時、Enter か「名前を変更」で名前を変える (拡張子を除いた部分が選ばれた状態で開く。拡張子が変わる時は確認を挟む)。ファイルを失わない手順にしている
  - 同じフォルダ内で `renamex_np` 1 回だけで変える (コピー+削除はしない)。失敗しても元のファイルは元の名前のまま残る
  - `RENAME_EXCL` 付きなので、同名のファイルがあれば上書きせずエラーになる (調べてから変える方式と違い、その間に同名ができても上書きしない)
  - 大文字小文字・濁点の表し方だけの違いは同じファイルと確かめてから変える。`/` `:`・先頭の `.`・改行などの制御文字・255 バイト超の名前は受け付けない (改行入りの名前はターミナルへ落とした時に Enter として働くため)
- 配色は Mattermost のサイドバー風の紺 (ライト/ダーク設定によらず固定)

ビルドと配布は `downloads-shelf/build.sh` (Xcode 不要、swiftc のみ)。切り出し画面は `../MovieCutter/Sources/MovieCutter/` の `CutterView.swift`・`PlayerView.swift`・`VideoTrimmer.swift` をコピーせず直接ビルドに含めるので、MovieCutter が同じ Workspace に無いとビルドできない。コマンドラインツールの macOS 27 SDK では SwiftUI がビルドできないため、26 の SDK に固定している。`~/Applications/DownloadsShelf.app` に置かれる。署名は `downloads-shelf/make-cert.sh` でログインキーチェーンに作る自己署名証明書 (マシンごとに一度だけ実行)。アドホック署名だと再ビルドのたびにダウンロードフォルダへのアクセス許可を聞かれるため、同じ証明書で署名し続けて許可を初回だけにしている。
