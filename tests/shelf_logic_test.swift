// DownloadsShelf の画面に依存しない判断 (downloads-shelf/ShelfLogic.swift) の検査。
// 箱の絞り込み・並び・保存、検索、並び順の切替と保存、ファイラーの並び・対象・消えたフォルダ・アドレスバー、
// コピー・移動の前後 (同名の検出・失敗の知らせ)、名前の変更の前後 (拡張子の確認・最初の選択)、
// ターミナル (引用符・キーの読み替え・貼り付け)、claude に渡す状態、窓の出し入れと最初の位置。
// ファイルを触る検査は一時フォルダ (TMPDIR の下) の中だけで行う。
// ビルド: swiftc -O -parse-as-library downloads-shelf/ShelfLogic.swift downloads-shelf/TransferFiles.swift tests/ds_testkit.swift tests/shelf_logic_test.swift

import Foundation

func u(_ path: String) -> URL { URL(fileURLWithPath: path) }
func names(_ urls: [URL]) -> [String] { urls.map { $0.lastPathComponent } }

// 破滅的なバックトラックになる正規表現 (B4)。子プロセスで回す
let childCases: [String: () -> Bool] = [
    "regex-catastrophic": {
        let name = String(repeating: "a", count: 30) + "!.txt"
        let hits = Box(filter: "^(a+)+$").filtered([u("/d/" + name)])
        return hits.isEmpty
    },
    // 時間切れの前に合った名前があっても、途中までの結果は出さず何も出さない (書き方の誤りと同じ扱い)
    "regex-catastrophic-after-hit": {
        let slow = String(repeating: "a", count: 30) + "!.txt"
        let hits = Box(filter: "^(a+)+$").filtered([u("/d/aaa"), u("/d/" + slow), u("/d/aaaa")])
        return hits.isEmpty
    },
]

@main
enum ShelfLogicTest {
    static func main() {
        runAsChildIfRequested(childCases)
        boxTests()
        boxPersistenceTests()
        searchTests()
        sortToggleTests()
        filerSortTests()
        filerTargetTests()
        nearestDirTests()
        addressTests()
        conflictTests()
        failureAlertTests()
        extensionTests()
        renameSelectionTests()
        quoteTests()
        terminalKeyTests()
        claudeStateTests()
        toggleTests()
        windowFrameTests()
        removeTestRoot()
        finish("shelf_logic")
    }

    // MARK: - 箱の絞り込み・並び

    static func boxTests() {
        let F = "箱の絞り込み・並び"
        // 受け取る順 = 新しい順 (日付の降順)
        let files = [u("/d/report10.pdf"), u("/d/Report2.PDF"), u("/d/b.txt"), u("/d/a.xlsx"), u("/d/IMG_0001.jpg")]

        test(F, .ep, "空の正規表現は全部を受け取った順で (README・コメントの「空欄で全部」)") {
            expectEqual(names(Box(filter: "").filtered(files)), names(files))
            expect(Box(filter: "").regex != nil, "空でも正規表現として有効")
        }
        test(F, .ep, "部分一致・大文字小文字を区別しない") {
            expectEqual(names(Box(filter: "\\.pdf$").filtered(files)), ["report10.pdf", "Report2.PDF"])
            expectEqual(names(Box(filter: "PORT").filtered(files)), ["report10.pdf", "Report2.PDF"])
            expectEqual(names(Box(filter: "^img_").filtered(files)), ["IMG_0001.jpg"])
            expectEqual(names(Box(filter: "\\.xlsx?$").filtered(files)), ["a.xlsx"])
        }
        test(F, .ep, "誤った正規表現は 0 件") {
            expect(Box(filter: "(").regex == nil, "( は誤り")
            expectEqual(Box(filter: "(").filtered(files), [])
            expectEqual(Box(filter: "[a-").filtered(files), [])
            expectEqual(Box(filter: "*").filtered(files), [])
        }
        test(F, .ep, "合う物が無ければ 0 件") {
            expectEqual(Box(filter: "\\.zip$").filtered(files), [])
        }
        test(F, .ep, "フォルダ名には当てない (ファイル名だけ)") {
            expectEqual(Box(filter: "pdfdir").filtered([u("/x/pdfdir/a.txt")]), [])
        }
        test(F, .bv, "0 件・1 件の入力") {
            for byName in [false, true] {
                for asc in [false, true] {
                    var b = Box(filter: "."); b.byName = byName; b.ascending = asc
                    expectEqual(b.filtered([]), [], "0 件 byName=\(byName) asc=\(asc)")
                    expectEqual(names(b.filtered([u("/d/x")])), ["x"], "1 件 byName=\(byName) asc=\(asc)")
                }
            }
        }
        test(F, .table, "並び: 名前/日付 × 昇順/降順") {
            let rows: [(Bool, Bool, [String])] = [
                (false, false, ["report10.pdf", "Report2.PDF", "b.txt", "a.xlsx", "IMG_0001.jpg"]),   // 日付・新しい順 = 受け取った順
                (false, true, ["IMG_0001.jpg", "a.xlsx", "b.txt", "Report2.PDF", "report10.pdf"]),    // 日付・古い順
                (true, true, ["a.xlsx", "b.txt", "IMG_0001.jpg", "Report2.PDF", "report10.pdf"]),     // 名前 A→Z (数字は数として)
                (true, false, ["report10.pdf", "Report2.PDF", "IMG_0001.jpg", "b.txt", "a.xlsx"]),    // 名前 Z→A
            ]
            for (byName, asc, want) in rows {
                var b = Box(filter: "."); b.byName = byName; b.ascending = asc   // 「.」で全部 (空欄は B17 で 0 件になるため)
                expectEqual(names(b.filtered(files)), want, "byName=\(byName) asc=\(asc)")
            }
        }
        test(F, .ep, "合成形の正規表現は分解形の名前に合わない", pinned: true) {
            // NSRegularExpression は正規化をそろえない。ディスク上の名前 (contentsOfDirectory の結果) が分解形だと「が」で引っかからない
            // (URL(fileURLWithPath:) は名前を分解形にするので、実際のフォルダから読んだ URL で試す)
            let dir = freshDir("nfc")
            for n in ["が-nfc.txt", "か\u{3099}-nfd.txt"] { let fd = open(dir.path + "/" + n, O_CREAT | O_WRONLY, 0o644); close(fd) }
            let listed = try! fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            expectEqual(names(Box(filter: "が").filtered(listed)).map { $0.precomposedStringWithCanonicalMapping }, ["が-nfc.txt"])
            expectEqual(Box(filter: "が").filtered([u("/d/が.txt")]), [], "URL(fileURLWithPath:) 経由は分解形になり合わない")
        }
        test(F, .property, "絞った結果は入力の部分集合で、並びは並びの決まりどおり") {
            var r = SplitMix64(state: fuzzSeed)
            let pool = ["a", "B", "c10", "c2", "写真", "IMG_", ".pdf", ".PDF", "x", "😀", " ", "-"]
            for _ in 0..<fuzzN(300) {
                let fs = (0..<r.int(8)).map { i in u("/d/" + (0..<(1 + r.int(3))).map { _ in r.pick(pool) }.joined() + "\(i)") }
                var b = Box(filter: r.pick(["", "a", "\\.pdf$", "^c", "(", "写真|x", "\\d$"]))
                b.byName = r.chance(0.5); b.ascending = r.chance(0.5)
                let got = b.filtered(fs)
                expect(Set(got).isSubset(of: Set(fs)) && got.count <= fs.count, "部分集合 \(names(got))")
                expect(Set(got).count == got.count, "重複しない")
                if b.byName {
                    let ns = names(got)
                    let ok = zip(ns, ns.dropFirst()).allSatisfy {
                        let c = $0.localizedStandardCompare($1)
                        return c == .orderedSame || (c == .orderedAscending) == b.ascending
                    }
                    expect(ok, "名前順 asc=\(b.ascending) \(ns)")
                } else {
                    let order = fs.filter { got.contains($0) }
                    expectEqual(got, b.ascending ? order.reversed() : order, "日付順")
                }
            }
        }
        test(F, .error, "破滅的なバックトラックの正規表現でも固まらない (30 文字の名前を 3 秒以内)") {
            let r = runChild("regex-catastrophic", timeout: 3)
            expectEqual(r, .passed, "\"^(a+)+$\" を a×30+\"!.txt\" に当てる")
        }
        test(F, .error, "時間切れになったら、その前に合った名前も含めて何も出さない") {
            let r = runChild("regex-catastrophic-after-hit", timeout: 3)
            expectEqual(r, .passed, "aaa (合う) → a×30+\"!.txt\" (時間切れ) → aaaa の順")
        }
    }

