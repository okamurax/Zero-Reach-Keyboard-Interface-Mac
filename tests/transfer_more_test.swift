// DownloadsShelf のコピー・移動 (downloads-shelf/TransferFiles.swift) の追加の検査。tests/transfer_test.swift の続き。
// - デシジョンテーブル: コピー/移動 × 同名 (無し/同じ/大文字小文字違い) × keepBoth × 元と同じフォルダ × 自分の中
// - エラー: 書けない移し先・元・移し先が無い・移し先がファイル・番号切れ (9999)・255 バイト超・読めない元。
//   失敗した時は何も変わっていない (途中までの状態が残らない) ことまで確かめる
// - シンボリックリンク (移し先の壊れたリンクで止まらない・リンク自体を送る)・ハードリンク
// - セキュリティ: 自分の中へのコピー・移動の断りを、.. ・リンク・大文字小文字・正規化・末尾の / で迂回できない
// - 並行: 調べてから置くまでの間に別のスレッドが同じ名前を作っても上書きしない
// - プロパティ: コピー・移動・名前の変更をでたらめに続けても、中身は失われず上書きされない (コピーした分だけ増える)
// - ファズ: でたらめな名前 (大文字小文字・正規化違い・記号) で送っても上書き・消失が無く、結果が期待どおり
// - 別ボリューム: DS_XVOL に一時的なボリュームの場所があれば、ボリュームをまたぐ移動の途中失敗も試す
// ハングしうる物 (B1) は子プロセスで回し、時間切れは FAIL にする。ファイルは TMPDIR の下の一時フォルダの中だけで触る。
// ビルド: swiftc -O -parse-as-library downloads-shelf/TransferFiles.swift downloads-shelf/RenameFile.swift tests/ds_testkit.swift tests/transfer_more_test.swift

import Foundation

let F_TABLE = "コピー・移動の判定"
let F_ERR = "コピー・移動のエラー"
let F_LINK = "コピー・移動とリンク"

// 元フォルダ src・移し先 dst を作る
func pair() -> (root: URL, src: URL, dst: URL) {
    let root = freshDir("tr")
    return (root, mkdir(root, "src"), mkdir(root, "dst"))
}

// 移し先に同じ名前の壊れたシンボリックリンクがある時 (B1)。終わること・上書きしないこと
func danglingCase(move: Bool, keepBoth: Bool) -> Bool {
    let (root, src, dst) = pair()
    let a = put(src, "a.txt", "NEW")
    let link = dst.appendingPathComponent("a.txt")
    symlink(root.appendingPathComponent("nowhere").path, link.path)
    let before = tree(root)
    let r = transferItem(a, into: dst, move: move, keepBoth: keepBoth)
    let after = tree(root)
    var ok = after["dst/a.txt"] == before["dst/a.txt"]   // リンクはそのまま
    if keepBoth {
        ok = ok && isDone(r, at: dst.appendingPathComponent("a 2.txt")) && after["dst/a 2.txt"] == "NEW"
            && (after["src/a.txt"] != nil) == !move
    } else {
        if case .skipped = r {} else { ok = false }
        ok = ok && after == before
    }
    if !ok { print("結果 \(r) 後 \(after)") }
    return ok
}

let childCases: [String: () -> Bool] = [
    "dangling-copy": { danglingCase(move: false, keepBoth: false) },
    "dangling-copy-keep": { danglingCase(move: false, keepBoth: true) },
    "dangling-move": { danglingCase(move: true, keepBoth: false) },
    "dangling-move-keep": { danglingCase(move: true, keepBoth: true) },
]

@main
enum TransferMoreTest {
    static func main() {
        runAsChildIfRequested(childCases)
        decisionTable()
        errorCases()
        linkCases()
        securityCases()
        concurrencyCase()
        propertyCase()
        fuzzCase()
        crossVolumeCases()
        removeTestRoot()
        finish("transfer_more")
    }

    // MARK: - デシジョンテーブル

