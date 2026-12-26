// DragTray: コピーしたファイルを、送り先のすぐ横からつかんで渡す小さな窓。英数+D でカーソルの横に出る。
// 遠くまでドラッグすると、途中で通るアプリ (特に Parallels の Windows アプリ) が反応して固まり、どこに落ちたか
// 分からなくなることがある。Finder などで ⌘C しておき、送り先を前に出してからこの窓を出せば、ドラッグは短くて済む。
//
// - 出すのは、英数+D を押した時にクリップボードにあるファイルとフォルダ。クリップボードは読むだけで書き換えない
// - コピー・移動・削除はここでは一切しない (落とした先のアプリがする。ショートカットだけは、エイリアスを一時フォルダに作って、それをコピーさせる。Finder なら Finder のいつもの動きで、進み具合・同名の確認・
//   ⌘Z も Finder のもの)。送り先が落ちても、元のファイルもクリップボードも残る
// - 英数+D (⌃⌥⌘F20): 押すたびにカーソルの横に出す・隠す。外へ出したら隠す (取り消した・受け付けられなかった時は、やり直せるように出したまま)。
//   窓の外をクリックした時・ほかのアプリに切り替えた時も隠す
// - 下の「コピー」「移動」「ショートカット」のどれをつかんだかで、全部をそのとおりに出す。送り先にはその 1 つだけを許し、⌘ や ⌥ を押しても変わらない
//   (Finder から直接だと、同じディスクなら移動・違えばコピーで、落とすまで分かりにくい)
// - 行をつかむとその 1 つ、見出しをつかむと全部 (左でつかむとコピー、右でつかむと移動)。行の × は、今出ている一覧から外すだけ
//   (ファイルもクリップボードもそのまま)。Esc はカーソルが窓の上にある時だけ隠す
// - 窓はキー入力もアプリの切り替えも奪わない (送り先のアプリを前に出したまま使う)

import AppKit
import Carbon.HIToolbox

let trayWidth: CGFloat = 240
let headerHeight: CGFloat = 30
let rowHeight: CGFloat = 30
let emptyHeight: CGFloat = 40    // ファイルが無い時の知らせ
let footerHeight: CGFloat = 52   // 「コピー」「移動」「ショートカット」の段
let maxRows = 8   // これを超えたら窓の中でスクロール

let trayBack = NSColor(srgbRed: 0x11 / 255.0, green: 0x1a / 255.0, blue: 0x28 / 255.0, alpha: 0.97)   // DownloadsShelf と同じ紺
let trayHeader = NSColor(srgbRed: 0x1e / 255.0, green: 0x32 / 255.0, blue: 0x5c / 255.0, alpha: 1)

final class TrayPanel: NSPanel {
    // 前のアプリからキー入力を奪わない
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// つかむと urls を持ち出す所 (見出し・行・下の 3 つ)
final class DragHandle: NSView {
    var urls: [URL] = []
    var fixed: NSDragOperation?   // 下の 3 つは、どちらのボタンでつかんでもこれだけ
    weak var owner: TrayDelegate?
    private var down: NSPoint?

    // 前に出ていない窓なので、最初のクリックから受ける
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let v = super.hitTest(point)
        return v is NSButton ? v : (v == nil ? nil : self)   // 上に載せた字や絵でもつかめるように
    }
    override func mouseDown(with event: NSEvent) { down = event.locationInWindow }
    override func mouseUp(with event: NSEvent) { down = nil }
    override func mouseDragged(with event: NSEvent) { dragged(event, right: false) }
    override func rightMouseDown(with event: NSEvent) { down = event.locationInWindow }
    override func rightMouseUp(with event: NSEvent) { down = nil }
    override func rightMouseDragged(with event: NSEvent) { dragged(event, right: true) }
    private func dragged(_ event: NSEvent, right: Bool) {
        guard let start = down, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 3 else { return }
        down = nil
        owner?.beginDrag(urls, from: self, event: event, mask: mask(right: right))
    }
    func mask(right: Bool) -> NSDragOperation { fixed ?? trayDragMask(rightButton: right) }
}

// 行の右の ×
final class RemoveButton: NSButton {
    var url: URL?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// 窓全体
final class TrayView: NSView {
    weak var owner: TrayDelegate?