    // MARK: - 箱の保存 (UserDefaults の JSON)

    static func boxPersistenceTests() {
        let F = "箱の保存"
        func isDefault(_ b: [Box]) -> Bool {
            b.count == 1 && b[0].filter == "" && b[0].open && !b[0].list && !b[0].byName && !b[0].ascending
        }
        func same(_ a: Box, _ b: Box) -> Bool {
            a.id == b.id && a.filter == b.filter && a.open == b.open && a.list == b.list && a.byName == b.byName && a.ascending == b.ascending
        }
        test(F, .state, "保存が無い → 全部を出す箱 1 つ") { expect(isDefault(decodeBoxes(nil)), "既定") }
        test(F, .state, "保存 → 読み込みで全項目が戻る") {
            var a = Box(filter: "\\.pdf$"); a.open = false; a.list = true; a.byName = true; a.ascending = true
            let b = Box(filter: "写真 '\"\\n")
            let back = decodeBoxes(try! JSONEncoder().encode([a, b]))
            expect(back.count == 2 && same(back[0], a) && same(back[1], b), "往復 \(back)")
        }
        test(F, .state, "操作の列 (開閉・表示・並び) を保存して読み直しても同じ") {
            var boxes = decodeBoxes(nil)
            boxes.append(Box(filter: "x"))
            boxes[0].open.toggle()
            boxes[1].list.toggle()
            (boxes[1].byName, boxes[1].ascending) = toggledSort(byName: boxes[1].byName, ascending: boxes[1].ascending, pressedName: true)
            (boxes[1].byName, boxes[1].ascending) = toggledSort(byName: boxes[1].byName, ascending: boxes[1].ascending, pressedName: true)
            let back = decodeBoxes(try! JSONEncoder().encode(boxes))
            expect(back.count == 2 && same(back[0], boxes[0]) && same(back[1], boxes[1]), "往復")
            expect(!back[0].open && back[1].list && back[1].byName && !back[1].ascending, "値 \(back)")
        }
        test(F, .error, "壊れたデータは既定に戻る", pinned: true) {
            expect(isDefault(decodeBoxes(Data([0xFF, 0x00, 0x7B]))), "壊れたバイト列")
            expect(isDefault(decodeBoxes(Data("{\"filter\":\"x\"}".utf8))), "配列でない")
            expect(isDefault(decodeBoxes(Data())), "空のデータ")
        }
        test(F, .bv, "空の配列は箱 0 個のまま", pinned: true) {
            expectEqual(decodeBoxes(Data("[]".utf8)).count, 0)
        }
        test(F, .state, "項目が欠けた古い形式は全部捨てて既定に戻る", pinned: true) {
            // 合成された Decodable は既定値を使わないので、後から項目を足すと保存済みの箱が全部消える
            let old = "[{\"id\":\"\(UUID().uuidString)\",\"filter\":\"\\\\.pdf$\",\"open\":false,\"list\":true}]"
            expect(isDefault(decodeBoxes(Data(old.utf8))), "byName/ascending の無い形式")
        }
        test(F, .ep, "知らない項目は無視して読む", pinned: true) {
            let id = UUID()
            let json = "[{\"id\":\"\(id.uuidString)\",\"filter\":\"a\",\"open\":true,\"list\":false,\"byName\":true,\"ascending\":false,\"extra\":1}]"
            let b = decodeBoxes(Data(json.utf8))
            expect(b.count == 1 && b[0].id == id && b[0].filter == "a" && b[0].byName, "\(b)")
        }
    }

    // MARK: - 検索 (シェルフの検索欄・ファイラーの絞り込み欄)

