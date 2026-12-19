// DownloadsShelf のコピー・移動 (downloads-shelf/TransferFiles.swift の transferItem) の検査。
// 一時フォルダの中だけで、次を確かめる:
//   1. どの場合も上書きしない (移し先に元からあったものは中身が変わらない)
//   2. 消えない: コピーなら元が残る、移動なら元が消えて先に同じ中身がある。断った・飛ばした時は何も変わらない
//   3. 同名がある時、keepBoth なら「名前 2.拡張子」… に置き、そうでなければ飛ばす
//   4. 同じフォルダへの移動は何もしない。フォルダを自分の中へは断る。大文字小文字だけ違う名前も同名として扱う
// tests/run.sh がビルドして回す。

import Foundation

var failures = 0
var checks = 0
func check(_ cond: Bool, _ what: String, file: String = #file, line: Int = #line) {
    checks += 1
    if !cond { failures += 1; print("FAIL \(what) (line \(line))") }
}

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("transfer_test-\(UUID().uuidString)")

func fresh() -> (src: URL, dst: URL) {
    try? fm.removeItem(at: root)
    let src = root.appendingPathComponent("src"), dst = root.appendingPathComponent("dst")
    try! fm.createDirectory(at: src, withIntermediateDirectories: true)
    try! fm.createDirectory(at: dst, withIntermediateDirectories: true)
    return (src, dst)
}
@discardableResult
func put(_ dir: URL, _ name: String, _ body: String) -> URL {
    let u = dir.appendingPathComponent(name)
    try! body.write(to: u, atomically: false, encoding: .utf8)
    return u
}
// 置いた場所の比較はパスで (フォルダの URL は末尾の / の有無で == にならない)
func doneAt(_ r: TransferOutcome, _ u: URL) -> Bool {
    if case .done(let got) = r { return got.path == u.path }
    return false
}
func read(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }
func names(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }

@main
enum TransferTest {
    static func main() {
        // コピー: 元が残り、先に同じ中身
        do {
            let (src, dst) = fresh()
            let a = put(src, "a.txt", "A")
            let r = transferItem(a, into: dst, move: false, keepBoth: false)
            check(doneAt(r, dst.appendingPathComponent("a.txt")), "コピーの結果 \(r)")
            check(read(a) == "A", "コピー後も元が残る")
            check(read(dst.appendingPathComponent("a.txt")) == "A", "コピー先の中身")
        }

        // 移動: 元が消え、先に同じ中身
        do {
            let (src, dst) = fresh()
            let a = put(src, "a.txt", "A")
            let r = transferItem(a, into: dst, move: true, keepBoth: false)
            check(doneAt(r, dst.appendingPathComponent("a.txt")), "移動の結果 \(r)")
            check(!fm.fileExists(atPath: a.path), "移動後は元が無い")
            check(read(dst.appendingPathComponent("a.txt")) == "A", "移動先の中身")
        }

        // 同名あり・keepBoth なし: 飛ばして何も変えない (コピー・移動とも)
        for move in [false, true] {
            let (src, dst) = fresh()
            let a = put(src, "a.txt", "NEW")
            put(dst, "a.txt", "OLD")
            let r = transferItem(a, into: dst, move: move, keepBoth: false)
            if case .skipped = r {} else { check(false, "同名で飛ばす (move=\(move)) \(r)") }
            check(read(dst.appendingPathComponent("a.txt")) == "OLD", "上書きしない (move=\(move))")
            check(read(a) == "NEW", "元はそのまま (move=\(move))")
            check(names(dst) == ["a.txt"], "先に増えない (move=\(move))")
        }

        // 同名あり・keepBoth: 空いている番号の名前に置く。既存は変わらない
        for move in [false, true] {
            let (src, dst) = fresh()
            let a = put(src, "写真.jpg", "NEW")
            put(dst, "写真.jpg", "OLD1")
            put(dst, "写真 2.jpg", "OLD2")
            let r = transferItem(a, into: dst, move: move, keepBoth: true)
            check(doneAt(r, dst.appendingPathComponent("写真 3.jpg")), "番号は空いている所から (move=\(move)) \(r)")
            check(read(dst.appendingPathComponent("写真.jpg")) == "OLD1", "既存 1 は不変 (move=\(move))")
            check(read(dst.appendingPathComponent("写真 2.jpg")) == "OLD2", "既存 2 は不変 (move=\(move))")
            check(read(dst.appendingPathComponent("写真 3.jpg")) == "NEW", "新しい方の中身 (move=\(move))")
            check(fm.fileExists(atPath: a.path) == !move, "元はコピーなら残る・移動なら消える (move=\(move))")
        }

        // 大文字小文字だけ違う名前は APFS では同じ名前。上書きせず同名として扱う
        do {
            let (src, dst) = fresh()
            let a = put(src, "Report.PDF", "NEW")
            put(dst, "report.pdf", "OLD")
            check(transferConflicts(a, into: dst), "大文字小文字違いを同名と判定")
            let r = transferItem(a, into: dst, move: true, keepBoth: true)
            check(doneAt(r, dst.appendingPathComponent("Report 2.PDF")), "大文字小文字違いは番号付きに \(r)")
            check(read(dst.appendingPathComponent("report.pdf")) == "OLD", "大文字小文字違いの既存は不変")
        }

        // 同じフォルダへの移動は何もしない。コピーなら番号付きの複製になる
        do {
            let (src, _) = fresh()
            let a = put(src, "a.txt", "A")
            let r = transferItem(a, into: src, move: true, keepBoth: true)
            if case .skipped = r {} else { check(false, "同じフォルダへの移動は飛ばす \(r)") }
            check(names(src) == ["a.txt"], "同じフォルダへの移動で増減しない")
            let c = transferItem(a, into: src, move: false, keepBoth: true)
            check(doneAt(c, src.appendingPathComponent("a 2.txt")), "同じフォルダへのコピーは複製 \(c)")
            check(read(src.appendingPathComponent("a 2.txt")) == "A", "複製の中身")
        }

        // フォルダ: 中身ごとコピー・移動。自分自身の中・自分の下へは断って何も変えない
        do {
            let (src, dst) = fresh()
            let folder = src.appendingPathComponent("folder")
            try! fm.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
            put(folder.appendingPathComponent("sub"), "x.txt", "X")
            for move in [false, true] {
                for target in [folder, folder.appendingPathComponent("sub")] {
                    let r = transferItem(folder, into: target, move: move, keepBoth: true)
                    if case .failed = r {} else { check(false, "自分の中へは断る (move=\(move), \(target.lastPathComponent)) \(r)") }
                }
            }
            check(names(folder) == ["sub"] && names(folder.appendingPathComponent("sub")) == ["x.txt"], "断った後も中身は不変")
            let c = transferItem(folder, into: dst, move: false, keepBoth: false)
            check(doneAt(c, dst.appendingPathComponent("folder")), "フォルダのコピー \(c)")
            check(read(dst.appendingPathComponent("folder/sub/x.txt")) == "X", "フォルダのコピーの中身")
            let m = transferItem(folder, into: dst, move: true, keepBoth: true)
            check(doneAt(m, dst.appendingPathComponent("folder 2")), "フォルダの移動は番号付き (拡張子なし) \(m)")
            check(!fm.fileExists(atPath: folder.path), "フォルダの移動後は元が無い")
            check(read(dst.appendingPathComponent("folder 2/sub/x.txt")) == "X", "フォルダの移動の中身")
        }

        // 元が無い (表示の後に消された): 失敗するだけで先に何も作らない
        do {
            let (src, dst) = fresh()
            let r = transferItem(src.appendingPathComponent("gone.txt"), into: dst, move: true, keepBoth: true)
            if case .failed = r {} else { check(false, "元が無い時は失敗 \(r)") }
            check(names(dst).isEmpty, "元が無い時は先に何も作らない")
        }

        // 番号の付け方
        check(numberedName("a.txt", 2) == "a 2.txt", "拡張子あり")
        check(numberedName("folder", 3) == "folder 3", "拡張子なし")
        check(numberedName("x.tar.gz", 2) == "x.tar 2.gz", "二重拡張子は最後だけ")
        check(numberedName(".hidden", 2) == ".hidden 2", "先頭が . の名前")

        print("transfer: \(checks) 件中 \(failures) 件失敗")
        try? fm.removeItem(at: root)
        exit(failures == 0 ? 0 : 1)
    }
}