    init(owner: TrayDelegate) {
        self.owner = owner
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = trayBack.cgColor
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { owner?.setEscape(true) }
    override func mouseExited(with event: NSEvent) { owner?.setEscape(false) }
}

final class TrayDelegate: NSObject, NSApplicationDelegate, NSDraggingSource {
    var items: [URL] = []
    var panel: TrayPanel!
    var view: TrayView!
    var dragging = false           // この窓から持ち出している間
    var shownAt: TimeInterval = 0  // 出した時刻 (起動からの秒)
    private var monitor: Any?
    var dragMask: NSDragOperation = .copy   // 今持ち出している物に許す操作
    private var hotKey: EventHotKeyRef?
    private var escKey: EventHotKeyRef?

    func applicationDidFinishLaunching(_ note: Notification) {
        build()
        registerHotKeys()
        // ほかのアプリへ届くクリックを横で見る (この窓の上のクリックは届かない)。キーと違い、マウスだけなら許可は要らない
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.clickedOutside() }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(switchedApp), name: NSWorkspace.didActivateApplicationNotification, object: nil)
    }

    func build() {
        panel = TrayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.appearance = NSAppearance(named: .darkAqua)
        view = TrayView(owner: self)
        panel.contentView = view
        rebuild()
    }

    // MARK: - 出し入れ

    func pressed() {
        guard !dragging else { return }   // ここから持ち出している最中は、つかんでいる行を作り直さない
        if panel.isVisible { hide() } else { show(.general) }
    }

    func show(_ pb: NSPasteboard) {
        items = trayPruned(pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
        rebuild()
        let cursor = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(cursor, $0.frame, false) } ?? NSScreen.main
        panel.setFrameOrigin(trayOrigin(cursor: cursor, size: panel.frame.size, screen: screen?.visibleFrame ?? .zero))
        panel.orderFrontRegardless()
        shownAt = ProcessInfo.processInfo.systemUptime
    }

    // この窓は前に出ない (キー入力を奪わない) ので、「フォーカスが外れた」は外のクリックとアプリの切り替えで見る
    func clickedOutside() {
        if panel.isVisible, !dragging { hide() }   // 持ち出している間は、送り先が前に出てもやり直せるように残す
    }
    @objc func switchedApp() {
        // 送り先を前に出してすぐ英数+D を押すと、切り替えの知らせが窓を出した後に届くことがある。それでは隠さない
        if ProcessInfo.processInfo.systemUptime - shownAt > 0.5 { clickedOutside() }
    }

    func hide() {
        setEscape(false)
        panel.orderOut(nil)
    }

    // MARK: - 中身

    // 行の ×。今出ている一覧から外すだけ。無くなったら隠す
    @objc func removeTapped(_ sender: RemoveButton) {
        items.removeAll { $0 == sender.url }
        if items.isEmpty { hide() } else { rebuild() }
    }