    // 省いた組み合わせ:
    // - 自分の中 (フォルダをそれ自身・その下へ) は最初に断るので、同名・keepBoth は結果に効かない → コピー/移動 × 自分/下 の 4 通り
    // - 元と同じフォルダへの移動は必ず「同名あり」(自分自身) で、keepBoth に関係なく何もしない → keepBoth の 2 通りだけ
    // - 元と同じフォルダで「大文字小文字違いの別の物」は APFS (大文字小文字を区別しない) では作れない
    static func decisionTable() {
        enum Conflict: String, CaseIterable { case none = "同名なし", exact = "同名あり", caseOnly = "大文字小文字違い" }
        for move in [false, true] {
            for conflict in Conflict.allCases {
                for keepBoth in [false, true] {
                    let name = "\(move ? "移動" : "コピー") × \(conflict.rawValue) × keepBoth=\(keepBoth)"
                    test(F_TABLE, .table, name) {
                        let (root, src, dst) = pair()
                        let a = put(src, "a.txt", "NEW")
                        let existing: String? = conflict == .none ? nil : conflict == .exact ? "a.txt" : "A.TXT"
                        if let existing { put(dst, existing, "OLD") }
                        let before = tree(root)
                        let r = transferItem(a, into: dst, move: move, keepBoth: keepBoth)
                        var want = before
                        switch (conflict, keepBoth) {
                        case (.none, _):
                            expect(isDone(r, at: dst.appendingPathComponent("a.txt")), "結果 \(r)")
                            want["dst/a.txt"] = "NEW"
                            if move { want["src/a.txt"] = nil }
                        case (_, false):
                            expectEqual(r, .skipped("同じ名前のものが既にあります。"))
                        case (_, true):
                            expect(isDone(r, at: dst.appendingPathComponent("a 2.txt")), "結果 \(r)")
                            want["dst/a 2.txt"] = "NEW"
                            if move { want["src/a.txt"] = nil }
                        }
                        expectEqual(tree(root), want, "後のフォルダ")
                    }
                }
            }
        }
        for keepBoth in [false, true] {
            test(F_TABLE, .table, "移動 × 元と同じフォルダ × keepBoth=\(keepBoth)") {
                let (root, src, _) = pair()
                let a = put(src, "a.txt", "A")
                let before = tree(root)
                expectEqual(transferItem(a, into: src, move: true, keepBoth: keepBoth), .skipped("既にこのフォルダにあります。"))
                expectEqual(tree(root), before)
            }
            test(F_TABLE, .table, "コピー × 元と同じフォルダ × keepBoth=\(keepBoth)") {
                let (root, src, _) = pair()
                let a = put(src, "a.txt", "A")
                var want = tree(root)
                let r = transferItem(a, into: src, move: false, keepBoth: keepBoth)
                if keepBoth {
                    expect(isDone(r, at: src.appendingPathComponent("a 2.txt")), "結果 \(r)")
                    want["src/a 2.txt"] = "A"
                } else {
                    expectEqual(r, .skipped("同じ名前のものが既にあります。"))
                }
                expectEqual(tree(root), want)
            }
        }
        for move in [false, true] {
            for sub in [false, true] {
                test(F_TABLE, .table, "\(move ? "移動" : "コピー") × 自分の\(sub ? "下" : "中")") {
                    let (root, src, _) = pair()
                    let folder = mkdir(src, "F")
                    put(folder, "sub/x.txt", "X")
                    let before = tree(root)
                    let target = sub ? folder.appendingPathComponent("sub") : folder
                    expectEqual(transferItem(folder, into: target, move: move, keepBoth: true),
                                .failed("フォルダをそれ自身の中へは\(move ? "移動" : "コピー")できません。"))
                    expectEqual(tree(root), before)
                }
            }
        }
        test(F_TABLE, .ep, "名前が前方一致するだけの隣のフォルダへは送れる (F と F2)") {
            let (root, src, _) = pair()
            let folder = mkdir(src, "F")
            put(folder, "x.txt", "X")
            let f2 = mkdir(src, "F2")
            let r = transferItem(folder, into: f2, move: false, keepBoth: false)
            expect(isDone(r, at: f2.appendingPathComponent("F")), "結果 \(r)")
            expectEqual(tree(root)["src/F2/F/x.txt"], "X")
        }
        test(F_TABLE, .ep, "フォルダを親へ移すのは同じフォルダ扱いではない") {
            let (root, src, _) = pair()
            let inner = mkdir(src, "P/C")
            put(inner, "x.txt", "X")
            let r = transferItem(inner, into: src, move: true, keepBoth: false)
            expect(isDone(r, at: src.appendingPathComponent("C")), "結果 \(r)")
            expectEqual(tree(root)["src/C/x.txt"], "X")
            expectEqual(tree(root)["src/P/C"], nil)
        }
    }

    // MARK: - エラー (失敗した時は何も変わらない)

