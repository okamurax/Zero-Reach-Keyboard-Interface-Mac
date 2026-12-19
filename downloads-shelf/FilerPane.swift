// シェルフの左に 2 つ並ぶファイラー (左・右)。ここで選んだものを相手のファイラーへコピー・移動し、
// シェルフからのコピー・移動 (シェルフの下のボタン) を受ける。
// - 上はアドレスバー (今いるフォルダのパス)。パスを打って Enter で移る (~ 可)。「↑」で 1 つ上へ。右端のボタンで一覧 / サムネイル表示、
//   その左の「名前」「日付」で並び順 (シェルフの箱の見出しと同じ。今の並びの方を押すと昇順/降順の切替)
// - その下は絞り込み欄。打つたびに中身の一覧を名前で絞る (空白区切りは AND。大文字小文字・全角半角は区別しない)。
//   右の × か Esc で消す。フォルダを移ると消える。ブックマーク欄は絞らない
// - その下はブックマーク欄、区切り線、今いるフォルダの中身 (フォルダが先。並びは名前順か追加日順)。隠しファイル・隠しフォルダも薄く出す (.DS_Store は出さない)
//   一覧表示ではファイルサイズも出す。フォルダのダブルクリックで中へ、ファイル (.app などのパッケージを含む) は関連付けのアプリで開く
// - フォルダの ☆ でブックマーク (左右で共通。どちらで付け外ししても両方に出る)。ブックマーク欄は中身と一緒にスクロールせず上に固定
//   (多すぎる時だけ欄の中でスクロール)。そこで選べば移し先、ダブルクリックでそのファイラーだけがそこへ移る
//   消えた・ドライブを外したフォルダは薄く出す (外すこともできる)
// - 中身は複数選べる (フォルダも可。ブックマーク欄の行は操作の対象にならない)
// - 一番下に相手の移し先の名前と、ボタン「コピー」「移動」(相手のファイラーへ。左は →、右は ←)「名前を変更」(1 つ選んでいる時)
//   「削除」(ゴミ箱へ)。どれも中身の欄で選んでいる物に対して
// - 受ける側としての移し先は「1 つだけ選んでいるフォルダ (ブックマーク欄を含む)」。それ以外は今いるフォルダ
// - ファイルを 1 つ選ぶとプレビュー欄に出る (シェルフの選択を変えるとシェルフ側の表示に戻る)
// - 中身は開いた時・移った時・コピー/移動の後・窓を出した時・ブックマークを変えた時に読み直す (フォルダの監視はしない)
// - 最後にいたフォルダ・表示の種類・並び順・ブックマークは UserDefaults に残す
// キー操作 (ショートカット) は持たない。コピー・移動の中身 (上書きしない手順) は TransferFiles.swift

import AppKit
import QuickLookThumbnailing

let filerWidth: CGFloat = 340

// ブックマーク (左右のファイラーで共通)。変えたら両方が読み直す
enum FilerBookmarks {
    static let key = "filerBookmarks"
    static let changed = Notification.Name("FilerBookmarksChanged")
    static var paths: [String] = UserDefaults.standard.stringArray(forKey: key) ?? []