    static func searchTests() {
        let F = "検索"
        test(F, .ep, "語の区切り (半角・全角の空白、タブ、改行)") {
            expectEqual(splitSearchWords("a b"), ["a", "b"])
            expectEqual(splitSearchWords("写真\u{3000}2024"), ["写真", "2024"])
            expectEqual(splitSearchWords("a\tb\nc"), ["a", "b", "c"])
            expectEqual(splitSearchWords("  a   b  "), ["a", "b"])
        }
        test(F, .bv, "空・空白だけは語なしで全部が合う") {
            expectEqual(splitSearchWords(""), [])
            expectEqual(splitSearchWords(" \u{3000}\t"), [])
            expect(matchesSearch("anything.txt", []), "語なしは合う")
            expect(matchesSearch("", []), "空の名前も語なしなら合う")
        }
        test(F, .table, "AND: 全部の語を含む時だけ") {
            let rows: [(String, [String], Bool)] = [
                ("2024 旅行 写真.jpg", ["写真", "2024"], true),
                ("2024 旅行 写真.jpg", ["写真", "2023"], false),
                ("2024 旅行 写真.jpg", ["動画"], false),
                ("report.pdf", ["REPORT"], true),     // 大文字小文字は区別しない
                ("report.pdf", ["rep", "pdf"], true),
                ("report.pdf", ["pdf", "rep"], true),  // 順不同
                ("report.pdf", ["report.pdf.x"], false),
            ]
            for (name, words, want) in rows { expectEqual(matchesSearch(name, words), want, "\(name) \(words)") }
        }
        test(F, .ep, "アクセントは区別しない", pinned: true) {
            expect(matchesSearch("Résumé.pdf", ["resume"]), "resume → Résumé")
            expect(matchesSearch("か\u{3099}.txt", ["が"]), "分解形の名前に合成形の語")
        }
        test(F, .ep, "全角半角を区別しない (README・コメントの約束)") {
            expect(matchesSearch("ＡＢＣ.txt", ["abc"]), "全角英字の名前に半角の語")
            expect(matchesSearch("abc.txt", ["ＡＢＣ"]), "半角英字の名前に全角の語")
            expect(matchesSearch("ｶﾞｲﾄﾞ.pdf", ["ガイド"]), "半角カナの名前に全角カナの語")
            expect(matchesSearch("資料２.pdf", ["2"]), "全角数字の名前に半角の語")
        }
    }

    // MARK: - 並び順の切替 (状態遷移: 4 状態 × 2 ボタン)

    static func sortToggleTests() {
        let F = "並び順の切替"
        test(F, .state, "全遷移") {
            // (今: 名前順?, 昇順?) と押したボタン → 次
            let rows: [((Bool, Bool), Bool, (Bool, Bool))] = [
                ((true, true), true, (true, false)),     // 名前↑ で名前 → 名前↓
                ((true, false), true, (true, true)),     // 名前↓ で名前 → 名前↑
                ((true, true), false, (false, false)),   // 名前↑ で日付 → 日付・新しい順
                ((true, false), false, (false, false)),  // 名前↓ で日付 → 日付・新しい順
                ((false, false), false, (false, true)),  // 日付↓ で日付 → 日付・古い順
                ((false, true), false, (false, false)),  // 日付↑ で日付 → 日付・新しい順
                ((false, false), true, (true, true)),    // 日付↓ で名前 → 名前↑
                ((false, true), true, (true, true)),     // 日付↑ で名前 → 名前↑
            ]
            for (from, pressedName, to) in rows {
                let got = toggledSort(byName: from.0, ascending: from.1, pressedName: pressedName)
                expect(got.byName == to.0 && got.ascending == to.1, "\(from) で \(pressedName ? "名前" : "日付") → \(got) (期待 \(to))")
            }
        }
        test(F, .state, "押す列: 既定 → 名前 → 名前 → 日付 → 日付") {
            var s = (byName: false, ascending: false)   // 箱の既定 (日付・新しい順)
            var seen: [String] = []
            for p in [true, true, false, false] {
                s = toggledSort(byName: s.byName, ascending: s.ascending, pressedName: p)
                seen.append(filerSortString(byName: s.byName, ascending: s.ascending))
            }
            expectEqual(seen, ["name+", "name-", "date-", "date+"])
        }
    }

    // MARK: - ファイラーの並び (比較関数) と保存形式

    static func filerSortTests() {
        let F = "ファイラーの並び"
        let t0 = Date(timeIntervalSince1970: 1_000), t1 = Date(timeIntervalSince1970: 2_000)
        func k(_ name: String, _ folder: Bool = false, _ added: Date = Date(timeIntervalSince1970: 1_000)) -> FilerSortKey {
            FilerSortKey(isFolder: folder, name: name, added: added)
        }
        func sorted(_ ks: [FilerSortKey], _ byName: Bool, _ asc: Bool) -> [String] {
            ks.sorted { filerSortsBefore($0, $1, byName: byName, ascending: asc) }.map { $0.name }
        }
        test(F, .table, "フォルダが先 (どの並びでも)") {
            for byName in [false, true] {
                for asc in [false, true] {
                    expect(filerSortsBefore(k("z", true), k("a"), byName: byName, ascending: asc), "フォルダ z < ファイル a (\(byName),\(asc))")
                    expect(!filerSortsBefore(k("a"), k("z", true), byName: byName, ascending: asc), "ファイル a > フォルダ z (\(byName),\(asc))")
                }
            }
        }
        test(F, .table, "名前/日付 × 昇順/降順") {
            let ks = [k("b10", false, t0), k("b2", false, t1), k("A", false, t1), k("dir", true, t0)]
            expectEqual(sorted(ks, true, true), ["dir", "A", "b2", "b10"])
            expectEqual(sorted(ks, true, false), ["dir", "b10", "b2", "A"])
            expectEqual(sorted(ks, false, true), ["dir", "b10", "A", "b2"])   // 古い順。同じ日付は名前の昇順
            expectEqual(sorted(ks, false, false), ["dir", "A", "b2", "b10"])  // 新しい順。同じ日付は名前の昇順
        }
        test(F, .bv, "同じ日付は降順でも名前の昇順", pinned: true) {
            expect(filerSortsBefore(k("a", false, t0), k("b", false, t0), byName: false, ascending: false), "a < b")
            expect(!filerSortsBefore(k("b", false, t0), k("a", false, t0), byName: false, ascending: false), "b > a")
        }
        // 比較関数は sort(by:) の約束 (狭義の弱順序) を満たすこと
        var r = SplitMix64(state: fuzzSeed &+ 11)
        let pool = ["a", "A", "b", "b2", "b10", "写真", "é", "e\u{301}", "x.txt", "X.TXT", "ＡＢＣ", "ABC", "file1", "file01"]
        let dates = [t0, t1, Date(timeIntervalSince1970: 1_500)]
        let keys = (0..<40).map { _ in k(r.pick(pool) + (r.chance(0.3) ? r.pick(pool) : ""), r.chance(0.3), r.pick(dates)) }
        for (byName, asc) in [(true, true), (true, false), (false, true), (false, false)] {
            let mode = "\(byName ? "名前" : "日付")\(asc ? "昇順" : "降順")"
            let lt = { (a: FilerSortKey, b: FilerSortKey) in filerSortsBefore(a, b, byName: byName, ascending: asc) }
            test(F, .property, "非反射 (a < a でない): \(mode)") {
                for a in keys where lt(a, a) { expect(false, "\(a.name) < \(a.name) が true") }
            }
            test(F, .property, "非対称と推移: \(mode)") {
                for a in keys { for b in keys where lt(a, b) && lt(b, a) && a.name != b.name {
                    expect(false, "\(a.name) と \(b.name) が互いに <")
                } }
                for a in keys { for b in keys where lt(a, b) { for c in keys where lt(b, c) && !lt(a, c) {
                    expect(false, "\(a.name) < \(b.name) < \(c.name) だが \(a.name) < \(c.name) でない")
                } } }
            }
        }

        let G = "ファイラーの並び順の保存"
        test(G, .state, "保存形式の往復 (4 通り)") {
            for byName in [false, true] {
                for asc in [false, true] {
                    let s = filerSortString(byName: byName, ascending: asc)
                    let back = parseFilerSort(s)
                    expect(back.byName == byName && back.ascending == asc, "\(s) → \(back)")
                }
            }
            expectEqual(filerSortString(byName: true, ascending: true), "name+")
            expectEqual(filerSortString(byName: false, ascending: false), "date-")
        }
        test(G, .ep, "保存が無い時は名前の昇順") {
            let s = parseFilerSort(nil)
            expect(s.byName && s.ascending, "\(s)")
        }
        test(G, .error, "知らない文字列", pinned: true) {
            let rows: [(String, Bool, Bool)] = [("", true, false), ("xyz", true, false), ("date", false, false), ("name", true, false),
                                                ("date+", false, true), ("DATE+", true, true), ("+", true, true)]
            for (s, byName, asc) in rows {
                let got = parseFilerSort(s)
                expect(got.byName == byName && got.ascending == asc, "\"\(s)\" → \(got) (期待 \(byName),\(asc))")
            }
        }
    }