    static func errorCases() {
        func failsUnchanged(_ root: URL, _ what: String, _ op: () -> TransferOutcome) {
            let before = tree(root)
            let r = op()
            if case .failed = r {} else { expect(false, "\(what): 失敗になるはずが \(r)") }
            expectEqual(tree(root), before, "\(what): 失敗の後に変化")
        }
        for move in [false, true] {
            let verb = move ? "移動" : "コピー"
            test(F_ERR, .error, "書けない移し先 (\(verb))") {
                let (root, src, dst) = pair()
                let a = put(src, "a.txt", "A")
                chmod(dst.path, 0o555)
                failsUnchanged(root, verb) { transferItem(a, into: dst, move: move, keepBoth: true) }
                chmod(dst.path, 0o755)
            }
            test(F_ERR, .error, "移し先が無い (\(verb))") {
                let (root, src, _) = pair()
                let a = put(src, "a.txt", "A")
                failsUnchanged(root, verb) { transferItem(a, into: root.appendingPathComponent("none"), move: move, keepBoth: false) }
            }
            test(F_ERR, .error, "移し先がファイル (\(verb))") {
                let (root, src, dst) = pair()
                let a = put(src, "a.txt", "A")
                let file = put(dst, "file", "F")
                failsUnchanged(root, verb) { transferItem(a, into: file, move: move, keepBoth: true) }
            }
            test(F_ERR, .error, "元が無い (\(verb))") {
                let (root, src, dst) = pair()
                failsUnchanged(root, verb) { transferItem(src.appendingPathComponent("gone"), into: dst, move: move, keepBoth: false) }
            }
        }
        test(F_ERR, .error, "元のフォルダが書けない (同じボリュームの移動)") {
            let (root, src, dst) = pair()
            let a = put(src, "a.txt", "A")
            chmod(src.path, 0o555)
            failsUnchanged(root, "移動") { transferItem(a, into: dst, move: true, keepBoth: false) }
            chmod(src.path, 0o755)
        }
        test(F_ERR, .error, "読めないファイルのコピー") {
            let (root, src, dst) = pair()
            let a = put(src, "a.txt", "A")
            chmod(a.path, 0)
            failsUnchanged(root, "コピー") { transferItem(a, into: dst, move: false, keepBoth: false) }
            chmod(a.path, 0o644)
        }
        test(F_ERR, .error, "中に読めないファイルがあるフォルダのコピーは途中までのコピーを残さない") {
            let (root, src, dst) = pair()
            let folder = mkdir(src, "F")
            put(folder, "1.txt", "1"); put(folder, "3.txt", "3")
            let bad = put(folder, "2.txt", "2")
            chmod(bad.path, 0)
            failsUnchanged(root, "コピー") { transferItem(folder, into: dst, move: false, keepBoth: false) }
            chmod(bad.path, 0o644)
        }
        test(F_ERR, .ep, "中に読めないファイルがあるフォルダも同じボリュームなら移動できる") {
            let (root, src, dst) = pair()
            let folder = mkdir(src, "F")
            let bad = put(folder, "2.txt", "2")
            chmod(bad.path, 0)
            let r = transferItem(folder, into: dst, move: true, keepBoth: false)
            expect(isDone(r, at: dst.appendingPathComponent("F")), "結果 \(r)")
            chmod(dst.appendingPathComponent("F/2.txt").path, 0o644)
            expectEqual(tree(root), ["src": "<dir>", "dst": "<dir>", "dst/F": "<dir>", "dst/F/2.txt": "2"])
        }
        test(F_ERR, .bv, "番号は 9999 まで: 9999 が空いていれば置く・埋まっていれば失敗して何も作らない") {
            let (root, src, dst) = pair()
            let a = put(src, "a.txt", "NEW")
            put(dst, "a.txt", "1")
            for n in 2...9998 { fm.createFile(atPath: dst.appendingPathComponent("a \(n).txt").path, contents: Data("\(n)".utf8)) }
            let r = transferItem(a, into: dst, move: false, keepBoth: true)
            expect(isDone(r, at: dst.appendingPathComponent("a 9999.txt")), "9999 が空き: \(r)")
            let before = tree(root)
            expectEqual(transferItem(a, into: dst, move: false, keepBoth: true), .failed("空いている名前が見つかりません。"), "全部埋まった")
            expectEqual(tree(root), before, "番号切れの後に変化")
            expectEqual(transferItem(a, into: dst, move: true, keepBoth: true), .failed("空いている名前が見つかりません。"), "移動も")
            expectEqual(tree(root), before, "番号切れの移動の後に変化")
        }
        test(F_ERR, .bv, "番号を付けると 255 バイト: 253 バイトの名前は置ける・254 バイトは失敗して何も変えない", pinned: true) {
            for (len, ok) in [(253, true), (254, false), (255, false)] {
                let (root, src, dst) = pair()
                let name = String(repeating: "a", count: len - 4) + ".txt"
                let a = put(src, name, "NEW")
                put(dst, name, "OLD")
                let before = tree(root)
                let r = transferItem(a, into: dst, move: false, keepBoth: true)
                let numbered = String(repeating: "a", count: len - 4) + " 2.txt"
                if ok {
                    expect(isDone(r, at: dst.appendingPathComponent(numbered)), "\(len) バイト: \(r)")
                } else {
                    if case .failed = r {} else { expect(false, "\(len) バイト: 失敗するはずが \(r)") }
                    expectEqual(tree(root), before, "\(len) バイト: 変化")
                }
            }
        }
        test(F_ERR, .bv, "多バイト文字で 255 バイトを超える番号付きの名前", pinned: true) {
            let (root, src, dst) = pair()
            let name = String(repeating: "あ", count: 83) + ".txt"   // 249+4 = 253 バイト → 番号付きで 255
            let a = put(src, name, "NEW")
            put(dst, name, "OLD")
            let r = transferItem(a, into: dst, move: true, keepBoth: true)
            expect(isDone(r, at: dst.appendingPathComponent(String(repeating: "あ", count: 83) + " 2.txt")), "\(r)")
            expectEqual(tree(root)["dst/" + name], "OLD")
        }
        test(F_ERR, .bv, "numberedName の境目") {
            expectEqual(numberedName("a.txt", 2), "a 2.txt")
            expectEqual(numberedName("a.txt", 9999), "a 9999.txt")
            expectEqual(numberedName("a", 2), "a 2")
            expectEqual(numberedName(".txt", 2), ".txt 2")
            expectEqual(numberedName("a.", 2), "a. 2")
            expectEqual(numberedName("", 2), " 2")
            expectEqual(numberedName("a b.c d", 3), "a b.c d 3", "空白入りは拡張子とみなさない (現状仕様として固定)")
            expectEqual(numberedName("写真.JPG", 10), "写真 10.JPG")
        }
    }