    static func toggle(_ path: String) {
        if let i = paths.firstIndex(of: path) { paths.remove(at: i) } else { paths.append(path) }   // 足すのは末尾
        UserDefaults.standard.set(paths, forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

final class FilerPane: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate,
                       NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    let view = NSView()
    let name: String   // 「左」「右」(コピー・移動の元の表示に使う)
    private let pathKey: String
    private let modeKey: String
    private let address = NSTextField()
    private let search = NSTextField()
    private var clearButton: NSButton!
    private var modeButton: NSButton!
    private let sortName = NSButton()   // 名前順。並び中に押すと昇順/降順の切替
    private let sortDate = NSButton()   // 追加日順。同上
    private let sortKey: String
    private let pinTable = NSTableView()   // ブックマーク欄 (上に固定)
    private let table = NSTableView()      // 中身 (一覧表示)
    private let grid = FilerGrid()         // 中身 (サムネイル表示)
    private var listScroll: NSScrollView!
    private var gridScroll: NSScrollView!
    private var pinHeight: NSLayoutConstraint!
    private var pinLineHeight: NSLayoutConstraint!
    private let destLabel = NSTextField(labelWithString: "")   // 相手の移し先 (AppDelegate が setTarget で入れる)
    private var targetText = ""
    private var copyButton: NSButton!
    private var moveButton: NSButton!
    private var renameButton: NSButton!
    private var trashButton: NSButton!
    private let toRight: Bool   // 左のファイラー (送り先が右)
    private(set) var current: URL
    private struct Entry {
        var url: URL
        var isFolder: Bool
        var missing = false   // ブックマークしたのに無くなったフォルダ
        var hidden = false    // 隠しファイル・隠しフォルダ (薄く出す)
        var size = ""
        var added = Date.distantPast   // フォルダに入った日 (取れなければ作成日)。シェルフの「日付」と同じ
    }
    private var pins: [Entry] = []
    private var all: [Entry] = []       // 今いるフォルダの中身
    private var entries: [Entry] = []   // そのうち絞り込みに合う物 (表示している分)
    private var thumbs: [URL: NSImage] = [:]
    private var gridMode: Bool
    private var byName: Bool      // 並び: true で名前順、false で追加日順
    private var ascending: Bool   // true で昇順 (名前は A→Z、日付は古い順)
    private var busy = false
    private var restoring = false   // 読み直しで選択を付け直している間 (選んだ扱いにしない)
    var onTransfer: ((_ move: Bool) -> Void)?
    var onRename: (() -> Void)?
    var onTrash: (() -> Void)?
    var onSelect: ((_ byUser: Bool) -> Void)?   // 選択が変わった (読み直しで付け直した時は byUser = false)

    // key は UserDefaults の名前の区別。左は以前の 1 つだけの頃の名前をそのまま使う
    init(key: String, name: String) {
        self.name = name
        toRight = key == "left"
        pathKey = key == "left" ? "filerPath" : "filerPath.\(key)"
        modeKey = "filerGrid.\(key)"
        current = UserDefaults.standard.string(forKey: pathKey).map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        gridMode = UserDefaults.standard.bool(forKey: modeKey)
        sortKey = "filerSort.\(key)"
        // 「name」か「date」に、昇順の + か降順の - (ShelfLogic.swift の parseFilerSort)
        (byName, ascending) = parseFilerSort(UserDefaults.standard.string(forKey: sortKey))
        super.init()
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(bookmarksChanged), name: FilerBookmarks.changed, object: nil)
        reload()
    }

    // 移し先: 1 つだけ選んでいるのがフォルダならそこ、それ以外は今いるフォルダ
    var destination: URL {
        let pin = pins.indices.contains(pinTable.selectedRow) ? pins[pinTable.selectedRow] : nil
        return filerDestination(pin: pin.map { ($0.url, $0.missing) }, selected: selectedEntries, current: current)
    }

    // 中身の欄で選んでいる物 (ShelfLogic.swift の判断に渡す形)
    private var selectedEntries: [(url: URL, isFolder: Bool)] { contentSelection.map { (entries[$0].url, entries[$0].isFolder) } }

    // コピー・移動の元 (中身の欄で選んでいる物)
    var selectedURLs: [URL] { contentSelection.map { entries[$0].url } }

    // 名前を変える物 (中身の欄で 1 つだけ選んでいる時。フォルダも可)
    var renameTarget: URL? { onlyOne(selectedURLs) }

    // プレビューに出すファイル (中身の欄でファイルを 1 つだけ選んでいる時)
    var pickedFile: URL? { filerPickedFile(selectedEntries) }

    private var contentSelection: IndexSet {
        let s = gridMode ? IndexSet(grid.selectionIndexPaths.map { $0.item }) : table.selectedRowIndexes
        return s.filteredIndexSet { entries.indices.contains($0) }
    }

    private var contentView: NSView { gridMode ? grid : table }

    // 相手のファイラーの移し先 (一番下に出す)
    func setTarget(_ text: String, path: String) {
        targetText = text
        destLabel.toolTip = path
        if !busy { destLabel.stringValue = text }
    }

    // コピー・移動の最中はボタンを止め、何をしているかを出す
    func setBusy(_ text: String?) {
        busy = text != nil
        destLabel.stringValue = text ?? targetText
        updateButtons()
    }

    // MARK: - 画面

    private func iconButton(_ symbol: String, _ tip: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!, target: self, action: action)
        b.isBordered = false
        b.contentTintColor = mmText
        b.toolTip = tip
        return b
    }

