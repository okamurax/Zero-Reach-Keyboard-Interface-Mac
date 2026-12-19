// シェルフ・ファイラー・ターミナルの、画面に依存しない判断だけを集めたもの (Foundation だけを使う)。
// 画面側 (DownloadsShelf.swift / FilerPane.swift) はここの関数を呼ぶだけにして、tests/shelf_logic_test.swift から直接検査する。
// 中身は元の場所から切り出しただけで、動きは変えていない。
// CoreGraphics は窓の位置の計算 (CGRect の intersects / maxX 等) のためだけ。画面の部品は使わない

import CoreGraphics
import Foundation

// MARK: - 箱 (シェルフ)

// 箱の設定。id は選択の持ち越しと見出しからの操作を、並びが変わっても取り違えないため
struct Box: Codable {
    var id = UUID()
    var filter: String
    var open = true
    var list = false   // true でリスト表示
    var byName = false     // 並び: true で名前順、false で追加日順
    var ascending = false  // true で昇順 (名前は A→Z、日付は古い順)

    // ファイル名に対する正規表現 (部分一致)。書き方が誤っていれば nil で、その箱には何も出さない
    // 空欄は全部 (空文字の式は NSRegularExpression が受け付けないので、何にでも一致する (?:) に置き換える)
    var regex: NSRegularExpression? { try? NSRegularExpression(pattern: filter.isEmpty ? "(?:)" : filter, options: [.caseInsensitive]) }

    // 1 回の絞り込みにかけてよい時間。(a+)+$ のような式は名前によって照合が終わらなくなり、
    // メインスレッドで回すので窓ごと固まる (しかも保存されて起動のたびに固まる)。超えたら書き方の誤りと同じく何も出さない
    static let matchBudget: TimeInterval = 0.2

    // 受け取る urls は新しい順。それを箱の並びに並べ直して返す
    func filtered(_ urls: [URL]) -> [URL] {
        guard let regex else { return [] }
        let deadline = Date().addingTimeInterval(Box.matchBudget)
        var timedOut = false
        var hits: [URL] = []
        for url in urls {
            let name = url.lastPathComponent
            var matched = false
            // reportProgress で照合の途中にも呼ばれるので、そこで時間切れを見て止められる
            regex.enumerateMatches(in: name, options: [.reportProgress], range: NSRange(name.startIndex..., in: name)) { m, _, stop in
                if m != nil { matched = true; stop.pointee = true }
                else if Date() > deadline { timedOut = true; stop.pointee = true }
            }
            if timedOut { return [] }
            if matched { hits.append(url) }
        }
        if byName {
            // Finder と同じ比較 (数字は数として、大文字小文字・全角半角は区別しない)
            hits.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            if !ascending { hits.reverse() }
        } else if ascending {
            hits.reverse()
        }
        return hits
    }
}

// 保存してある箱の構成 (UserDefaults の "boxes")。無い・読めない時は全部を出す箱 1 つ
func decodeBoxes(_ data: Data?) -> [Box] {
    if let data, let saved = try? JSONDecoder().decode([Box].self, from: data) { return saved }
    return [Box(filter: "")]
}

// MARK: - 検索 (シェルフの検索欄・ファイラーの絞り込み欄)

// 空白 (全角の空白も含む) 区切りの語
func splitSearchWords(_ text: String) -> [String] {
    text.split { $0.isWhitespace }.map(String.init)
}

// 全部の語を含む名前か (AND)。語が無ければ全部が合う。大文字小文字・全角半角は区別しない
// (localizedStandardContains は全角半角を区別するので、比べる前に両方を揃える)
func matchesSearch(_ name: String, _ words: [String]) -> Bool {
    let n = foldWidth(name)
    return words.allSatisfy { n.localizedStandardContains(foldWidth($0)) }
}