    // 中身に合わせて作り直す。窓の上の端は動かさない
    func rebuild() {
        view.subviews.forEach { $0.removeFromSuperview() }
        let rows = CGFloat(min(items.count, maxRows)) * rowHeight
        let body = rows + footerHeight
        let height = items.isEmpty ? emptyHeight : headerHeight + body
        panel.setFrame(NSRect(x: panel.frame.minX, y: panel.frame.maxY - height, width: trayWidth, height: height), display: true)

        if items.isEmpty {
            let l = text("コピーしたファイルはありません", NSRect(x: 10, y: (height - 16) / 2, width: trayWidth - 20, height: 16))
            l.alignment = .center
            view.addSubview(l)
            return
        }
        let header = DragHandle(frame: NSRect(x: 0, y: body, width: trayWidth, height: headerHeight))
        header.owner = self
        header.urls = items
        header.wantsLayer = true
        header.layer?.backgroundColor = trayHeader.cgColor
        header.addSubview(text(trayTitle(items.count), NSRect(x: 10, y: 7, width: trayWidth - 20, height: 16), bold: true))
        view.addSubview(header)

        let list = NSView(frame: NSRect(x: 0, y: 0, width: trayWidth, height: CGFloat(items.count) * rowHeight))
        for (i, url) in items.enumerated() {
            let row = DragHandle(frame: NSRect(x: 0, y: list.frame.height - CGFloat(i + 1) * rowHeight, width: trayWidth, height: rowHeight))
            row.owner = self
            row.urls = [url]
            row.toolTip = url.path
            let icon = NSImageView(frame: NSRect(x: 10, y: 6, width: 18, height: 18))
            icon.image = NSWorkspace.shared.icon(forFile: url.path)
            row.addSubview(icon)
            row.addSubview(text(FileManager.default.displayName(atPath: url.path), NSRect(x: 36, y: 7, width: trayWidth - 70, height: 16)))
            let remove = RemoveButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "外す")!, target: self, action: #selector(removeTapped))
            remove.url = url
            remove.isBordered = false
            remove.contentTintColor = NSColor.white.withAlphaComponent(0.6)
            remove.toolTip = "一覧から外す (ファイルは消えない)"
            remove.frame = NSRect(x: trayWidth - 32, y: 0, width: 28, height: rowHeight)
            row.addSubview(remove)
            list.addSubview(row)
        }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: footerHeight, width: trayWidth, height: rows))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = items.count > maxRows
        scroll.documentView = list
        list.scroll(NSPoint(x: 0, y: list.frame.height))   // 上から見せる
        view.addSubview(scroll)

        let gap: CGFloat = 5, width = (trayWidth - gap * 4) / 3
        let zones: [(String, String, NSDragOperation)] = [("コピー", "doc.on.doc", .copy), ("移動", "arrow.right", .move), ("ショートカット", "arrow.up.right", .link)]
        for (i, (name, symbol, operation)) in zones.enumerated() {
            let zone = DragHandle(frame: NSRect(x: gap + CGFloat(i) * (width + gap), y: gap, width: width, height: footerHeight - gap * 2))
            zone.owner = self
            zone.urls = items
            zone.fixed = operation
            zone.wantsLayer = true
            zone.layer?.backgroundColor = trayHeader.cgColor
            zone.layer?.cornerRadius = 5
            let icon = NSImageView(frame: NSRect(x: 0, y: 19, width: width, height: 18))
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)
            icon.contentTintColor = NSColor.white.withAlphaComponent(0.85)
            zone.addSubview(icon)
            let label = text(name, NSRect(x: 0, y: 4, width: width, height: 14))
            label.font = .systemFont(ofSize: 9.5)
            label.alignment = .center
            label.lineBreakMode = .byClipping
            zone.addSubview(label)
            view.addSubview(zone)
        }
    }

    private func text(_ s: String, _ frame: NSRect, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.frame = frame
        l.font = .systemFont(ofSize: 12, weight: bold ? .semibold : .regular)
        l.textColor = NSColor.white.withAlphaComponent(0.85)
        l.lineBreakMode = .byTruncatingMiddle
        return l
    }

    // MARK: - 持ち出し

    func beginDrag(_ urls: [URL], from handle: DragHandle, event: NSEvent, mask: NSDragOperation) {
        let alive = trayPruned(urls)
        guard !alive.isEmpty else { hide(); return }   // 出している間に元の場所から無くなった
        guard let (files, allowed) = try? trayPayload(alive, mask, dir: FileManager.default.temporaryDirectory) else { NSSound.beep(); return }   // エイリアスを作れない
        let p = handle.convert(event.locationInWindow, from: nil)
        let dragItems = files.enumerated().map { i, url -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            let shift = CGFloat(min(i, 4)) * 4   // 何個かあると分かるように少しずつずらす
            item.setDraggingFrame(NSRect(x: p.x - 16 + shift, y: p.y - 16 - shift, width: 32, height: 32),
                                  contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }
        dragging = true
        dragMask = allowed
        setEscape(false)   // ドラッグ中の Esc は、ドラッグの取り消しに使う
        let session = handle.beginDraggingSession(with: dragItems, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    // 外へはコピーか移動のどちらか 1 つだけ。ゴミ箱 (.delete) へは渡さず、自分の窓の中では何も起きない
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? dragMask : []
    }
    // ⌘・⌥ でコピーと移動が入れ替わらないように
    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragging = false
        if operation != [] { hide() }
    }

    // MARK: - キー

    // Carbon ホットキーは Parallels (コヒーレンス) が前面でも発火する
    private func registerHotKeys() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            MainActor.assumeIsolated {
                let me = NSApp.delegate as? TrayDelegate
                if id.id == 1 { me?.pressed() } else { me?.hide() }
            }
            return noErr
        }, 1, &spec, nil, nil)
        hotKey = register(kVK_F20, controlKey | optionKey | cmdKey, id: 1)
    }

    private func register(_ key: Int, _ mods: Int, id: UInt32) -> EventHotKeyRef? {
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(key), UInt32(mods), EventHotKeyID(signature: OSType(0x5A52_4454), id: id),   // 'ZRDT'
                            GetApplicationEventTarget(), 0, &ref)
        return ref
    }

    // Esc は、カーソルが窓の上にある間だけ借りる (出している間ずっとだと、他のアプリの Esc が効かなくなる)
    func setEscape(_ on: Bool) {
        if on, escKey == nil, panel.isVisible, !dragging {
            escKey = register(kVK_Escape, 0, id: 2)
        } else if !on, let ref = escKey {
            UnregisterEventHotKey(ref)
            escKey = nil
        }
    }
}
