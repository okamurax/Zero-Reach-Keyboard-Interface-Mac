// DragTray (drag-tray/) の検査。判断 (TrayLogic.swift) と、窓の動き (検査用のクリップボード・画面には出さない)。
// 本物のマウスでのドラッグ、ホットキー、Finder や Parallels との受け渡しは試せない。本物のクリップボードには触らない。
// ビルド: swiftc -O -parse-as-library drag-tray/TrayLogic.swift drag-tray/DragTray.swift downloads-shelf/TransferFiles.swift tests/ds_testkit.swift tests/drag_tray_test.swift

import AppKit

func u(_ path: String) -> URL { URL(fileURLWithPath: path) }

@main
enum DragTrayTest {
    static func main() {
        _ = NSApplication.shared
        let dir = u(NSTemporaryDirectory()).appendingPathComponent("tray-\(getpid())")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        logic(dir)
        window(dir)
        try? FileManager.default.removeItem(at: dir)
        finish("drag_tray")
    }

    static func logic(_ dir: URL) {
        test("無くなった物を外す", .table, "ファイル・フォルダ・切れたリンクは残し、無い物と親ごと無い物だけ外す") {
            let file = dir.appendingPathComponent("f"), sub = dir.appendingPathComponent("d"), link = dir.appendingPathComponent("l")
            FileManager.default.createFile(atPath: file.path, contents: nil)
            try! FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            symlink("/no/such", link.path)
            let gone = [dir.appendingPathComponent("no"), dir.appendingPathComponent("no/x"), file.appendingPathComponent("x")]
            expectEqual(trayPruned([file] + gone + [sub, link]), [file, sub, link])
        }
        test("無くなった物を外す", .error, "調べられないだけ (フォルダを開く許可が無い) なら残す") {
            let locked = dir.appendingPathComponent("locked"), inner = locked.appendingPathComponent("x")
            try! FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: inner.path, contents: nil)
            chmod(locked.path, 0)
            defer { chmod(locked.path, 0o755) }
            expectEqual(trayPruned([inner]), [inner])
        }
        test("渡す物", .table, "コピーと移動は元のファイルをそのまま渡す。ショートカットは、元を指すエイリアスを作ってコピーで渡し、元は変えない") {
            let base = dir.appendingPathComponent("alias"), tmp = dir.appendingPathComponent("tmp")
            let files = ["a/同じ名前.txt", "b/同じ名前.txt"].map { base.appendingPathComponent($0) }, folder = base.appendingPathComponent("a")
            for f in files {
                try! FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
                try! Data(f.path.utf8).write(to: f)
            }
            for op in [NSDragOperation.copy, .move] {
                let (urls, allowed) = try! trayPayload(files, op, dir: tmp)
                expectEqual(urls, files)
                expectEqual(allowed.rawValue, op.rawValue)
            }
            expectEqual(FileManager.default.fileExists(atPath: tmp.path), false)
            let (urls, allowed) = try! trayPayload(files + [folder], .link, dir: tmp)
            expectEqual(allowed.rawValue, NSDragOperation.copy.rawValue)
            expectEqual(urls.map(\.lastPathComponent), ["同じ名前.txtのエイリアス", "同じ名前.txtのエイリアス", "aのエイリアス"])
            // Finder がするように、元と同じフォルダへ写してから開く
            for (alias, target) in zip(urls, files + [folder]) {
                let copied = target.deletingLastPathComponent().appendingPathComponent(alias.lastPathComponent)
                try! FileManager.default.copyItem(at: alias, to: copied)
                expectEqual(try! copied.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile, true)
                expectEqual(try! URL(resolvingAliasFileAt: copied).resolvingSymlinksInPath().path, target.resolvingSymlinksInPath().path)
            }
            for f in files { expectEqual(try? String(contentsOf: f, encoding: .utf8), f.path) }
        }
        test("渡す物", .error, "元のファイルが無くてエイリアスを作れない時は、失敗として返す") {
            expect((try? trayPayload([dir.appendingPathComponent("no")], .link, dir: dir)) == nil, "作れたことにしない")
        }
        test("出す場所", .bv, "右下に出し、はみ出す時だけ左・上へ回す。ちょうど収まる時は回さない") {
            let screen = CGRect(x: 0, y: 50, width: 1000, height: 800), size = CGSize(width: 240, height: 100)
            expectEqual(trayOrigin(cursor: CGPoint(x: 500, y: 500), size: size, screen: screen), CGPoint(x: 514, y: 386))
            expectEqual(trayOrigin(cursor: CGPoint(x: 746, y: 500), size: size, screen: screen).x, 760)          // 右端ちょうど
            expectEqual(trayOrigin(cursor: CGPoint(x: 747, y: 500), size: size, screen: screen).x, 747 - 14 - 240)
            expectEqual(trayOrigin(cursor: CGPoint(x: 500, y: 164), size: size, screen: screen).y, 50)           // 下端ちょうど
            expectEqual(trayOrigin(cursor: CGPoint(x: 500, y: 163), size: size, screen: screen).y, 177)
        }
        test("出す場所", .property, "どこで押しても画面の中に収まり、カーソルに重ならない (原点が負の画面も)") {
            for screen in [CGRect(x: 0, y: 0, width: 1512, height: 950), CGRect(x: -1920, y: -300, width: 1920, height: 1080)] {
                for size in [CGSize(width: 240, height: 40), CGSize(width: 240, height: 270)] {
                    for x in stride(from: screen.minX, through: screen.maxX, by: 31) {
                        for y in stride(from: screen.minY, through: screen.maxY, by: 29) {
                            let f = CGRect(origin: trayOrigin(cursor: CGPoint(x: x, y: y), size: size, screen: screen), size: size)
                            expect(screen.contains(f) && !f.contains(CGPoint(x: x, y: y)), "\(x),\(y) → \(f)")
                        }
                    }
                }
            }
        }
    }

    static func window(_ dir: URL) {
        let tray = TrayDelegate()
        tray.build()
        tray.panel.alphaValue = 0   // 検査中に画面へ出さない
        tray.panel.ignoresMouseEvents = true
        let files = (1...10).map { dir.appendingPathComponent("物 \($0).txt") }
        for f in files { try! Data(f.lastPathComponent.utf8).write(to: f) }
        func handles(_ v: NSView) -> [DragHandle] { v.subviews.flatMap { ($0 as? DragHandle).map { [$0] } ?? handles($0) } }
        func buttons(_ v: NSView) -> [RemoveButton] { v.subviews.flatMap { ($0 as? RemoveButton).map { [$0] } ?? buttons($0) } }
        func labels(_ v: NSView) -> [String] { v.subviews.flatMap { ($0 as? NSTextField).map { [$0.stringValue] } ?? labels($0) } }
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        func show(_ objects: [NSPasteboardWriting]) { pb.clearContents(); pb.writeObjects(objects); tray.show(pb) }
        func show(_ urls: ArraySlice<URL>) { show(urls.map { $0 as NSURL }) }

        test("一覧", .state, "クリップボードのファイルが順に全部出て、見出しと下の 3 つは全部・行は 1 つずつ持ち出す。クリップボードは変えない") {
            show(files[0..<3])
            let count = pb.changeCount
            expectEqual(tray.panel.isVisible, true)
            expectEqual(tray.items.map(\.path), files[0..<3].map(\.path))
            expectEqual(handles(tray.view).map { $0.urls.map(\.path) }, [files[0..<3].map(\.path)] + files[0..<3].map { [$0.path] } + Array(repeating: files[0..<3].map(\.path), count: 3))
            expectEqual(pb.changeCount, count)
        }
        test("一覧", .ep, "ファイルが無い (文字・ウェブの URL・空) なら、前の一覧を残さず、無いことだけを知らせる") {
            for objects in [["text" as NSString], [NSURL(string: "https://example.com/a.pdf")!], []] as [[NSPasteboardWriting]] {
                show(files[0..<1])
                show(objects)
                expectEqual(tray.items, [])
                expectEqual(labels(tray.view), ["コピーしたファイルはありません"])
                expectEqual(handles(tray.view).count, 0)
                expectEqual(tray.panel.frame.height, emptyHeight)
            }
        }
        test("一覧", .ep, "Finder が載せる「番号で指す」書き方のファイルも、いつもの場所で出る") {
            let item = NSPasteboardItem()
            item.setString((files[0] as NSURL).fileReferenceURL()!.absoluteString, forType: .fileURL)
            show([item])
            expectEqual(tray.items.map { $0.resolvingSymlinksInPath().path }, [files[0].resolvingSymlinksInPath().path])
        }
        test("一覧", .state, "コピーした後で無くなった物は、次に出す時に出ない") {
            let moved = dir.appendingPathComponent("moved.txt")
            show(files[0..<2])
            try! FileManager.default.moveItem(at: files[0], to: moved)
            tray.hide()
            tray.show(pb)
            expectEqual(tray.items.map(\.path), [files[1].path])
            try! FileManager.default.moveItem(at: moved, to: files[0])
        }
        test("窓の大きさ", .bv, "8 個までは伸び、9 個からは伸びない (全部の行はある)") {
            for (n, rows) in [(1, 1), (8, 8), (9, 8)] {
                show(files[0..<n])
                expectEqual(tray.panel.frame.height, headerHeight + CGFloat(rows) * rowHeight + footerHeight, "\(n)")
                expectEqual(handles(tray.view).count, 1 + n + 3, "\(n)")
            }
        }
        test("持ち出す", .table, "下の 3 つは左からコピー・移動・ショートカット。どちらのボタンでつかんでも同じ。見出しと行は左がコピー・右が移動") {
            show(files[0..<2])
            let all = handles(tray.view)
            expectEqual(Array(labels(tray.view).suffix(3)), ["コピー", "移動", "ショートカット"])
            for (h, want) in zip(all.suffix(3), [NSDragOperation.copy, .move, .link]) {
                expectEqual([h.mask(right: false).rawValue, h.mask(right: true).rawValue], [want.rawValue, want.rawValue])
            }
            for h in all.dropLast(3) {
                expectEqual([h.mask(right: false).rawValue, h.mask(right: true).rawValue], [NSDragOperation.copy.rawValue, NSDragOperation.move.rawValue])
            }
        }
        test("持ち出す", .table, "送り先へは決めた 1 つだけを許す。自分の中へは渡さず、修飾キーでも変わらない") {
            let s = NSDraggingSession()
            for want in [NSDragOperation.copy, .move] {
                tray.dragMask = want
                expectEqual(tray.draggingSession(s, sourceOperationMaskFor: .outsideApplication).rawValue, want.rawValue)
                expectEqual(tray.draggingSession(s, sourceOperationMaskFor: .withinApplication).rawValue, 0)
            }
            expectEqual(tray.ignoreModifierKeys(for: s), true)
        }
        test("外へ出した後", .table, "渡せたら隠れる。取り消し・拒否は出たまま。どちらも元のファイルとクリップボードはそのままで、また出せる") {
            for (op, visible) in [(NSDragOperation.copy, false), (.move, false), ([], true)] {
                show(files[0..<2])
                let count = pb.changeCount
                tray.draggingSession(NSDraggingSession(), endedAt: .zero, operation: op)
                expectEqual(tray.panel.isVisible, visible, "\(op.rawValue)")
                expectEqual(pb.changeCount, count)
                expect(FileManager.default.fileExists(atPath: files[0].path), "元のファイルは消さない")
                tray.show(pb)
                expectEqual(tray.items.count, 2)
            }
        }
        test("行の ×", .state, "押した行だけが外れ、最後の 1 つを外すと隠れる。元のファイルもクリップボードもそのまま") {
            show(files[0..<3])
            let count = pb.changeCount
            buttons(tray.view)[1].performClick(nil)
            expectEqual(tray.items.map(\.path), [files[0].path, files[2].path])
            expectEqual(tray.panel.isVisible, true)
            buttons(tray.view)[0].performClick(nil)
            buttons(tray.view)[0].performClick(nil)
            expectEqual(tray.items, [])
            expectEqual(tray.panel.isVisible, false)
            expectEqual(pb.changeCount, count)
            for f in files { expectEqual(try? String(contentsOf: f, encoding: .utf8), f.lastPathComponent) }
        }
        test("英数+D", .state, "出ている時に押すと隠れる") {
            show(files[0..<1])
            tray.pressed()
            expectEqual(tray.panel.isVisible, false)
        }
        test("フォーカスが外れた時", .table, "外のクリックとアプリの切り替えで隠れる。出した直後 (0.5 秒以内) に届いた切り替えと、持ち出している間は隠れない") {
            let cases: [(String, Bool, Double, Bool, Bool)] = [   // 切り替えか, 出してからの秒, 持ち出し中, 隠れるか
                ("クリック", false, 0, false, true), ("クリック・持ち出し中", false, 5, true, false),
                ("切り替え", true, 0.6, false, true), ("直後の切り替え", true, 0.3, false, false), ("切り替え・持ち出し中", true, 5, true, false),
            ]
            for (name, switching, age, dragging, hidden) in cases {
                show(files[0..<1])
                tray.shownAt -= age
                tray.dragging = dragging
                if switching { tray.switchedApp() } else { tray.clickedOutside() }
                expectEqual(tray.panel.isVisible, !hidden, name)
                tray.dragging = false
            }
            tray.hide()
        }
        test("前のアプリ", .state, "窓はキー入力を奪わない") {
            expectEqual(tray.panel.canBecomeKey, false)
            expectEqual(tray.panel.styleMask.contains(.nonactivatingPanel), true)
        }
    }
}