// 半角カナ (U+FF66〜FF9F) は全角カナへ (ｶﾞ → ガ と濁点ごと 1 文字に)、全角の英数記号 (U+FF01〜FF5E) は半角へ。
// 全部を片方の幅へ寄せると、半角へなら濁点が別の文字になって「カイト」が「ガイド」に合い、
// 全角へならアクセントを無視しなくなる (「resume」が「Résumé」に合わない) ので、範囲を分けて揃える
private let halfwidthKanaToFull = StringTransform("[\\uFF66-\\uFF9F] Halfwidth-Fullwidth")
private let fullwidthAsciiToHalf = StringTransform("[\\uFF01-\\uFF5E] Fullwidth-Halfwidth")
private func foldWidth(_ s: String) -> String {
    let kana = s.applyingTransform(halfwidthKanaToFull, reverse: false) ?? s
    return kana.applyingTransform(fullwidthAsciiToHalf, reverse: false) ?? kana
}

// MARK: - 並び順 (シェルフの箱の見出し・ファイラー)

// 今の並びのボタンなら昇順/降順を入れ替え、もう一方なら並びを切り替える (名前は昇順、日付は新しい順から)
func toggledSort(byName: Bool, ascending: Bool, pressedName: Bool) -> (byName: Bool, ascending: Bool) {
    if byName == pressedName { return (byName, !ascending) }
    return (pressedName, pressedName)
}

// ファイラーの並び順の保存形式: 「name」か「date」に、昇順の + か降順の -
func filerSortString(byName: Bool, ascending: Bool) -> String {
    (byName ? "name" : "date") + (ascending ? "+" : "-")
}

func parseFilerSort(_ saved: String?) -> (byName: Bool, ascending: Bool) {
    let sort = saved ?? "name+"
    return (!sort.hasPrefix("date"), sort.hasSuffix("+"))
}

struct FilerSortKey {
    var isFolder: Bool
    var name: String
    var added: Date
}

// ファイラーの中身の並び: フォルダが先。その中を名前順 (Finder と同じ比較) か追加日順に
func filerSortsBefore(_ a: FilerSortKey, _ b: FilerSortKey, byName: Bool, ascending: Bool) -> Bool {
    if a.isFolder != b.isFolder { return a.isFolder }
    let order = a.name.localizedStandardCompare(b.name)
    let byNameAsc = order == .orderedAscending
    // 名前が同じと判定された時は、降順でも「前」と答えない (a < a を true にすると並べ替えの約束に反する)
    if byName { return ascending ? byNameAsc : order == .orderedDescending }
    if a.added != b.added { return (a.added < b.added) == ascending }
    return byNameAsc
}

// MARK: - ファイラーの対象

// 移し先: ブックマーク欄で選んだフォルダ (消えていれば今いるフォルダ)、中身の欄で 1 つだけ選んでいるのがフォルダならそこ、
// それ以外は今いるフォルダ
func filerDestination(pin: (url: URL, missing: Bool)?, selected: [(url: URL, isFolder: Bool)], current: URL) -> URL {
    if let pin { return pin.missing ? current : pin.url }
    if selected.count == 1, let e = selected.first, e.isFolder { return e.url }
    return current
}

// 1 つだけ選んでいる時のそれ (名前の変更の対象。シェルフ・ファイラーとも)
func onlyOne(_ urls: [URL]) -> URL? {
    urls.count == 1 ? urls[0] : nil
}

// プレビューに出すファイル (ファイラーの中身の欄でファイルを 1 つだけ選んでいる時)
func filerPickedFile(_ selected: [(url: URL, isFolder: Bool)]) -> URL? {
    guard selected.count == 1, let e = selected.first, !e.isFolder else { return nil }
    return e.url
}

// 今いるフォルダが消えていたら (外で消された・ドライブを外した)、ある所まで上がる
func nearestExistingDir(_ url: URL) -> URL {
    let fm = FileManager.default
    var dir = url
    var isDir: ObjCBool = false
    while !(fm.fileExists(atPath: dir.path, isDirectory: &isDir) && isDir.boolValue) && dir.path != "/" {
        dir = dir.deletingLastPathComponent()
    }
    return dir
}

// アドレスバーに打ったパス。前後の空白を除き ~ を展開して、フォルダ (パッケージを含む) ならその場所。それ以外は nil
func resolveAddress(_ text: String) -> URL? {
    let path = (text.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
    var isDir: ObjCBool = false
    if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
        return URL(fileURLWithPath: path)
    }
    return nil
}