    // MARK: - ファイラーの対象 (移し先・名前の変更・プレビュー)

    static func filerTargetTests() {
        let F = "ファイラーの対象"
        let cur = u("/cur"), pinU = u("/pin"), folder = u("/cur/f"), file = u("/cur/a.txt"), file2 = u("/cur/b.txt")
        test(F, .table, "移し先: ブックマーク (無し/有る/消えた) × 中身の選択 (0/フォルダ 1/ファイル 1/2 個)") {
            let pins: [(String, (url: URL, missing: Bool)?)] = [("無し", nil), ("有る", (pinU, false)), ("消えた", (pinU, true))]
            let sels: [(String, [(url: URL, isFolder: Bool)])] = [
                ("0", []), ("フォルダ1", [(folder, true)]), ("ファイル1", [(file, false)]), ("2", [(folder, true), (file, false)]),
            ]
            for (pn, pin) in pins {
                for (sn, sel) in sels {
                    let want: URL
                    switch (pn, sn) {
                    case ("有る", _): want = pinU
                    case ("消えた", _): want = cur
                    case ("無し", "フォルダ1"): want = folder
                    default: want = cur
                    }
                    expectEqual(filerDestination(pin: pin, selected: sel, current: cur), want, "ブックマーク\(pn) 選択\(sn)")
                }
            }
        }
        test(F, .bv, "名前の変更の対象は 1 つだけの時 (0/1/2 個)") {
            expectEqual(onlyOne([]), nil)
            expectEqual(onlyOne([file]), file)
            expectEqual(onlyOne([folder]), folder)
            expectEqual(onlyOne([file, file2]), nil)
        }
        test(F, .table, "プレビューはファイルを 1 つだけ選んだ時") {
            expectEqual(filerPickedFile([]), nil)
            expectEqual(filerPickedFile([(file, false)]), file)
            expectEqual(filerPickedFile([(folder, true)]), nil)
            expectEqual(filerPickedFile([(file, false), (file2, false)]), nil)
        }
    }

    // MARK: - 今いるフォルダが消えた時 (状態遷移)

    static func nearestDirTests() {
        let F = "消えたフォルダから上がる"
        test(F, .state, "ある → そのまま / 消えた → 親 / 何段も消えた → 残っている所 / ファイルに置き換わった → 親") {
            let root = freshDir("near")
            let deep = mkdir(root, "a/b/c")
            expectEqual(nearestExistingDir(deep).path, deep.path, "ある")
            try! fm.removeItem(at: deep)
            expectEqual(nearestExistingDir(deep).path, root.appendingPathComponent("a/b").path, "1 段消えた")
            try! fm.removeItem(at: root.appendingPathComponent("a"))
            expectEqual(nearestExistingDir(deep).path, root.path, "3 段消えた")
            put(root, "a", "file")
            expectEqual(nearestExistingDir(root.appendingPathComponent("a")).path, root.path, "同じ名前のファイルになった")
        }
        test(F, .bv, "/ で止まる") {
            expectEqual(nearestExistingDir(u("/")).path, "/")
            expectEqual(nearestExistingDir(u("/no-such-dir-\(UUID().uuidString)/x/y")).path, "/")
        }
        test(F, .ep, "フォルダへのシンボリックリンクはそのまま (たどった先がフォルダ)", pinned: true) {
            let root = freshDir("near")
            let target = mkdir(root, "real")
            let link = root.appendingPathComponent("link")
            symlink(target.path, link.path)
            expectEqual(nearestExistingDir(link).path, link.path)
        }
    }

    // MARK: - アドレスバー