    // MARK: - シンボリックリンク・ハードリンク

    static func linkCases() {
        for (move, keepBoth, name) in [(false, false, "dangling-copy"), (false, true, "dangling-copy-keep"),
                                       (true, false, "dangling-move"), (true, true, "dangling-move-keep")] {
            test(F_LINK, .error, "移し先に同じ名前の壊れたリンク: \(move ? "移動" : "コピー") keepBoth=\(keepBoth) (3 秒で終わる)") {
                expectEqual(runChild(name, timeout: 3), .passed)
            }
        }
        for keepBoth in [false, true] {
            test(F_LINK, .ep, "移し先に同じ名前の (生きた) リンク: keepBoth=\(keepBoth)") {
                let (root, src, dst) = pair()
                let a = put(src, "a.txt", "NEW")
                put(root, "target.txt", "T")
                symlink(root.appendingPathComponent("target.txt").path, dst.appendingPathComponent("a.txt").path)
                var want = tree(root)
                let r = transferItem(a, into: dst, move: false, keepBoth: keepBoth)
                if keepBoth {
                    expect(isDone(r, at: dst.appendingPathComponent("a 2.txt")), "\(r)")
                    want["dst/a 2.txt"] = "NEW"
                } else {
                    expectEqual(r, .skipped("同じ名前のものが既にあります。"))
                }
                expectEqual(tree(root), want, "リンクもリンク先も変わらない")
            }
        }
        test(F_LINK, .ep, "リンクをコピーするとリンクのまま (先をたどらない)") {
            let (root, src, dst) = pair()
            put(root, "target.txt", "T")
            let link = src.appendingPathComponent("l")
            symlink(root.appendingPathComponent("target.txt").path, link.path)
            let r = transferItem(link, into: dst, move: false, keepBoth: false)
            expect(isDone(r, at: dst.appendingPathComponent("l")), "\(r)")
            expectEqual(tree(root)["dst/l"], "-> " + root.appendingPathComponent("target.txt").path)
        }
        test(F_LINK, .ep, "ファイルへのリンクを、リンク先のあるフォルダへ移動できる (既にあると誤判定しない)") {
            let (root, src, dst) = pair()
            put(dst, "t.txt", "T")
            let link = src.appendingPathComponent("lnk")
            symlink(dst.appendingPathComponent("t.txt").path, link.path)
            let r = transferItem(link, into: dst, move: true, keepBoth: false)
            expect(isDone(r, at: dst.appendingPathComponent("lnk")), "結果 \(r)")
            expectEqual(tree(root)["dst/lnk"], "-> " + dst.appendingPathComponent("t.txt").path)
            expectEqual(tree(root)["src/lnk"], nil)
        }
        test(F_LINK, .ep, "フォルダへのリンクを、リンク先の下へコピーできる (リンクだけなので自分の中ではない)") {
            let (root, src, dst) = pair()
            let sub = mkdir(dst, "sub")
            let link = src.appendingPathComponent("dirlnk")
            symlink(dst.path, link.path)
            let r = transferItem(link, into: sub, move: false, keepBoth: false)
            expect(isDone(r, at: sub.appendingPathComponent("dirlnk")), "結果 \(r)")
            expectEqual(tree(root)["dst/sub/dirlnk"], "-> " + dst.path)
        }
        test(F_LINK, .ep, "リンクを、入っているフォルダをリンク経由で指して同じフォルダへ移動すると、既にあるとして何もしない") {
            let (root, src, dst) = pair()
            put(dst, "t.txt", "T")
            symlink(dst.appendingPathComponent("t.txt").path, src.appendingPathComponent("lnk").path)
            let srcAlias = root.appendingPathComponent("srcalias")
            symlink(src.path, srcAlias.path)
            let before = tree(root)
            let r = transferItem(srcAlias.appendingPathComponent("lnk"), into: src, move: true, keepBoth: true)
            expectEqual(r, .skipped("既にこのフォルダにあります。"))
            expectEqual(tree(root), before, "番号付きの複製を作らない")
        }
        test(F_LINK, .ep, "ハードリンクのコピーは別のファイルになる (元の中身は変わらない)") {
            let (root, src, dst) = pair()
            let a = put(src, "a.txt", "A")
            link(a.path, src.appendingPathComponent("b.txt").path)
            let r = transferItem(a, into: dst, move: false, keepBoth: false)
            expect(isDone(r, at: dst.appendingPathComponent("a.txt")), "\(r)")
            var s1 = stat(), s2 = stat()
            lstat(a.path, &s1); lstat(dst.appendingPathComponent("a.txt").path, &s2)
            expect(s1.st_ino != s2.st_ino, "コピーが同じ inode")
            expectEqual(Int(s1.st_nlink), 2, "元のリンク数")
            try! "CHANGED".write(to: dst.appendingPathComponent("a.txt"), atomically: false, encoding: .utf8)
            expectEqual(tree(root)["src/a.txt"], "A")
            expectEqual(tree(root)["src/b.txt"], "A")
        }
    }

    // MARK: - セキュリティ (自分の中への断りを迂回できない)