    private func build() {
        let up = iconButton("arrow.up", "1 つ上のフォルダ", #selector(goUp))
        modeButton = iconButton("square.grid.2x2", "", #selector(toggleMode))

        address.isBezeled = false
        address.drawsBackground = false
        address.focusRingType = .none
        address.font = .systemFont(ofSize: 12)
        address.textColor = NSColor.white.withAlphaComponent(0.9)
        address.lineBreakMode = .byTruncatingHead   // 長いパスは先頭を詰め、今いるフォルダ名を見せる
        address.cell?.isScrollable = true
        address.delegate = self
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)   // 狭い時はパスの方を詰める
        for (b, action) in [(sortName, #selector(sortNameTapped)), (sortDate, #selector(sortDateTapped))] {
            b.isBordered = false
            b.target = self
            b.action = action
            b.setContentHuggingPriority(.required, for: .horizontal)
        }
        sortName.toolTip = "名前順にする (名前順の時は昇順/降順の切替)"
        sortDate.toolTip = "追加日順にする (日付順の時は新しい順/古い順の切替)"

        let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!)
        glass.contentTintColor = NSColor.white.withAlphaComponent(0.4)
        search.isBezeled = false
        search.drawsBackground = false
        search.focusRingType = .none
        search.font = .systemFont(ofSize: 12)
        search.textColor = NSColor.white.withAlphaComponent(0.9)
        search.placeholderAttributedString = NSAttributedString(string: "名前で絞り込み", attributes: [
            .foregroundColor: NSColor.white.withAlphaComponent(0.32), .font: NSFont.systemFont(ofSize: 12)])
        search.cell?.isScrollable = true
        search.delegate = self
        clearButton = iconButton("xmark", "絞り込みを消す", #selector(clearSearch))
        clearButton.isHidden = true

        func list(_ t: NSTableView) -> NSScrollView {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
            column.resizingMask = .autoresizingMask
            t.addTableColumn(column)
            t.headerView = nil
            t.rowHeight = 22
            t.style = .plain
            t.backgroundColor = .clear
            t.allowsEmptySelection = true
            t.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
            t.dataSource = self
            t.delegate = self
            t.target = self
            t.doubleAction = #selector(tableDoubleClicked(_:))
            return scrollView(t)
        }
        let pinScroll = list(pinTable)
        pinScroll.verticalScrollElasticity = .none   // 収まっている時は動かない
        pinTable.allowsMultipleSelection = false
        listScroll = list(table)
        table.allowsMultipleSelection = true

        let layout = NSCollectionViewFlowLayout()
        layout.minimumInteritemSpacing = FilerGridItem.gap
        layout.minimumLineSpacing = 4
        layout.sectionInset = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        grid.collectionViewLayout = layout
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.backgroundColors = [.clear]
        grid.dataSource = self
        grid.delegate = self
        grid.register(FilerGridItem.self, forItemWithIdentifier: FilerGridItem.id)
        grid.onOpen = { [weak self] i in
            guard let self, self.entries.indices.contains(i) else { return }
            self.open(self.entries[i])
        }
        gridScroll = scrollView(grid)

        // 一番下: 相手へ送るボタンは相手の側の端に寄せ、矢印も相手の方へ向ける
        copyButton = smallButton(toRight ? "コピー →" : "← コピー", self, #selector(copyTapped))
        moveButton = smallButton(toRight ? "移動 →" : "← 移動", self, #selector(moveTapped))
        renameButton = smallButton("名前を変更", self, #selector(renameTapped))
        trashButton = smallButton("削除", self, #selector(trashTapped))
        trashButton.toolTip = "ゴミ箱に入れる"
        let send: [NSView] = [copyButton, moveButton], edit: [NSView] = [renameButton, trashButton]
        let bar = toRight
            ? actionBar(left: nil, right: destLabel, leading: edit, center: [], trailing: send)
            : actionBar(left: destLabel, right: nil, leading: send, center: [], trailing: edit)

        func line() -> NSBox {
            let b = NSBox()
            b.boxType = .custom
            b.borderWidth = 0
            b.fillColor = NSColor.white.withAlphaComponent(0.1)
            return b
        }
        let topLine = line(), searchLine = line(), pinLine = line()
        for v in [up, address, sortName, sortDate, modeButton!, topLine, glass, search, clearButton!, searchLine, pinScroll, pinLine,
                  listScroll!, gridScroll!, bar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        func fullWidth(_ v: NSView) -> [NSLayoutConstraint] {
            [v.leadingAnchor.constraint(equalTo: view.leadingAnchor), v.trailingAnchor.constraint(equalTo: view.trailingAnchor)]
        }
        NSLayoutConstraint.activate([
            up.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            up.topAnchor.constraint(equalTo: view.topAnchor),
            up.widthAnchor.constraint(equalToConstant: 22),
            up.heightAnchor.constraint(equalToConstant: 30),
            address.leadingAnchor.constraint(equalTo: up.trailingAnchor, constant: 4),
            address.trailingAnchor.constraint(equalTo: sortName.leadingAnchor, constant: -6),
            sortName.trailingAnchor.constraint(equalTo: sortDate.leadingAnchor, constant: -8),
            sortName.centerYAnchor.constraint(equalTo: up.centerYAnchor),
            sortDate.trailingAnchor.constraint(equalTo: modeButton.leadingAnchor, constant: -6),
            sortDate.centerYAnchor.constraint(equalTo: up.centerYAnchor),
            address.centerYAnchor.constraint(equalTo: up.centerYAnchor),
            modeButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            modeButton.centerYAnchor.constraint(equalTo: up.centerYAnchor),
            modeButton.widthAnchor.constraint(equalToConstant: 22),
            topLine.topAnchor.constraint(equalTo: up.bottomAnchor),
            topLine.heightAnchor.constraint(equalToConstant: 1),
            glass.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            glass.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            glass.widthAnchor.constraint(equalToConstant: 14),
            search.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: 5),
            search.leadingAnchor.constraint(equalTo: glass.trailingAnchor, constant: 8),
            search.trailingAnchor.constraint(equalTo: clearButton.leadingAnchor, constant: -4),
            clearButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            clearButton.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            clearButton.widthAnchor.constraint(equalToConstant: 22),
            searchLine.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 5),
            searchLine.heightAnchor.constraint(equalToConstant: 1),
            pinScroll.topAnchor.constraint(equalTo: searchLine.bottomAnchor),
            pinScroll.heightAnchor.constraint(lessThanOrEqualTo: view.heightAnchor, multiplier: 0.4),
            pinLine.topAnchor.constraint(equalTo: pinScroll.bottomAnchor),
            listScroll.topAnchor.constraint(equalTo: pinLine.bottomAnchor),
            listScroll.bottomAnchor.constraint(equalTo: bar.topAnchor),
            gridScroll.topAnchor.constraint(equalTo: pinLine.bottomAnchor),
            gridScroll.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ] + [topLine, searchLine, pinScroll, pinLine, listScroll!, gridScroll!, bar].flatMap(fullWidth))
        // ブックマーク欄の高さは行数ぶん (無ければ 0 で、区切り線も消す)。上限 (ファイラーの 4 割) を超えたら欄の中でスクロール
        pinHeight = pinScroll.heightAnchor.constraint(equalToConstant: 0)
        pinHeight.priority = .defaultHigh
        pinLineHeight = pinLine.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([pinHeight, pinLineHeight])
        applyMode()
        showSort()
        updateButtons()
    }

    private func scrollView(_ doc: NSView) -> NSScrollView {
        let s = NSScrollView()
        s.documentView = doc
        s.hasVerticalScroller = true
        s.drawsBackground = false
        return s
    }

    private func applyMode() {
        listScroll.isHidden = gridMode
        gridScroll.isHidden = !gridMode
        let (symbol, tip) = gridMode ? ("list.bullet", "一覧表示にする") : ("square.grid.2x2", "サムネイル表示にする")
        modeButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        modeButton.toolTip = tip
    }

    // 今の並びの方だけ明るくして矢印を付ける (シェルフの箱の見出しと同じ見た目)
    private func showSort() {
        func title(_ b: NSButton, _ text: String, active: Bool) {
            let arrow = active ? (ascending ? " ↑" : " ↓") : ""
            b.attributedTitle = NSAttributedString(string: text + arrow, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: active ? .semibold : .regular),
                .foregroundColor: active ? mmText : NSColor.white.withAlphaComponent(0.32)])
        }
        title(sortName, "名前", active: byName)
        title(sortDate, "日付", active: !byName)
    }

    // フォルダが先。その中を名前順 (Finder と同じ比較) か追加日順に
    private func sortAll() {
        func key(_ e: Entry) -> FilerSortKey { FilerSortKey(isFolder: e.isFolder, name: e.url.lastPathComponent, added: e.added) }
        all.sort { filerSortsBefore(key($0), key($1), byName: byName, ascending: ascending) }   // 中身は ShelfLogic.swift
    }

    // 今の並びのボタンなら昇順/降順を入れ替え、もう一方なら並びを切り替える (名前は昇順、日付は新しい順から)
    private func setSort(byName name: Bool) {
        (byName, ascending) = toggledSort(byName: byName, ascending: ascending, pressedName: name)
        UserDefaults.standard.set(filerSortString(byName: byName, ascending: ascending), forKey: sortKey)
        showSort()
        let keep = keptSelection()
        sortAll()
        refresh(keep)
    }

    @objc private func sortNameTapped() { setSort(byName: true) }
    @objc private func sortDateTapped() { setSort(byName: false) }

    private func updateButtons() {
        let on = !contentSelection.isEmpty && !busy
        for b in [copyButton, moveButton, trashButton] { b?.isEnabled = on }
        renameButton?.isEnabled = renameTarget != nil && !busy
    }

    private func showAddress() {
        address.stringValue = (current.path as NSString).abbreviatingWithTildeInPath
        address.toolTip = current.path
    }

    // MARK: - 読み込みと移動

    // 今いるフォルダを読み直す。選択は同じものに付け直す (コピー・移動の後も移し先を選んだままにする)。
    // selecting を渡すと、代わりにそれを選ぶ (名前を変えた後)
    func reload(selecting: URL? = nil) {
        let fm = FileManager.default
        // 今いるフォルダが消えていたら (外で消された・ドライブを外した)、ある所まで上がる
        let dir = nearestExistingDir(current)
        current = dir
        var keep = keptSelection()
        if let selecting { keep = (nil, [selecting.path]) }
        pins = FilerBookmarks.paths.map { path -> Entry in
            var isDir: ObjCBool = false
            let alive = fm.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
            return Entry(url: URL(fileURLWithPath: path), isFolder: true, missing: !alive)
        }
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey, .fileSizeKey, .addedToDirectoryDateKey, .creationDateKey]
        let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
        all = urls.filter { $0.lastPathComponent != ".DS_Store" }.map { u -> Entry in
            let v = try? u.resourceValues(forKeys: Set(keys))
            let folder = v?.isDirectory == true && v?.isPackage != true   // .app などは開くもの (中へは入らない)
            let size = folder ? "" : v?.fileSize.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
            return Entry(url: u, isFolder: folder, hidden: v?.isHidden == true, size: size,
                         added: v?.addedToDirectoryDate ?? v?.creationDate ?? .distantPast)
        }
        sortAll()
        let alive = Set(all.map { $0.url })
        thumbs = thumbs.filter { alive.contains($0.key) }
        refresh(keep)
        showAddress()
        UserDefaults.standard.set(current.path, forKey: pathKey)
    }

    private func keptSelection() -> (pin: String?, rows: Set<String>) {
        (pins.indices.contains(pinTable.selectedRow) ? pins[pinTable.selectedRow].url.path : nil,
         Set(contentSelection.map { entries[$0].url.path }))
    }

    // 絞り込みを当てて表示し直し、選択を付け直す
    private func refresh(_ keep: (pin: String?, rows: Set<String>)) {
        let words = splitSearchWords(search.stringValue)
        entries = all.filter { matchesSearch($0.url.lastPathComponent, words) }
        restoring = true
        pinTable.reloadData()
        table.reloadData()
        grid.reloadData()
        pinHeight.constant = pins.isEmpty ? 0 : pinTable.rect(ofRow: pins.count - 1).maxY
        pinLineHeight.constant = pins.isEmpty ? 0 : 1
        if let pin = keep.pin, let i = pins.firstIndex(where: { $0.url.path == pin }) {
            pinTable.selectRowIndexes([i], byExtendingSelection: false)
            selectContent([])
        } else {
            pinTable.deselectAll(nil)
            selectContent(IndexSet(entries.indices.filter { keep.rows.contains(entries[$0].url.path) }))
        }
        restoring = false
        selectionChanged(byUser: false)
    }

    // 中身の欄の選択 (表示している方だけ。もう片方は空にしておき、切り替える時に移す)
    private func selectContent(_ rows: IndexSet) {
        if gridMode {
            table.deselectAll(nil)
            grid.selectionIndexPaths = Set(rows.map { IndexPath(item: $0, section: 0) })
        } else {
            grid.selectionIndexPaths = []
            table.selectRowIndexes(rows, byExtendingSelection: false)
        }
    }

    private func selectionChanged(byUser: Bool) {
        updateButtons()
        onSelect?(byUser)
    }

    func go(_ dir: URL) {
        current = dir.standardizedFileURL
        thumbs = [:]
        search.stringValue = ""
        clearButton.isHidden = true
        restoring = true
        pinTable.deselectAll(nil)
        selectContent([])
        restoring = false
        all = []
        entries = []
        reload()
        table.scrollRowToVisible(0)
        grid.scroll(.zero)
    }

    @objc private func goUp() {
        guard current.path != "/" else { return }
        let from = current
        go(current.deletingLastPathComponent())
        // 出てきたフォルダを選んでおく (どこから来たか分かるように)
        if let i = entries.firstIndex(where: { $0.url.path == from.path }) {
            restoring = true
            selectContent([i])
            restoring = false
            if gridMode { grid.scrollToItems(at: [IndexPath(item: i, section: 0)], scrollPosition: .nearestHorizontalEdge) }
            else { table.scrollRowToVisible(i) }
            selectionChanged(byUser: false)
        }
    }

    @objc private func toggleMode() {
        let sel = contentSelection
        gridMode.toggle()
        UserDefaults.standard.set(gridMode, forKey: modeKey)
        applyMode()
        restoring = true
        selectContent(sel)
        restoring = false
        if let first = sel.first {
            if gridMode { grid.scrollToItems(at: [IndexPath(item: first, section: 0)], scrollPosition: .nearestHorizontalEdge) }
            else { table.scrollRowToVisible(first) }
        }
    }

    @objc private func tableDoubleClicked(_ sender: NSTableView) {
        let row = sender.clickedRow
        let list = sender === pinTable ? pins : entries
        if list.indices.contains(row) { open(list[row]) }
    }

    private func open(_ e: Entry) {
        if e.missing { NSSound.beep(); return }
        if e.isFolder { go(e.url) } else { NSWorkspace.shared.open(e.url) }
    }

    // ☆ / ★: ブックマークに足す・外す。ボタンの identifier にフォルダのパスを持たせている
    @objc private func starTapped(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue else { return }
        FilerBookmarks.toggle(path)
    }

    @objc private func bookmarksChanged() { reload() }

    @objc private func copyTapped() { onTransfer?(false) }
    @objc private func moveTapped() { onTransfer?(true) }
    @objc private func renameTapped() { onRename?() }
    @objc private func trashTapped() { onTrash?() }

    @objc private func clearSearch() {
        search.stringValue = ""
        clearButton.isHidden = true
        refresh(keptSelection())
    }

    // MARK: - 入力欄

    func controlTextDidChange(_ obj: Notification) {
        guard obj.object as? NSTextField === search else { return }
        clearButton.isHidden = search.stringValue.isEmpty
        refresh(keptSelection())
    }

    // アドレスバー: Enter で打ったパスへ。フォルダでなければ元に戻して鳴らす。Enter 以外で編集を終えたら元に戻す
    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField === address else { return }
        let movement = (obj.userInfo?["NSTextMovement"] as? Int).flatMap { NSTextMovement(rawValue: $0) }
        defer { showAddress() }
        guard movement == .return else { return }
        if let dir = resolveAddress(address.stringValue) {   // 中身は ShelfLogic.swift
            go(dir)
        } else {
            NSSound.beep()
        }
        view.window?.makeFirstResponder(contentView)
    }

    // Esc: アドレスバーは打ちかけを捨てる、絞り込み欄は文字があれば消す (どちらも窓は隠さない)。絞り込み欄の Enter は一覧へ
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if control === search {
            if sel == #selector(NSResponder.cancelOperation(_:)) {
                if search.stringValue.isEmpty { view.window?.makeFirstResponder(contentView) } else { clearSearch() }
                return true
            }
            if sel == #selector(NSResponder.insertNewline(_:)) {
                view.window?.makeFirstResponder(contentView)
                return true
            }
            return false
        }
        guard sel == #selector(NSResponder.cancelOperation(_:)) else { return false }
        showAddress()
        view.window?.makeFirstResponder(contentView)
        return true
    }

    // MARK: - 行・セルの中身

    private func styleStar(_ b: NSButton, _ e: Entry) {
        b.isHidden = !e.isFolder
        guard e.isFolder else { return }
        let path = e.url.standardizedFileURL.path
        let starred = FilerBookmarks.paths.contains(path)
        b.identifier = NSUserInterfaceItemIdentifier(path)
        b.target = self
        b.action = #selector(starTapped(_:))
        b.image = NSImage(systemSymbolName: starred ? "star.fill" : "star",
                          accessibilityDescription: starred ? "ブックマークから外す" : "ブックマークする")?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
        b.contentTintColor = starred ? .systemYellow : NSColor.white.withAlphaComponent(0.3)
        b.toolTip = starred ? "ブックマークから外す" : "ブックマークする (左右とも一覧の上に出す)"
    }

    // フォルダは表示名 (「ダウンロード」など)。ファイルは拡張子を隠す設定でも実際の名前のまま出す
    private func title(_ e: Entry) -> String {
        e.isFolder ? FileManager.default.displayName(atPath: e.url.path) : e.url.lastPathComponent
    }

    private func dim(_ e: Entry) -> CGFloat { e.missing ? 0.4 : e.hidden ? 0.5 : 1 }

    // MARK: - NSTableView (ブックマーク欄と一覧表示)

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === pinTable ? pins.count : entries.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let pinned = tableView === pinTable
        let e = pinned ? pins[row] : entries[row]
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? FilerCell ?? {
            let c = FilerCell()
            c.identifier = id
            return c
        }()
        cell.textField?.stringValue = title(e)
        cell.textField?.textColor = NSColor.white.withAlphaComponent(0.85 * dim(e))
        // ブックマーク欄は名前だけでは場所が分からないので、ホバーでフルパスを出す
        cell.textField?.toolTip = pinned ? e.url.path : e.url.lastPathComponent
        cell.imageView?.image = e.missing ? NSWorkspace.shared.icon(for: .folder) : NSWorkspace.shared.icon(forFile: e.url.path)
        cell.imageView?.alphaValue = dim(e)
        cell.size.stringValue = e.size
        styleStar(cell.star, e)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !restoring else { return }
        // ブックマーク欄と中身の欄のどちらかでだけ選べる。片方で選んだら、もう片方の選択は外す
        if let t = notification.object as? NSTableView, !t.selectedRowIndexes.isEmpty {
            restoring = true
            if t === pinTable { selectContent([]) } else { pinTable.deselectAll(nil) }
            restoring = false
        }
        selectionChanged(byUser: true)
    }

    // MARK: - NSCollectionView (サムネイル表示)

    func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }

    func collectionView(_ cv: NSCollectionView, itemForRepresentedObjectAt ip: IndexPath) -> NSCollectionViewItem {
        let item = cv.makeItem(withIdentifier: FilerGridItem.id, for: ip) as! FilerGridItem
        let e = entries[ip.item]
        item.url = e.url
        item.label.stringValue = title(e)
        item.label.textColor = NSColor.white.withAlphaComponent(0.85 * dim(e))
        item.view.toolTip = e.url.lastPathComponent
        item.thumb.alphaValue = dim(e)
        styleStar(item.star, e)
        if e.isFolder {
            item.thumb.image = NSWorkspace.shared.icon(forFile: e.url.path)
        } else if let img = thumbs[e.url] {
            item.thumb.image = img
        } else {
            item.thumb.image = NSWorkspace.shared.icon(forFile: e.url.path)
            let req = QLThumbnailGenerator.Request(fileAt: e.url, size: CGSize(width: 56, height: 56),
                                                   scale: view.window?.backingScaleFactor ?? 2, representationTypes: .all)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { rep, _ in
                guard let img = rep?.nsImage else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.thumbs[e.url] = img
                    if item.url == e.url { item.thumb.image = img }   // 再利用されたセルには描かない
                }
            }
        }
        return item
    }

    // 横に並ぶ数は「最小幅 (FilerGridItem.minWidth) が入るだけ」で決め、余りは間ではなくセル幅に配る
    // (固定幅だと余りが全部セルの間に回り、列が広いとスカスカになる)
    func collectionView(_ cv: NSCollectionView, layout: NSCollectionViewLayout, sizeForItemAt ip: IndexPath) -> NSSize {
        let gap = FilerGridItem.gap, avail = cv.bounds.width - 12   // 左右の sectionInset
        let n = max(1, floor((avail + gap) / (FilerGridItem.minWidth + gap)))
        return NSSize(width: floor((avail - gap * (n - 1)) / n), height: FilerGridItem.height)
    }

    func collectionView(_ cv: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard !restoring else { return }
        restoring = true
        pinTable.deselectAll(nil)
        restoring = false
        selectionChanged(byUser: true)
    }

    func collectionView(_ cv: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        guard !restoring else { return }
        selectionChanged(byUser: true)
    }
}