    static func addressTests() {
        let F = "アドレスバー"
        let root = freshDir("addr")
        let dir = mkdir(root, "sub dir")
        let pkg = mkdir(root, "App.app")
        let file = put(root, "f.txt", "x")
        test(F, .ep, "フォルダ → その場所 / ファイル・無い所 → nil") {
            expectEqual(resolveAddress(dir.path)?.path, dir.path)
            expectEqual(resolveAddress(file.path), nil)
            expectEqual(resolveAddress(root.path + "/nothing"), nil)
        }
        test(F, .ep, "パッケージ (.app) もフォルダとして移れる") {
            expectEqual(resolveAddress(pkg.path)?.path, pkg.path)
        }
        test(F, .ep, "~ の展開") {
            expectEqual(resolveAddress("~")?.path, NSHomeDirectory())
            expectEqual(resolveAddress("~/")?.path, NSHomeDirectory())
        }
        test(F, .bv, "前後の空白は除く。改行は除かない", pinned: true) {
            expectEqual(resolveAddress("  \(dir.path) \t")?.path, dir.path, "空白とタブ")
            expectEqual(resolveAddress("\u{3000}\(dir.path)")?.path, dir.path, "全角空白も除く")
            expectEqual(resolveAddress(dir.path + "\n"), nil, "末尾の改行")
        }
        test(F, .bv, "空・空白だけは nil") {
            expectEqual(resolveAddress(""), nil)
            expectEqual(resolveAddress("   "), nil)
        }
        test(F, .ep, "相対パスは作業フォルダから (アプリでは /)", pinned: true) {
            let saved = fm.currentDirectoryPath
            fm.changeCurrentDirectoryPath(root.path)
            expectEqual(resolveAddress("sub dir")?.path, fm.currentDirectoryPath + "/sub dir")
            fm.changeCurrentDirectoryPath(saved)
        }
        test(F, .ep, "末尾の / と .. はそのまま返す (移った先で go が整える)", pinned: true) {
            expectEqual(resolveAddress(dir.path + "/")?.path, dir.path)
            expectEqual(resolveAddress(dir.path + "/../sub dir")?.path, dir.path + "/../sub dir")
        }
    }

    // MARK: - コピー・移動の前 (同名の検出・送る順)

    static func conflictTests() {
        let F = "同名の検出"
        test(F, .table, "同名あり/なし × コピー/移動 × 移し先が元のフォルダ") {
            let root = freshDir("conf")
            let src = mkdir(root, "src"), dst = mkdir(root, "dst")
            let a = put(src, "a.txt", "A"), b = put(src, "b.txt", "B")
            put(dst, "a.txt", "OLD")
            expectEqual(names(transferConflictList([a, b], into: dst, move: false)), ["a.txt"], "コピー")
            expectEqual(names(transferConflictList([a, b], into: dst, move: true)), ["a.txt"], "移動")
            expectEqual(names(transferConflictList([a, b], into: src, move: true)), [], "元のフォルダへの移動は聞かない")
            expectEqual(names(transferConflictList([a, b], into: src, move: false)), ["a.txt", "b.txt"], "元のフォルダへのコピーは聞く")
        }
        test(F, .ep, "大文字小文字だけ違う名前も同名") {
            let root = freshDir("conf")
            let src = mkdir(root, "src"), dst = mkdir(root, "dst")
            let a = put(src, "Report.PDF", "N")
            put(dst, "report.pdf", "O")
            expectEqual(names(transferConflictList([a], into: dst, move: false)), ["Report.PDF"])
        }
        test(F, .bv, "移し先の末尾の / は同じフォルダ扱い (B5)") {
            let root = freshDir("conf")
            let src = mkdir(root, "src")
            let a = put(src, "a.txt", "A")
            expectEqual(transferConflictList([a], into: u(src.path + "/"), move: true), [], "末尾 /")
            expectEqual(transferConflictList([a], into: u(src.path + "/."), move: true), [], "末尾 /.")
        }
        test(F, .ep, "シンボリックリンク経由の同じフォルダへの移動は聞いてしまう (中身の transferItem は何もしない)", pinned: true) {
            let root = freshDir("conf")
            let src = mkdir(root, "src")
            let a = put(src, "a.txt", "A")
            let link = root.appendingPathComponent("link")
            symlink(src.path, link.path)
            expectEqual(names(transferConflictList([a], into: link, move: true)), ["a.txt"])
        }
        test(F, .ep, "選んだ物どうしが同じ名前 (別のフォルダの a.txt 2 つ) なら聞く") {
            // 聞かないと keepBoth なしで送り、2 つ目は黙って飛ばされる (失敗の知らせにも出ない)
            let root = freshDir("conf")
            let s1 = mkdir(root, "s1"), s2 = mkdir(root, "s2"), dst = mkdir(root, "dst")
            let a1 = put(s1, "a.txt", "1"), a2 = put(s2, "a.txt", "2")
            expect(!transferConflictList([a1, a2], into: dst, move: true).isEmpty, "同じ名前が 2 つ送られるのに何も聞かない")
            // 「聞かずに送った時に飛ばした物を知らせる」は確かめない: 画面からは必ず聞くのでその状況にならず、
            // 飛ばした物を知らせるかは現状のまま (知らせない) と決めたため (2026-12-19)
        }
        test(F, .ep, "移し先の壊れたシンボリックリンクも同名として検出する") {
            let root = freshDir("conf")
            let src = mkdir(root, "src"), dst = mkdir(root, "dst")
            let a = put(src, "a.txt", "A")
            symlink(root.appendingPathComponent("nowhere").path, dst.appendingPathComponent("a.txt").path)
            expectEqual(names(transferConflictList([a], into: dst, move: false)), ["a.txt"])
        }
        test(F, .ep, "送る順は Finder の名前順") {
            expectEqual(names(transferOrder([u("/d/b10"), u("/e/b2"), u("/d/A"), u("/d/a1")])), ["A", "a1", "b2", "b10"])
            expectEqual(transferOrder([]), [])
        }
    }

    // MARK: - コピー・移動の後 (失敗の知らせ)