// MARK: - コピー・移動 (画面側の前後)

// 送る順 (名前順)
func transferOrder(_ sources: [URL]) -> [URL] {
    sources.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
}

// 移し先に同名があるもの (「両方とも残す」を聞く対象)。同じフォルダへの移動は何もしないので除く。
// 選んだ物どうしが同じ名前の時も、後から送る方は先に送った物とぶつかるので含める
// (APFS と同じく、大文字小文字と濁点の合成・分解だけの違いは同じ名前とみなす)
func transferConflictList(_ urls: [URL], into dest: URL, move: Bool) -> [URL] {
    let sameFolder = dest.standardizedFileURL.path
    var sending = Set<String>()
    return urls.filter { u in
        if move && u.deletingLastPathComponent().standardizedFileURL.path == sameFolder { return false }
        let first = sending.insert(u.lastPathComponent.precomposedStringWithCanonicalMapping.lowercased()).inserted
        return !first || transferConflicts(u, into: dest)
    }
}

// できなかった物の知らせ (見出しと本文)。できなかった物が無ければ nil
func transferFailureAlert(_ results: [(URL, TransferOutcome)], verb: String) -> (title: String, body: String)? {
    var failed: [String] = [], partial: [String] = []
    for (u, r) in results {
        switch r {
        case .failed(let reason): failed.append("・\(u.lastPathComponent): \(reason)")
        case .partial(let reason): partial.append("・\(u.lastPathComponent): \(reason)")
        case .done, .skipped: break
        }
    }
    func list(_ lines: [String]) -> String {
        lines.prefix(8).joined(separator: "\n") + (lines.count > 8 ? "\n…ほか \(lines.count - 8) 個" : "")
    }
    var parts: [String] = []
    if !failed.isEmpty { parts.append(list(failed) + "\n\n元のファイルはそのまま残っています。") }
    if !partial.isEmpty { parts.append(list(partial)) }
    guard !parts.isEmpty else { return nil }
    return ("\(failed.count + partial.count) 個を\(verb)できませんでした", parts.joined(separator: "\n\n"))
}

// MARK: - 名前の変更 (画面側の前後)

// 名前を入れる欄で最初に選んでおく長さ (UTF-16 の数)。拡張子を除いた部分。フォルダ・拡張子なし・. 始まりは全体
func renameInitialSelection(_ name: String, isFolder: Bool) -> Int {
    let ext = isFolder ? "" : (name as NSString).pathExtension
    return ext.isEmpty || name.hasPrefix(".") ? name.utf16.count : name.utf16.count - ext.utf16.count - 1
}

// 拡張子が変わる時に聞く文 (大文字小文字だけの違いは変わらない扱い)。変わらなければ nil
func extensionChangeQuestion(_ src: URL, _ name: String) -> String? {
    let oldExt = src.pathExtension, newExt = (name as NSString).pathExtension
    guard oldExt.lowercased() != newExt.lowercased() else { return nil }
    return newExt.isEmpty ? "拡張子「.\(oldExt)」を取り除きますか?"
        : oldExt.isEmpty ? "拡張子「.\(newExt)」を付けますか?" : "拡張子を「.\(oldExt)」から「.\(newExt)」に変えますか?"
}

// MARK: - ターミナル

// シェルの引用符で囲む ('...'。中の ' は '\'' に)
func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

// ターミナルへファイルを落とした時に貼る文字列 (パスを引用符で囲んで空白区切り、最後に空白)
func droppedPathsText(_ urls: [URL]) -> String {
    urls.map { shellQuote($0.path) }.joined(separator: " ") + " "
}

enum TerminalKey: Equatable {
    case send(String)       // そのまま端末へ
    case copyOrInterrupt    // 選んでいればコピー、無ければ ^C
    case paste
}

// Cmd だけを押した時のキーの読み替え (Windows Terminal と同じ感覚に)。nil なら読み替えない (普段どおりのメニュー等へ)
func terminalCommandKey(isDeleteKey: Bool, characters: String?) -> TerminalKey? {
    if isDeleteKey { return .send("\u{17}") }   // 直前の 1 単語を消す (^W)
    guard let ch = characters?.lowercased(), ch.count == 1,
          let a = ch.unicodeScalars.first, a.value >= 0x61, a.value <= 0x7a
    else { return nil }
    switch ch {
    case "c": return .copyOrInterrupt
    case "v": return .paste
    default: return .send(String(UnicodeScalar(a.value - 0x60)!))
    }
}