    static func securityCases() {
        let F = "自分の中への断り"
        for move in [false, true] {
            test(F, .security, "\(move ? "移動" : "コピー"): .. ・リンク・大文字小文字・正規化・末尾の / ・// で迂回できない") {
                let (root, src, _) = pair()
                let nfd = "Cafe\u{301}", nfc = "Caf\u{E9}"
                let folder = mkdir(src, nfd)
                put(folder, "sub/x.txt", "X")
                let alias = root.appendingPathComponent("alias")
                symlink(folder.appendingPathComponent("sub").path, alias.path)
                let before = tree(root)
                let targets: [(String, URL)] = [
                    ("..", URL(fileURLWithPath: folder.path + "/sub/../sub")),
                    ("リンク", alias),
                    ("大文字", URL(fileURLWithPath: src.path + "/" + nfd.uppercased() + "/SUB")),
                    ("合成形", URL(fileURLWithPath: src.path + "/" + nfc + "/sub")),
                    ("末尾 /", URL(fileURLWithPath: folder.path + "/sub/")),
                    ("//", URL(fileURLWithPath: folder.path + "//sub")),
                    ("./", URL(fileURLWithPath: folder.path + "/./sub")),
                    ("自分そのもの (末尾 /)", URL(fileURLWithPath: folder.path + "/")),
                ]
                for (what, t) in targets {
                    let r = transferItem(folder, into: t, move: move, keepBoth: true)
                    expectEqual(r, .failed("フォルダをそれ自身の中へは\(move ? "移動" : "コピー")できません。"), what)
                }
                let viaSlash = transferItem(URL(fileURLWithPath: folder.path + "/"), into: folder.appendingPathComponent("sub"), move: move, keepBoth: true)
                expectEqual(viaSlash, .failed("フォルダをそれ自身の中へは\(move ? "移動" : "コピー")できません。"), "元の末尾 /")
                // 元の側の書き方を変える (ミューテーションテストで見つけた穴): 親をリンク経由・大文字・.. で指す
                let srcAlias = root.appendingPathComponent("srcalias")
                symlink(src.path, srcAlias.path)
                let srcForms: [(String, URL)] = [
                    ("元を親のリンク経由で", srcAlias.appendingPathComponent(nfd)),
                    ("元を大文字で", URL(fileURLWithPath: src.path.uppercased() + "/" + nfd.uppercased())),
                    ("元を .. 経由で", URL(fileURLWithPath: src.path + "/" + nfd + "/sub/../../" + nfd)),
                ]
                for (what, s) in srcForms {
                    expectEqual(transferItem(s, into: folder.appendingPathComponent("sub"), move: move, keepBoth: true),
                                .failed("フォルダをそれ自身の中へは\(move ? "移動" : "コピー")できません。"), what)
                }
                try? fm.removeItem(at: srcAlias)
                expectEqual(tree(root), before, "断った後も変わらない")
            }
        }
        test(F, .security, "名前に .. や改行・引用符があっても移し先の外に出ない") {
            let (root, src, dst) = pair()
            for n in ["..a", "a..", "'; touch PWNED '", "a\nb", "$(x)", "-rf", "~"] {
                let s = put(src, n, n)
                let r = transferItem(s, into: dst, move: false, keepBoth: false)
                expect(isDone(r, at: dst.appendingPathComponent(n)), "\(n.debugDescription): \(r)")
            }
            expectEqual(Set(tree(root).keys.filter { !$0.hasPrefix("src") && !$0.hasPrefix("dst") }), [], "外にできた物")
        }
    }

    // MARK: - 並行 (調べてから置くまでの間に同じ名前ができる)

    static func concurrencyCase() {
        for move in [false, true] {
        // 移動は FileManager.moveItem が「調べてから rename(2)」で、rename は移し先を置き換えるため、その間に同名ができると上書きする
        test("コピー・移動の並行", .concurrency, "別のスレッドが同じ名前を作っても上書きしない (\(move ? "移動" : "コピー"))") {
            var r = SplitMix64(state: fuzzSeed &+ 21)
            var raceWon = 0, raceLost = 0
            for i in 0..<fuzzN(400) {
                let (root, src, dst) = pair()
                let body = "SRC-\(i)-" + String(repeating: "x", count: 64)
                let a = put(src, "r.txt", body)
                let keepBoth = i % 2 == 1
                let spin = r.int(3000)
                let go = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
                var created = false
                let target = dst.appendingPathComponent("r.txt").path
                Thread {
                    go.wait()
                    var x = 0
                    for k in 0..<spin { x &+= k }
                    if x == -1 { print("") }
                    let fd = open(target, O_WRONLY | O_CREAT | O_EXCL, 0o644)
                    if fd >= 0 {
                        created = true
                        _ = "RACER".withCString { write(fd, $0, 5) }
                        close(fd)
                    }
                    done.signal()
                }.start()
                go.signal()
                let out = transferItem(a, into: dst, move: move, keepBoth: keepBoth)
                done.wait()
                let t = tree(root)
                if created {
                    raceWon += 1
                    expectEqual(t["dst/r.txt"], "RACER", "#\(i) 先にできた方が上書きされた (結果 \(out))")
                    switch out {
                    case .done(let u): expect(u.lastPathComponent != "r.txt" && t["dst/" + u.lastPathComponent] == body, "#\(i) 置いた場所 \(out)")
                    case .skipped: expect(!keepBoth && t["src/r.txt"] == body, "#\(i) 飛ばしたのに元が無い / keepBoth で飛ばした")
                    case .failed(let why): expect(false, "#\(i) 失敗 \(why)")
                    case .partial(let why): expect(false, "#\(i) 一部だけ \(why)")
                    }
                } else {
                    raceLost += 1
                    expect(isDone(out, at: dst.appendingPathComponent("r.txt")) && t["dst/r.txt"] == body, "#\(i) \(out)")
                }
                let copies = t.values.filter { $0 == body }.count
                expectEqual(copies, move ? 1 : (out.isDone ? 2 : 1), "#\(i) 中身の数")
                try? fm.removeItem(at: root)
            }
            print("  (並行 \(move ? "移動" : "コピー"): 割り込みが先 \(raceWon) 回 / 後 \(raceLost) 回)")
        }
        }
    }