    static func failureAlertTests() {
        let F = "失敗の知らせ"
        func r(_ n: Int, _ o: TransferOutcome) -> (URL, TransferOutcome) { (u("/d/f\(n).txt"), o) }
        test(F, .ep, "失敗が無ければ出さない (飛ばした物も出さない)", pinned: true) {
            expect(transferFailureAlert([], verb: "コピー") == nil, "0 件")
            expect(transferFailureAlert([r(1, .done(u("/x"))), r(2, .skipped("既にこのフォルダにあります。"))], verb: "移動") == nil, "done/skipped")
        }
        test(F, .ep, "1 件の文面") {
            let m = transferFailureAlert([r(1, .done(u("/x"))), r(2, .failed("理由"))], verb: "コピー")
            expectEqual(m?.title, "1 個をコピーできませんでした")
            expectEqual(m?.body, "・f2.txt: 理由\n\n元のファイルはそのまま残っています。")
        }
        test(F, .bv, "8 件はすべて・9 件は 8 件と「ほか 1 個」") {
            let eight = (1...8).map { r($0, .failed("x")) }
            let m8 = transferFailureAlert(eight, verb: "移動")
            expectEqual(m8?.title, "8 個を移動できませんでした")
            expectEqual(m8?.body, (1...8).map { "・f\($0).txt: x" }.joined(separator: "\n") + "\n\n元のファイルはそのまま残っています。")
            let m9 = transferFailureAlert(eight + [r(9, .failed("x"))], verb: "移動")
            expectEqual(m9?.title, "9 個を移動できませんでした")
            expectEqual(m9?.body, (1...8).map { "・f\($0).txt: x" }.joined(separator: "\n") + "\n…ほか 1 個\n\n元のファイルはそのまま残っています。")
        }
    }

    // MARK: - 名前の変更の前 (拡張子の確認・最初の選択)

    static func extensionTests() {
        let F = "拡張子の確認"
        test(F, .table, "同じ / 大文字小文字だけ / 取る / 付ける / 変える") {
            let rows: [(String, String, String?)] = [
                ("a.txt", "b.txt", nil),
                ("a.JPG", "a.jpg", nil),
                ("a.txt", "a", "拡張子「.txt」を取り除きますか?"),
                ("a", "a.txt", "拡張子「.txt」を付けますか?"),
                ("a.txt", "a.md", "拡張子を「.txt」から「.md」に変えますか?"),
                ("x.tar.gz", "x.zip", "拡張子を「.gz」から「.zip」に変えますか?"),
                ("a", "b", nil),
            ]
            for (old, new, want) in rows { expectEqual(extensionChangeQuestion(u("/d/" + old), new), want, "\(old) → \(new)") }
        }
        test(F, .bv, "末尾の . や . 始まりの名前", pinned: true) {
            expectEqual(extensionChangeQuestion(u("/d/a."), "a"), nil, "a. → a")
            expectEqual(extensionChangeQuestion(u("/d/.bashrc"), "bashrc"), nil, ".bashrc は拡張子なし")
            expectEqual(extensionChangeQuestion(u("/d/a.txt"), "a.txt."), "拡張子「.txt」を取り除きますか?", "末尾に .")
        }

        let G = "名前の変更の最初の選択"
        test(G, .table, "拡張子を除いた長さ (UTF-16)") {
            let rows: [(String, Bool, Int)] = [
                ("a.txt", false, 1), ("photo.jpeg", false, 5), ("noext", false, 5), ("x.tar.gz", false, 5),
                ("v1.2", true, 4),     // フォルダは拡張子なし扱い
                ("😀.png", false, 2),  // 絵文字は UTF-16 で 2
                ("が.txt", false, 1),
            ]
            for (n, folder, want) in rows { expectEqual(renameInitialSelection(n, isFolder: folder), want, "\(n) folder=\(folder)") }
        }
        test(G, .bv, "空・. 始まり・末尾の .", pinned: true) {
            expectEqual(renameInitialSelection("", isFolder: false), 0)
            expectEqual(renameInitialSelection(".hidden", isFolder: false), 7)
            expectEqual(renameInitialSelection(".hidden.txt", isFolder: false), 11, ". 始まりは全体")
            expectEqual(renameInitialSelection("a.", isFolder: false), 2)
            expectEqual(renameInitialSelection("v1.2", isFolder: false), 2, "ファイルの v1.2 は .2 が拡張子")
        }
    }

    static func renameSelectionTests() {
        // 最初の選択の長さは名前の長さを超えない (選択範囲が名前の外に出ない)
        test("名前の変更の最初の選択", .fuzz, "選択の長さは 0 以上・名前の長さ以下") {
            var r = SplitMix64(state: fuzzSeed &+ 3)
            let pool = ["a", ".", "..", "txt", "😀", "が", "e\u{301}", " ", "tar.gz", ".app"]
            for _ in 0..<fuzzN(2000) {
                let n = (0..<r.int(6)).map { _ in r.pick(pool) }.joined()
                for folder in [false, true] {
                    let len = renameInitialSelection(n, isFolder: folder)
                    expect(len >= 0 && len <= n.utf16.count, "\(n.debugDescription) folder=\(folder) → \(len)")
                }
            }
        }
    }

    // MARK: - シェルの引用符 (ターミナルへのパスの貼り付け・claude の起動)

    // /bin/sh に「printf '%s\0' 引用した物…」を渡し、出てきたバイト列を返す
    static func shellEcho(_ quoted: [String], cwd: URL) -> [String]? {
        let p = Process()
        p.executableURL = u("/bin/sh")
        p.arguments = ["-c", "printf '%s\\0' " + quoted.joined(separator: " ")]
        p.currentDirectoryURL = cwd
        p.environment = ["HOME": cwd.path, "PATH": "/usr/bin:/bin"]   // ~ や $HOME が展開されても一時フォルダを指す
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try! p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { return nil }
        var parts = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if parts.last == "" { parts.removeLast() }
        return parts
    }