enum TerminalClipboardAction: Equatable {
    case copy(String)
    case pasteText(String)
    case send(String)
}

// Cmd+C: 選んでいればコピー、選んでいなければ中断 (^C)
func copyOrInterruptAction(selection: String?) -> TerminalClipboardAction {
    if let t = selection, !t.isEmpty { return .copy(t) }
    return .send("\u{03}")
}

// Cmd+V: 文字があれば貼り付け、画像だけなら ^V (Claude Code が自分で読む)。どちらも無ければ何もしない
func pasteAction(text: String?, hasImage: Bool) -> TerminalClipboardAction? {
    if let t = text, !t.isEmpty { return .pasteText(t) }
    if hasImage { return .send("\u{16}") }
    return nil
}

// MARK: - claude に渡す今の状態

// 選んでいる物の一覧。多い時は先頭 20 個 (パスの Finder 順) と総数
func claudeStateList(_ urls: [URL], _ indent: String) -> String {
    guard !urls.isEmpty else { return "なし\n" }
    let sorted = urls.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    return "\(urls.count) 個\n" + sorted.prefix(20).map { "\(indent)- \($0.path)\n" }.joined()
        + (urls.count > 20 ? "\(indent)- …ほか \(urls.count - 20) 個\n" : "")
}

struct ClaudeFilerState {
    var name: String
    var current: URL
    var selected: [URL]
    var destination: URL
}

// preview はプレビュー中のファイルのパスと大きさの表示
func claudeStateText(preview: (path: String, size: String)?, shelf: [URL], filers: [ClaudeFilerState], bookmarks: [URL]) -> String {
    var t = "# DownloadsShelf の今の状態 (話しかけた時点)\n"
    if let preview {
        t += "- プレビュー中のファイル: \(preview.path) (\(preview.size))\n"
    } else {
        t += "- プレビュー中のファイル: なし\n"
    }
    t += "- シェルフで選んでいる物: " + claudeStateList(shelf, "  ")
    for f in filers {
        t += "- \(f.name)のファイラー\n"
        t += "  - 開いているフォルダ: \(f.current.path)\n"
        t += "  - 選んでいる物: " + claudeStateList(f.selected, "    ")
        t += "  - 送り先 (ここへコピー・移動する時): \(f.destination.path)\n"
    }
    t += "- ブックマーク: " + claudeStateList(bookmarks, "  ")
    return t
}

// MARK: - 窓の出し入れ

enum ToggleAction: Equatable { case hide, bringToFront, show }

// 英数+E: 手前にある → 隠す / 後ろにある → 手前に出す / 隠れている (最小化を含む) → 出す
func toggleAction(visible: Bool, miniaturized: Bool, appActive: Bool, keyWindow: Bool) -> ToggleAction {
    let onScreen = visible && !miniaturized
    if onScreen && appActive && keyWindow { return .hide }
    if onScreen { return .bringToFront }
    return .show
}

// 初めて出す時の窓の位置。保存した位置 (NSStringFromRect) が今の画面のどれかに掛かればそれ。
// 掛からない・無ければ一番右の画面の右端に、幅 width (画面より広ければ画面幅)・下は bottomInset を空けた全高。画面が無ければ nil
func initialWindowFrame(saved: String?, screens: [(frame: CGRect, visible: CGRect)], width: CGFloat, bottomInset: CGFloat) -> CGRect? {
    if let saved = saved.map(NSRectFromString), saved.width > 0,
       screens.contains(where: { $0.visible.intersects(saved) }) {
        return saved
    }
    guard let vis = (screens.max { $0.frame.maxX < $1.frame.maxX })?.visible else { return nil }
    let w = min(vis.width, width)
    return CGRect(x: vis.maxX - w, y: vis.minY + bottomInset, width: w, height: vis.height - bottomInset)
}