// 一覧の 1 行: アイコン・名前・サイズ (ファイルの時)・右端の ☆ (フォルダの時)
final class FilerCell: NSTableCellView {
    let star = NSButton()
    let size = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        let icon = NSImageView()
        let text = NSTextField(labelWithString: "")
        text.font = .systemFont(ofSize: 12)
        text.lineBreakMode = .byTruncatingMiddle
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        size.font = .systemFont(ofSize: 11)
        size.textColor = NSColor.white.withAlphaComponent(0.45)
        size.alignment = .right
        size.setContentCompressionResistancePriority(.required, for: .horizontal)
        size.setContentHuggingPriority(.required, for: .horizontal)
        star.isBordered = false
        star.imagePosition = .imageOnly
        for v in [icon, text, size, star] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
            text.trailingAnchor.constraint(equalTo: size.leadingAnchor, constant: -6),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            size.trailingAnchor.constraint(equalTo: star.leadingAnchor, constant: -4),
            size.centerYAnchor.constraint(equalTo: centerYAnchor),
            star.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            star.centerYAnchor.constraint(equalTo: centerYAnchor),
            star.widthAnchor.constraint(equalToConstant: 14),
            star.heightAnchor.constraint(equalToConstant: 14),
        ])
        imageView = icon
        textField = text
    }

    required init?(coder: NSCoder) { fatalError() }
}