    static func quoteTests() {
        let F = "シェルの引用符"
        test(F, .ep, "文面") {
            expectEqual(shellQuote("/Users/a/Downloads/x.txt"), "'/Users/a/Downloads/x.txt'")
            expectEqual(shellQuote("a b"), "'a b'")
            expectEqual(shellQuote("it's"), "'it'\\''s'")
            expectEqual(droppedPathsText([u("/a/b c"), u("/d/it's")]), "'/a/b c' '/d/it'\\''s' ")
        }
        test(F, .bv, "空・' だけ・' 連続") {
            expectEqual(shellQuote(""), "''")
            expectEqual(shellQuote("'"), "''\\'''")
            expectEqual(shellQuote("''"), "''\\'''\\'''")
            expectEqual(droppedPathsText([]), " ", "0 個は空白 1 つ (現状)")
        }
        let cwd = freshDir("sh")
        test(F, .property, "/bin/sh で元の文字列にそのまま戻る (任意のバイト列。NUL は引数に入らないので除く)") {
            var r = SplitMix64(state: fuzzSeed &+ 5)
            let pieces = ["'", "\"", "\\", "$", "`", "$(", ")", "!", "*", "?", "[", "]", "~", "#", ";", "&", "|", "<", ">", "\n", "\r",
                          "\t", " ", "\u{1B}", "\u{1B}[31m", "\u{7F}", "%", "%s", "{", "}", "a", "写真", "😀", "e\u{301}", "\u{202E}",
                          "-n", "--", "=", "^", "\u{FEFF}", "\u{2028}"]
            var batch: [String] = []
            func flush() {
                guard !batch.isEmpty else { return }
                let back = shellEcho(batch.map(shellQuote), cwd: cwd)
                expect(back == batch, "往復が一致しない: \(batch.prefix(3).map { $0.debugDescription }) … → \(back?.prefix(3).map { $0.debugDescription } ?? [])")
                batch = []
            }
            for _ in 0..<fuzzN(2000) {
                batch.append((0..<r.int(8)).map { _ in r.pick(pieces) }.joined())
                if batch.count == 200 { flush() }
            }
            // 1 バイトずつ全部 (UTF-8 として正しい物)
            batch += (1...0x7F).map { String(UnicodeScalar(UInt8($0))) }
            flush()
            // 仕込む命令は一時フォルダに印のファイルを作るだけの物にする (引用が壊れた変異でも害が無いように)
            let drop = [u("/a/it's here"), u("/b/$(touch PWNED-drop)"), u("/c/\n;touch PWNED-drop2")]
            let p = Process()
            p.executableURL = u("/bin/sh")
            p.arguments = ["-c", "printf '%s\\0' " + droppedPathsText(drop)]
            p.currentDirectoryURL = cwd
            p.environment = ["HOME": cwd.path, "PATH": "/usr/bin:/bin"]
            let pipe = Pipe(); p.standardOutput = pipe
            try! p.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let parts = data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
            expectEqual(parts, drop.map { $0.path }, "落としたパスの貼り付け")
            expect(!fm.fileExists(atPath: cwd.appendingPathComponent("PWNED-drop").path)
                   && !fm.fileExists(atPath: cwd.appendingPathComponent("PWNED-drop2").path), "落としたパスの中の命令が実行された")
        }
        test(F, .security, "引用したパスにコマンドを仕込んでも実行されない") {
            let marker = cwd.appendingPathComponent("PWNED")
            let attacks = ["'; touch PWNED; '", "$(touch PWNED)", "`touch PWNED`", "'$(touch PWNED)'", "\\'; touch PWNED #",
                           "\n touch PWNED", "a' 'b'; touch PWNED; echo '", "'\"'\"'; touch PWNED"]
            let back = shellEcho(attacks.map(shellQuote), cwd: cwd)
            expectEqual(back ?? [], attacks, "そのまま文字列として出る")
            expect(!fm.fileExists(atPath: marker.path), "コマンドが実行された")
        }
        test(F, .ep, "改行・ESC 入りの名前もそのまま引用する (ターミナルでは貼り付けの印で囲まれる前提)", pinned: true) {
            expectEqual(shellQuote("a\nb"), "'a\nb'")
            expectEqual(shellQuote("a\u{1B}[2Jb"), "'a\u{1B}[2Jb'")
        }
    }

    // MARK: - ターミナルのキー

    static func terminalKeyTests() {
        let F = "ターミナルのキー"
        test(F, .table, "Cmd+英字・Cmd+Backspace") {
            let rows: [(Bool, String?, TerminalKey?)] = [
                (true, nil, .send("\u{17}")), (true, "a", .send("\u{17}")),   // Backspace は文字に関係なく ^W
                (false, "a", .send("\u{01}")), (false, "z", .send("\u{1A}")), (false, "w", .send("\u{17}")),
                (false, "c", .copyOrInterrupt), (false, "v", .paste),
                (false, "C", .copyOrInterrupt), (false, "V", .paste), (false, "K", .send("\u{0B}")),   // Shift 付きの文字も小文字にして読む
                (false, "1", nil), (false, "", nil), (false, nil, nil), (false, "ab", nil), (false, "é", nil), (false, "あ", nil),
            ]
            for (del, ch, want) in rows {
                expectEqual(terminalCommandKey(isDeleteKey: del, characters: ch), want, "delete=\(del) \(ch.debugDescription)")
            }
        }
        test(F, .bv, "a の前後・z の前後 (0x60 ` / 0x61 a / 0x7A z / 0x7B {)") {
            expectEqual(terminalCommandKey(isDeleteKey: false, characters: "`"), nil)
            expectEqual(terminalCommandKey(isDeleteKey: false, characters: "a"), .send("\u{01}"))
            expectEqual(terminalCommandKey(isDeleteKey: false, characters: "z"), .send("\u{1A}"))
            expectEqual(terminalCommandKey(isDeleteKey: false, characters: "{"), nil)
            expectEqual(terminalCommandKey(isDeleteKey: false, characters: "@"), nil)
        }
        test(F, .ep, "結合文字付きの英字は先頭の英字として読む", pinned: true) {
            expectEqual(terminalCommandKey(isDeleteKey: false, characters: "a\u{301}"), .send("\u{01}"))
        }
        test(F, .property, "英字 26 個は Ctrl+英字 (c と v を除く)") {
            for v in UInt32(0x61)...0x7A {
                let ch = String(UnicodeScalar(v)!)
                let want: TerminalKey = ch == "c" ? .copyOrInterrupt : ch == "v" ? .paste : .send(String(UnicodeScalar(v - 0x60)!))
                expectEqual(terminalCommandKey(isDeleteKey: false, characters: ch), want, ch)
            }
        }
        test(F, .table, "Cmd+C: 選んでいればコピー・無ければ ^C / Cmd+V: 文字・画像・何も無い") {
            expectEqual(copyOrInterruptAction(selection: "x"), .copy("x"))
            expectEqual(copyOrInterruptAction(selection: ""), .send("\u{03}"))
            expectEqual(copyOrInterruptAction(selection: nil), .send("\u{03}"))
            expectEqual(pasteAction(text: "t", hasImage: true), .pasteText("t"))
            expectEqual(pasteAction(text: "t", hasImage: false), .pasteText("t"))
            expectEqual(pasteAction(text: "", hasImage: true), .send("\u{16}"))
            expectEqual(pasteAction(text: nil, hasImage: true), .send("\u{16}"))
            expectEqual(pasteAction(text: "", hasImage: false), nil)
            expectEqual(pasteAction(text: nil, hasImage: false), nil)
        }
    }

    // MARK: - claude に渡す今の状態