    // MARK: - プロパティ (でたらめな操作の列で中身が失われない)

    static func contents(_ t: [String: String]) -> [String: Int] {
        var m: [String: Int] = [:]
        for v in t.values where v != "<dir>" && !v.hasPrefix("-> ") { m[v, default: 0] += 1 }
        return m
    }

    static func propertyCase() {
        test("コピー・移動・名前の変更の列", .property, "中身は失われず上書きされない (コピーした分だけ増える)") {
            var r = SplitMix64(state: fuzzSeed &+ 31)
            var stats: [String: Int] = [:]
            for run in 0..<fuzzN(60) {
                let root = freshDir("prop")
                var serial = 0
                func newFile(_ dir: URL, _ name: String) {
                    serial += 1
                    let fd = open(dir.path + "/" + name, O_WRONLY | O_CREAT | O_EXCL, 0o644)   // 同じ名前 (フォルダを含む) があれば作らない
                    if fd >= 0 { _ = "c\(run)-\(serial)".withCString { write(fd, $0, strlen($0)) }; close(fd) }
                }
                for d in ["d0", "d1", "d2/n", "d3"] { _ = mkdir(root, d) }
                let namePool = ["a.txt", "A.TXT", "b", "写真.jpg", "が", "か\u{3099}", "x 2.txt", "d1", "n"]
                for _ in 0..<6 { newFile(root.appendingPathComponent(r.pick(["d0", "d1", "d2", "d2/n", "d3"])), r.pick(namePool)) }
                for step in 0..<25 {
                    let t = tree(root)
                    let entries = t.keys.sorted()
                    guard !entries.isEmpty else { break }
                    let dirs = [""] + entries.filter { t[$0] == "<dir>" }
                    let srcRel = r.pick(entries)
                    let srcURL = root.appendingPathComponent(srcRel)
                    let before = contents(t)
                    var after: [String: Int]
                    let op = t.count < 150 ? r.int(3) : 1 + r.int(2)   // 大きくなりすぎたらコピーしない
                    var label = ""
                    if op < 2 {
                        let move = op == 1
                        let destRel = r.pick(dirs)
                        let dest = destRel.isEmpty ? root : root.appendingPathComponent(destRel)
                        let keep = r.chance(0.5)
                        let sub = contents(t.filter { $0.key == srcRel || $0.key.hasPrefix(srcRel + "/") })
                        let out = transferItem(srcURL, into: dest, move: move, keepBoth: keep)
                        let t2 = tree(root)
                        after = contents(t2)
                        var want = before
                        if !move, case .done = out { for (k, v) in sub { want[k, default: 0] += v } }
                        expect(after == want, "run \(run) step \(step) \(move ? "移動" : "コピー") \(srcRel) → \(destRel) keep=\(keep): \(out)")
                        switch out {
                        case .done(let u): expect(fm.fileExists(atPath: u.path) || (try? fm.destinationOfSymbolicLink(atPath: u.path)) != nil, "置いた場所が無い \(u.path)")
                        default: expect(t2 == t, "run \(run) step \(step) 失敗・飛ばしでフォルダが変わった: \(out)")
                        }
                        label = "\(move ? "move" : "copy"):" + "\(out)".components(separatedBy: "(")[0]
                    } else {
                        let out = renameInPlace(srcURL, to: r.pick(namePool + [srcRel.components(separatedBy: "/").last!.uppercased()]))
                        let t2 = tree(root)
                        after = contents(t2)
                        expect(after == before, "run \(run) step \(step) 名前の変更 \(srcRel): \(out)")
                        switch out {
                        case .renamed: break
                        default: expect(t2 == t, "名前を変えなかったのにフォルダが変わった: \(out)")
                        }
                        label = "rename:" + "\(out)".components(separatedBy: "(")[0]
                    }
                    stats[label, default: 0] += 1
                }
                try? fm.removeItem(at: root)
            }
            print("  (操作の列の内訳: \(stats.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")))")
        }
    }

    // MARK: - ファズ (でたらめな名前)

    static func fuzzCase() {
        test("コピー・移動のファズ", .fuzz, "上書き・消失が無く、結果が名前の衝突から期待されるとおり") {
            var r = SplitMix64(state: fuzzSeed &+ 41)
            let pieces = ["a", "A", "report", "REPORT", "が", "か\u{3099}", "é", "e\u{301}", "ß", "写真", "😀", " ", "-", "(1)", "'", "\"",
                          ".", "..", ".txt", ".TXT", ".tar.gz", ":", "\u{200B}", " 2", "\n"]
            func apfsKey(_ s: String) -> String { s.decomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil) }
            var counts: [String: Int] = [:]
            for i in 0..<fuzzN(1500) {
                let (root, src, dst) = pair()
                var name = (0..<(1 + r.int(4))).map { _ in r.pick(pieces) }.joined()
                if name == "." || name == ".." || name.utf8.count > 200 { name = "x" + name }
                let others = (0..<r.int(3)).map { _ in r.chance(0.5) ? r.pick([name.uppercased(), name.decomposedStringWithCanonicalMapping, name.precomposedStringWithCanonicalMapping, numberedName(name, 2)])
                                                                     : (0..<(1 + r.int(3))).map { _ in r.pick(pieces) }.joined() }
                    .filter { $0 != "." && $0 != ".." }
                var made: [String] = []
                for o in others where !made.contains(where: { apfsKey($0) == apfsKey(o) }) {
                    let fd = open(dst.path + "/" + o, O_WRONLY | O_CREAT | O_EXCL, 0o644)
                    if fd >= 0 { _ = "OLD-\(made.count)".withCString { write(fd, $0, strlen($0)) }; close(fd); made.append(o) }
                }
                let a = put(src, name, "NEW-\(i)")
                let move = r.chance(0.5), keep = r.chance(0.5)
                let before = tree(root)
                let out = transferItem(a, into: dst, move: move, keepBoth: keep)
                let after = tree(root)
                let conflict = made.contains { apfsKey($0) == apfsKey(name) }
                var want = contents(before)
                if !move, case .done = out { want["NEW-\(i)", default: 0] += 1 }
                expect(contents(after) == want, "#\(i) 中身 \(name.debugDescription) 既存 \(made.map { $0.debugDescription }): \(out)")
                for (k, v) in before where k.hasPrefix("dst/") { expect(after.first { apfsKey($0.key) == apfsKey(k) }?.value == v, "#\(i) 既存 \(k.debugDescription) が変わった") }
                switch (conflict, keep, out) {
                case (false, _, .done(let u)): expect(apfsKey(u.lastPathComponent) == apfsKey(name), "#\(i) 衝突なしなのに別名 \(u.lastPathComponent.debugDescription)")
                case (true, false, .skipped): break
                case (true, true, .done(let u)): expect(apfsKey(u.lastPathComponent) != apfsKey(name), "#\(i) 衝突ありで同名に置いた")
                default: expect(false, "#\(i) 衝突=\(conflict) keep=\(keep) で \(out) (\(name.debugDescription) 既存 \(made.map { $0.debugDescription }))")
                }
                counts["\(out)".components(separatedBy: "(")[0], default: 0] += 1
                try? fm.removeItem(at: root)
            }
            print("  (ファズの内訳: \(counts.sorted { $0.key < $1.key }))")
        }
        test("コピー・移動のファズ", .fuzz, "numberedName: 番号が入り、拡張子は残り、/ は増えない") {
            var r = SplitMix64(state: fuzzSeed &+ 51)
            let pieces = ["a", ".", "txt", "tar", "gz", " ", "写真", "😀", "..", "-", "2"]
            for _ in 0..<fuzzN(5000) {
                let name = (0..<r.int(6)).map { _ in r.pick(pieces) }.joined()
                let n = 2 + r.int(9998)
                let got = numberedName(name, n)
                expect(got != name, "\(name.debugDescription) が変わらない")
                expect(got.contains(" \(n)"), "\(name.debugDescription) → \(got.debugDescription) に番号が無い")
                expectEqual(got.utf8.count, name.utf8.count + 1 + String(n).count, "\(name.debugDescription) の長さ")
                expect(!got.contains("/"), "/ が入った")
                let ext = (name as NSString).pathExtension, base = (name as NSString).deletingPathExtension
                if !ext.isEmpty && !base.isEmpty { expectEqual((got as NSString).pathExtension, ext, "\(name.debugDescription) の拡張子") }
            }
        }
    }

    // MARK: - 別ボリューム (DS_XVOL があれば)

    static func crossVolumeCases() {
        let F = "別ボリュームへの移動"
        guard let vol = ProcessInfo.processInfo.environment["DS_XVOL"].flatMap({ $0.isEmpty ? nil : URL(fileURLWithPath: $0) }) else {
            print("  (DS_XVOL が無いので別ボリュームの検査は飛ばす)")
            return
        }
        // 前の検査の残り (書けないフォルダごと複製されている物を含む) を消す
        func clean() {
            for n in (try? fm.contentsOfDirectory(atPath: vol.path)) ?? [] where !n.hasPrefix(".") {
                let p = vol.appendingPathComponent(n)
                _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/chflags"), arguments: ["-R", "nouchg", p.path]).waitUntilExit()
                _ = try? Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["-R", "u+rwx", p.path]).waitUntilExit()
                try? fm.removeItem(at: p)
            }
        }
        test(F, .ep, "ファイル・フォルダを移せる (元は消え、先に同じ中身)") {
            clean()
            let (root, src, _) = pair()
            let a = put(src, "a.txt", "A")
            let folder = mkdir(src, "F")
            put(folder, "sub/x.txt", "X")
            expect(isDone(transferItem(a, into: vol, move: true, keepBoth: false), at: vol.appendingPathComponent("a.txt")), "ファイル")
            expect(isDone(transferItem(folder, into: vol, move: true, keepBoth: false), at: vol.appendingPathComponent("F")), "フォルダ")
            expectEqual(tree(root), ["src": "<dir>", "dst": "<dir>"])
            expectEqual(tree(vol).filter { !$0.key.hasPrefix(".") }, ["a.txt": "A", "F": "<dir>", "F/sub": "<dir>", "F/sub/x.txt": "X"])
        }
        test(F, .error, "ロックされたファイル (Finder の「ロック」= uchg) を含むフォルダ: 始めずに断り、元も移し先も変わらない") {
            clean()
            let (root, src, _) = pair()
            let folder = mkdir(src, "F")
            put(folder, "a.txt", "A")
            let locked = put(folder, "locked.txt", "L")
            chflags(locked.path, UInt32(UF_IMMUTABLE))
            let before = tree(root)
            let r = transferItem(folder, into: vol, move: true, keepBoth: false)
            chflags(locked.path, 0)
            if case .failed(let why) = r { expect(why.contains("locked.txt"), "消せない物の名前を出す: \(why)") } else { expect(false, "結果 \(r)") }
            expectEqual(tree(root), before, "元")
            expectEqual(tree(vol).filter { !$0.key.hasPrefix(".") }, [:], "移し先に残った物")
        }
        test(F, .error, "ロックされたファイルそのものを移す: 始めずに断り、元も移し先も変わらない") {
            clean()
            let (root, src, _) = pair()
            let locked = put(src, "locked.txt", "L")
            chflags(locked.path, UInt32(UF_IMMUTABLE))
            let before = tree(root)
            let r = transferItem(locked, into: vol, move: true, keepBoth: false)
            chflags(locked.path, 0)
            if case .failed = r {} else { expect(false, "結果 \(r)") }
            expectEqual(tree(root), before, "元")
            expectEqual(tree(vol).filter { !$0.key.hasPrefix(".") }, [:], "移し先に残った物")
        }
        test(F, .error, "移すフォルダ自体が書けない (中身を消せない): 始めずに断り、元も移し先も変わらない") {
            clean()
            let (root, src, _) = pair()
            let folder = mkdir(src, "F")
            put(folder, "a.txt", "A")
            chmod(folder.path, 0o555)
            let before = tree(root)
            let r = transferItem(folder, into: vol, move: true, keepBoth: false)
            chmod(folder.path, 0o755)
            if case .failed = r {} else { expect(false, "結果 \(r)") }
            expectEqual(tree(root), before, "元")
            expectEqual(tree(vol).filter { !$0.key.hasPrefix(".") }, [:], "移し先に残った物")
        }
        test(F, .error, "元のフォルダが書けない: 失敗したなら移し先に複製を残さない") {
            clean()
            let (root, src, _) = pair()
            let a = put(src, "a.txt", "A")
            chmod(src.path, 0o555)
            let before = tree(root)
            let r = transferItem(a, into: vol, move: true, keepBoth: false)
            chmod(src.path, 0o755)
            if case .failed = r {} else { expect(false, "結果 \(r)") }
            expectEqual(tree(root), before, "元")
            expectEqual(tree(vol).filter { !$0.key.hasPrefix(".") }, [:], "移し先に残った物")
        }
        test(F, .error, "書けないフォルダを含むフォルダ: 失敗したなら元は 1 つも消えていない (「元のファイルはそのまま」の知らせと合う)") {
            clean()
            let (root, src, _) = pair()
            let folder = mkdir(src, "F")
            put(folder, "z.txt", "Z")
            let sub = mkdir(folder, "sub")
            put(sub, "y.txt", "Y")
            chmod(sub.path, 0o555)
            let before = tree(root)
            let r = transferItem(folder, into: vol, move: true, keepBoth: false)
            chmod(sub.path, 0o755)
            if case .failed = r {
                expectEqual(tree(root), before, "元が途中まで消えた")
                expectEqual(tree(vol).filter { !$0.key.hasPrefix(".") }, [:], "移し先に残った物")
            } else {
                expect(false, "結果 \(r)")
            }
        }
        test(F, .error, "空きが足りない: 失敗して元はそのまま・移し先に残骸なし") {
            clean()
            let (root, src, _) = pair()
            let big = src.appendingPathComponent("big.bin")
            fm.createFile(atPath: big.path, contents: Data(repeating: 7, count: 12_000_000))
            let before = tree(root)
            let r = transferItem(big, into: vol, move: true, keepBoth: false)
            if case .failed = r {} else { expect(false, "結果 \(r)") }
            expectEqual(tree(root), before, "元")
            expectEqual(tree(vol).filter { !$0.key.hasPrefix(".") }, [:], "移し先")
        }
        clean()
    }
}

extension TransferOutcome {
    var isDone: Bool { if case .done = self { return true } else { return false } }
}