// サムネイル表示。ダブルクリックで開く
final class FilerGrid: NSCollectionView {
    var onOpen: ((Int) -> Void)?
    // 列の幅が変わったら並べ直す (横に入る数が変わる)
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed { collectionViewLayout?.invalidateLayout() }
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let ip = indexPathForItem(at: convert(event.locationInWindow, from: nil)) {
            onOpen?(ip.item)
            return
        }
        super.mouseDown(with: event)
    }
}

// サムネイル表示の 1 つ: サムネイル・名前 (2 行まで)・右上の ☆ (フォルダの時)
final class FilerGridItem: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("FilerGridItem")
    static let minWidth: CGFloat = 70   // 名前が 2 行で 5〜6 文字ずつ入る幅
    static let height: CGFloat = 96
    static let gap: CGFloat = 2
    let thumb = NSImageView()
    let label = NSTextField(wrappingLabelWithString: "")
    let star = NSButton()
    var url: URL?

    override func loadView() {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.cornerRadius = 6
        thumb.imageScaling = .scaleProportionallyUpOrDown
        label.font = .systemFont(ofSize: 11)
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byCharWrapping
        label.cell?.truncatesLastVisibleLine = true
        star.isBordered = false
        star.imagePosition = .imageOnly
        for s in [thumb, label, star] as [NSView] {
            s.translatesAutoresizingMaskIntoConstraints = false
            v.addSubview(s)
        }
        NSLayoutConstraint.activate([
            thumb.topAnchor.constraint(equalTo: v.topAnchor, constant: 4),
            thumb.centerXAnchor.constraint(equalTo: v.centerXAnchor),
            thumb.widthAnchor.constraint(equalToConstant: 56),
            thumb.heightAnchor.constraint(equalToConstant: 56),
            label.topAnchor.constraint(equalTo: thumb.bottomAnchor, constant: 2),
            label.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -2),
            star.topAnchor.constraint(equalTo: v.topAnchor, constant: 2),
            star.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -2),
            star.widthAnchor.constraint(equalToConstant: 14),
            star.heightAnchor.constraint(equalToConstant: 14),
        ])
        view = v
    }

    override var isSelected: Bool {
        didSet { view.layer?.backgroundColor = isSelected ? mmAccent.withAlphaComponent(0.45).cgColor : nil }
    }
}