    static func claudeStateTests() {
        let F = "claude に渡す状態"
        test(F, .bv, "一覧: 0 / 1 / 20 / 21 個") {
            expectEqual(claudeStateList([], "  "), "なし\n")
            expectEqual(claudeStateList([u("/a")], "  "), "1 個\n  - /a\n")
            let twenty = (1...20).map { u("/d/f\($0)") }
            expectEqual(claudeStateList(twenty, "  "), "20 個\n" + (1...20).map { "  - /d/f\($0)\n" }.joined())
            let more = (1...21).map { u("/d/f\($0)") }.reversed()
            expectEqual(claudeStateList(Array(more), "    "), "21 個\n" + (1...20).map { "    - /d/f\($0)\n" }.joined() + "    - …ほか 1 個\n",
                        "Finder 順 (f2 < f10) の先頭 20 個")
        }
        test(F, .ep, "全体の文面") {
            let t = claudeStateText(preview: ("/d/a.txt", "1 KB"), shelf: [u("/d/b.txt")],
                                    filers: [ClaudeFilerState(name: "左", current: u("/L"), selected: [], destination: u("/L")),
                                             ClaudeFilerState(name: "右", current: u("/R"), selected: [u("/R/y"), u("/R/x")], destination: u("/R/x"))],
                                    bookmarks: [])
            expectEqual(t, """
                # DownloadsShelf の今の状態 (話しかけた時点)
                - プレビュー中のファイル: /d/a.txt (1 KB)
                - シェルフで選んでいる物: 1 個
                  - /d/b.txt
                - 左のファイラー
                  - 開いているフォルダ: /L
                  - 選んでいる物: なし
                  - 送り先 (ここへコピー・移動する時): /L
                - 右のファイラー
                  - 開いているフォルダ: /R
                  - 選んでいる物: 2 個
                    - /R/x
                    - /R/y
                  - 送り先 (ここへコピー・移動する時): /R/x
                - ブックマーク: なし

                """)
        }
        test(F, .ep, "プレビューなし・ファイラーなし・ブックマークあり") {
            let t = claudeStateText(preview: nil, shelf: [], filers: [], bookmarks: [u("/b2"), u("/b10")])
            expectEqual(t, "# DownloadsShelf の今の状態 (話しかけた時点)\n- プレビュー中のファイル: なし\n- シェルフで選んでいる物: なし\n"
                        + "- ブックマーク: 2 個\n  - /b2\n  - /b10\n")
        }
        test(F, .ep, "改行入りのパスはそのまま書く (一覧の行が割れる)", pinned: true) {
            expectEqual(claudeStateList([u("/d/a\nb")], ""), "1 個\n- /d/a\nb\n")
        }
    }

    // MARK: - 窓の出し入れ (英数+E)

    static func toggleTests() {
        test("窓の出し入れ", .table, "表示 × 最小化 × アプリが前 × キー窓 (16 通り)") {
            for visible in [false, true] { for mini in [false, true] { for active in [false, true] { for key in [false, true] {
                let onScreen = visible && !mini
                let want: ToggleAction = onScreen && active && key ? .hide : onScreen ? .bringToFront : .show
                expectEqual(toggleAction(visible: visible, miniaturized: mini, appActive: active, keyWindow: key), want,
                            "visible=\(visible) mini=\(mini) active=\(active) key=\(key)")
            } } } }
            // 代表を値で
            expectEqual(toggleAction(visible: true, miniaturized: false, appActive: true, keyWindow: true), .hide)
            expectEqual(toggleAction(visible: true, miniaturized: false, appActive: false, keyWindow: true), .bringToFront)
            expectEqual(toggleAction(visible: true, miniaturized: true, appActive: true, keyWindow: true), .show)
            expectEqual(toggleAction(visible: false, miniaturized: false, appActive: true, keyWindow: true), .show)
        }
    }

    // MARK: - 最初の窓の位置

    static func windowFrameTests() {
        let F = "最初の窓の位置"
        let a = (frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visible: CGRect(x: 0, y: 0, width: 1440, height: 875))
        let b = (frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visible: CGRect(x: 1440, y: 0, width: 1920, height: 1055))
        let def = CGRect(x: 1440 + 1920 - 1500, y: 51, width: 1500, height: 1055 - 51)
        func f(_ saved: String?, _ screens: [(frame: CGRect, visible: CGRect)] = [a, b], width: CGFloat = 1500) -> CGRect? {
            initialWindowFrame(saved: saved, screens: screens, width: width, bottomInset: 51)
        }
        test(F, .ep, "記録なし → 一番右の画面の右端") {
            expectEqual(f(nil), def)
            expectEqual(f(nil, [b, a]), def, "画面の順に関係なく右端の画面")
        }
        test(F, .ep, "記録が画面に掛かる → そのまま / 掛からない・壊れている → 既定") {
            expectEqual(f("{{100, 100}, {800, 600}}"), CGRect(x: 100, y: 100, width: 800, height: 600))
            expectEqual(f("{{5000, 5000}, {800, 600}}"), def)
            expectEqual(f("garbage"), def)
            expectEqual(f(""), def)
        }
        test(F, .bv, "幅 0 は使わない・画面の端に接するだけは掛からない・1pt 掛かれば使う") {
            expectEqual(f("{{100, 100}, {0, 600}}"), def, "幅 0")
            expectEqual(f("{{3360, 100}, {800, 600}}"), def, "右端に接するだけ")
            expectEqual(f("{{3359, 100}, {800, 600}}"), CGRect(x: 3359, y: 100, width: 800, height: 600), "1pt 掛かる")
        }
        test(F, .bv, "既定の幅が画面より広ければ画面幅", pinned: false) {
            expectEqual(f(nil, [a], width: 5000), CGRect(x: 0, y: 51, width: 1440, height: 875 - 51))
            expectEqual(f(nil, [a], width: 1440), CGRect(x: 0, y: 51, width: 1440, height: 875 - 51), "ちょうど画面幅")
        }
        test(F, .bv, "画面が無ければ動かさない") {
            expectEqual(f(nil, []), nil)
            expectEqual(f("{{100, 100}, {800, 600}}", []), nil)
        }
        test(F, .bv, "負の幅の記録は向きを直さずそのまま使う", pinned: true) {
            // CGRect.width は絶対値を返すので「幅 > 0」を通る
            expectEqual(f("{{100, 100}, {-10, 600}}"), CGRect(x: 100, y: 100, width: -10, height: 600))
        }
    }
}