// 小さい角丸ボタン (Mac 標準の見た目)
func smallButton(_ title: String, _ target: AnyObject, _ action: Selector) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    b.bezelStyle = .rounded
    b.controlSize = .small
    b.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
    return b
}

// 列の一番下の操作欄 (ファイラーとシェルフ)。上の行に移し先の説明 (左寄せ・右寄せ)、下の行にボタン (左端・真ん中・右端のまとまり)
// ボタンは縮めないので、全部が入る幅より列を狭くはできない
func actionBar(left: NSTextField?, right: NSTextField?, leading: [NSView], center: [NSView], trailing: [NSView]) -> NSView {
    let bar = NSView()
    let line = NSBox()
    line.boxType = .custom
    line.borderWidth = 0
    line.fillColor = NSColor.white.withAlphaComponent(0.1)
    let stack = NSStackView()
    stack.orientation = .horizontal
    stack.spacing = 6
    stack.setViews(leading, in: .leading)
    stack.setViews(center, in: .center)
    stack.setViews(trailing, in: .trailing)
    let labels = [left, right].compactMap { $0 }
    for l in labels {
        l.font = .systemFont(ofSize: 11)
        l.textColor = mmText
        l.lineBreakMode = .byTruncatingMiddle
        l.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    for v in [line, stack] + labels as [NSView] {
        v.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(v)
    }
    var cs = [
        line.topAnchor.constraint(equalTo: bar.topAnchor),
        line.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
        line.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
        line.heightAnchor.constraint(equalToConstant: 1),
        stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
        stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
        stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -8),
    ]
    for l in labels {
        cs += [l.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 6),
               l.bottomAnchor.constraint(equalTo: stack.topAnchor, constant: -4)]
    }
    if let left {
        cs += [left.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 10),
               left.trailingAnchor.constraint(lessThanOrEqualTo: (right?.leadingAnchor ?? bar.trailingAnchor), constant: -10)]
    }
    if let right {
        cs += [right.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
               right.leadingAnchor.constraint(greaterThanOrEqualTo: bar.leadingAnchor, constant: 10)]
    }
    if left != nil && right != nil {
        cs.append(left!.widthAnchor.constraint(equalTo: right!.widthAnchor))   // 詰まる時は両方を同じだけ詰める
        cs.last!.priority = .defaultLow
    }
    NSLayoutConstraint.activate(cs)
    return bar
}
