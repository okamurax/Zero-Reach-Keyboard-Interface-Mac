// DownloadsShelf の名前の変更 (downloads-shelf/RenameFile.swift) の追加の検査。tests/rename_fuzz.swift の続き。
// - 名前の決まり (renameInvalidReason) の同値分割・境界値 (255 バイト、制御文字の端、判定の順)
// - renameInPlace: 変えた・同じ名前・使えない名前・ENOENT・EACCES・同名あり・大文字小文字/正規化だけの変更、
//   フォルダ (空のフォルダへの付け替えで中身を消さない)・シンボリックリンク・ハードリンク。失敗した時は何も変わらないことまで
// - isSameFile の同値分割
// - 並行: 変える直前に同じ名前ができても上書きしない
// - ファズ: 元がファイル・フォルダ・リンク (生きた/壊れた)・隠しファイル名・ハードリンクの時も、消えない・上書きしない・
//   変えなかった時は何も変わらない (tests/rename_fuzz.swift は元が普通のファイルだけ)
// ファイルは TMPDIR の下の一時フォルダの中だけで触る。乱数は FUZZ_N / FUZZ_SEED。
// ビルド: swiftc -O -parse-as-library downloads-shelf/RenameFile.swift downloads-shelf/TransferFiles.swift tests/ds_testkit.swift tests/rename_more_test.swift

import Foundation

let F_RULE = "名前の決まり"
let F_REN = "名前の変更"

@main
enum RenameMoreTest {
    static func main() {
        runAsChildIfRequested([:])
        ruleTests()
        renameTests()
        sameFileTests()
        concurrencyTest()
        kindsFuzz()
        exfatTests()
        removeTestRoot()
        finish("rename_more")
    }

    // MARK: - RENAME_EXCL に対応しないボリューム (DS_EXFAT に exFAT の場所があれば)

    static func exfatTests() {
        guard let vol = ProcessInfo.processInfo.environment["DS_EXFAT"].flatMap({ $0.isEmpty ? nil : URL(fileURLWithPath: $0) }) else {
            print("  (DS_EXFAT が無いので exFAT の検査は飛ばす)")
            return
        }
        func dir(_ name: String) -> URL { mkdir(vol, name) }
        test(F_REN, .ep, "exFAT: ファイルとフォルダの名前を変えられる。大文字小文字だけの違いも") {
            let d = dir("ok")
            let a = put(d, "a.txt", "A")
            expectEqual(renameInPlace(a, to: "b.txt"), .renamed(d.appendingPathComponent("b.txt")))
            expectEqual(renameInPlace(d.appendingPathComponent("b.txt"), to: "B.txt"), .renamed(d.appendingPathComponent("B.txt")))
            put(mkdir(d, "x"), "in.txt", "I")
            let y = d.appendingPathComponent("y")   // できてから作ると末尾に / が付いて比べられない
            expectEqual(renameInPlace(d.appendingPathComponent("x"), to: "y"), .renamed(y))
            expectEqual(tree(d).filter { !$0.key.contains("._") }, ["B.txt": "A", "y": tree(d)["y"] ?? "無い", "y/in.txt": "I"])
        }
        test(F_REN, .error, "exFAT: 同じ名前があれば上書きしない (書き方違い・フォルダも)。元が無ければ ENOENT") {
            let d = dir("ng")
            let a = put(d, "a.txt", "A")
            put(d, "b.txt", "B")
            let x = mkdir(d, "x")
            _ = mkdir(d, "y")
            let before = tree(d)
            for n in ["b.txt", "B.TXT", "y"] { expectEqual(renameInPlace(a, to: n), .failed("同じ名前のファイルが既にあります。"), n) }
            expectEqual(renameInPlace(x, to: "y"), .failed("同じ名前のファイルが既にあります。"), "空のフォルダ")
            expectEqual(renameInPlace(d.appendingPathComponent("gone"), to: "z"), .failed(String(cString: strerror(ENOENT))))
            expectEqual(tree(d), before)
        }
    }

    // MARK: - 名前の決まり

    static func ruleTests() {
        let empty = "名前が空です。", sep = "「/」と「:」は使えません。", dot = "「.」で始まる名前は隠しファイルになるため使えません。"
        let ctrl = "改行などの制御文字は使えません。", long = "名前が長すぎます。"
        test(F_RULE, .ep, "使える名前・使えない名前の代表") {
            let rows: [(String, String?)] = [
                ("a.txt", nil), ("写真 2024.jpg", nil), ("a b", nil), ("x.", nil), ("..a", dot), ("a..", nil), ("😀", nil),
                ("", empty), ("a/b", sep), ("a:b", sep), ("/", sep), (":", sep), (".x", dot), (".", dot), ("..", dot),
                ("a\nb", ctrl), ("a\rb", ctrl), ("\t", ctrl), ("a\u{0}b", ctrl), ("a\u{1B}b", ctrl), ("a\u{7F}", ctrl),
            ]
            for (n, want) in rows { expectEqual(renameInvalidReason(n), want, n.debugDescription) }
        }
        test(F_RULE, .bv, "制御文字の端 (0x1F / 0x20 / 0x7E / 0x7F / 0x80)") {
            expectEqual(renameInvalidReason("a\u{1F}"), ctrl)
            expectEqual(renameInvalidReason("a\u{20}"), nil)
            expectEqual(renameInvalidReason("a\u{7E}"), nil)
            expectEqual(renameInvalidReason("a\u{7F}"), ctrl)
        }
        test(F_RULE, .bv, "C1 制御文字・行区切りは通す", pinned: true) {
            expectEqual(renameInvalidReason("a\u{80}b"), nil, "U+0080")
            expectEqual(renameInvalidReason("a\u{85}b"), nil, "U+0085 NEL")
            expectEqual(renameInvalidReason("a\u{9B}b"), nil, "U+009B CSI")
            expectEqual(renameInvalidReason("a\u{2028}b"), nil, "U+2028")
            expectEqual(renameInvalidReason("a\u{202E}b"), nil, "U+202E 右から左")
        }
        test(F_RULE, .bv, "255 バイトの境目 (1 / 2 / 3 / 4 バイト文字)") {
            expectEqual(renameInvalidReason(String(repeating: "a", count: 255)), nil)
            expectEqual(renameInvalidReason(String(repeating: "a", count: 256)), long)
            expectEqual(renameInvalidReason(String(repeating: "é", count: 127) + "a"), nil, "2×127+1 = 255")
            expectEqual(renameInvalidReason(String(repeating: "é", count: 128)), long, "256")
            expectEqual(renameInvalidReason(String(repeating: "あ", count: 85)), nil, "3×85 = 255")
            expectEqual(renameInvalidReason(String(repeating: "あ", count: 85) + "a"), long, "256")
            expectEqual(renameInvalidReason(String(repeating: "😀", count: 63) + "abc"), nil, "4×63+3 = 255")
            expectEqual(renameInvalidReason(String(repeating: "😀", count: 64)), long, "256")
        }
        test(F_RULE, .ep, "判定の順 (空 → 区切り → 先頭の . → 制御文字 → 長さ)") {
            expectEqual(renameInvalidReason(".a/b"), sep)
            expectEqual(renameInvalidReason(".\n"), dot)
            expectEqual(renameInvalidReason("\n" + String(repeating: "a", count: 300)), ctrl)
            expectEqual(renameInvalidReason("/" + String(repeating: "a", count: 300)), sep)
        }
        test(F_RULE, .bv, "分解形にすると 255 バイトを超える名前は、合成形の長さで判定する", pinned: true) {
            // 「が」(3 バイト) ×85 = 255 は通るが、ディスク上の分解形は 6 バイト ×85 = 510 バイト
            expectEqual(renameInvalidReason(String(repeating: "が", count: 85)), nil)
        }
    }

    // MARK: - renameInPlace

    static func renameTests() {
        func dir() -> URL { freshDir("ren") }
        test(F_REN, .ep, "変えた: 新しい場所を返し、中身はそのまま、元の名前は無い") {
            let d = dir()
            let a = put(d, "a.txt", "A")
            expectEqual(renameInPlace(a, to: "b.txt"), .renamed(d.appendingPathComponent("b.txt")))
            expectEqual(tree(d), ["b.txt": "A"])
        }
        test(F_REN, .ep, "同じ名前は何もしない (元が無くても)", pinned: true) {
            let d = dir()
            let a = put(d, "a.txt", "A")
            expectEqual(renameInPlace(a, to: "a.txt"), .unchanged)
            expectEqual(renameInPlace(d.appendingPathComponent("gone.txt"), to: "gone.txt"), .unchanged)
            expectEqual(tree(d), ["a.txt": "A"])
        }
        test(F_REN, .error, "使えない名前は何もしない") {
            let d = dir()
            let a = put(d, "a.txt", "A")
            for n in ["", "x/y", ".h", "a\nb", String(repeating: "a", count: 256)] {
                if case .rejected = renameInPlace(a, to: n) {} else { expect(false, "\(n.debugDescription) が rejected でない") }
            }
            expectEqual(tree(d), ["a.txt": "A"])
        }
        test(F_REN, .error, "元が無い (ENOENT)") {
            let d = dir()
            expectEqual(renameInPlace(d.appendingPathComponent("gone"), to: "x"), .failed(String(cString: strerror(ENOENT))))
            expectEqual(tree(d), [:])
        }
        test(F_REN, .error, "フォルダが書けない (EACCES)") {
            let d = dir()
            let a = put(d, "a.txt", "A")
            chmod(d.path, 0o555)
            let r = renameInPlace(a, to: "b.txt")
            chmod(d.path, 0o755)
            expectEqual(r, .failed(String(cString: strerror(EACCES))))
            expectEqual(tree(d), ["a.txt": "A"])
        }
        test(F_REN, .error, "同じ名前がある: 上書きしない (ファイル・フォルダ・壊れたリンク)") {
            let d = dir()
            let a = put(d, "a.txt", "A")
            put(d, "b.txt", "B")
            _ = mkdir(d, "dir")
            symlink(d.appendingPathComponent("nowhere").path, d.appendingPathComponent("dl").path)
            let before = tree(d)
            for n in ["b.txt", "B.TXT", "dir", "DIR", "dl"] {
                expectEqual(renameInPlace(a, to: n), .failed("同じ名前のファイルが既にあります。"), n)
            }
            expectEqual(tree(d), before)
        }
        test(F_REN, .error, "フォルダを空のフォルダの名前に変えても、空のフォルダを置き換えない") {
            let d = dir()
            let x = mkdir(d, "x")
            put(x, "in.txt", "I")
            _ = mkdir(d, "y")
            let before = tree(d)
            expectEqual(renameInPlace(x, to: "y"), .failed("同じ名前のファイルが既にあります。"))
            expectEqual(tree(d), before)
        }
        test(F_REN, .ep, "大文字小文字だけ・正規化だけの変更はできる") {
            let d = dir()
            let a = put(d, "report.pdf", "R")
            expectEqual(renameInPlace(a, to: "Report.PDF"), .renamed(d.appendingPathComponent("Report.PDF")))
            expectEqual(tree(d), ["Report.PDF": "R"])
            let fd = open(d.path + "/caf\u{E9}", O_WRONLY | O_CREAT | O_EXCL, 0o644); close(fd)
            if case .renamed = renameInPlace(URL(fileURLWithPath: d.path + "/caf\u{E9}"), to: "Cafe\u{301}") {} else { expect(false, "正規化+大文字") }
            expectEqual(Set(tree(d).keys.map { $0.precomposedStringWithCanonicalMapping }), ["Report.PDF", "Caf\u{E9}"])
        }
        test(F_REN, .ep, "フォルダの名前を変えても中身はそのまま") {
            let d = dir()
            let f = mkdir(d, "F")
            put(f, "sub/x.txt", "X")
            if case .renamed = renameInPlace(f, to: "G") {} else { expect(false, "変わらない") }
            expectEqual(tree(d), ["G": "<dir>", "G/sub": "<dir>", "G/sub/x.txt": "X"])
        }
        test(F_REN, .ep, "リンクはリンク自体の名前を変え、先は変えない (壊れたリンクも)") {
            let d = dir()
            put(d, "t.txt", "T")
            symlink(d.appendingPathComponent("t.txt").path, d.appendingPathComponent("l").path)
            symlink(d.appendingPathComponent("none").path, d.appendingPathComponent("dl").path)
            if case .renamed = renameInPlace(d.appendingPathComponent("l"), to: "l2") {} else { expect(false, "リンク") }
            if case .renamed = renameInPlace(d.appendingPathComponent("dl"), to: "dl2") {} else { expect(false, "壊れたリンク") }
            expectEqual(tree(d), ["t.txt": "T", "l2": "-> " + d.appendingPathComponent("t.txt").path, "dl2": "-> " + d.appendingPathComponent("none").path])
        }
        test(F_REN, .error, "リンクの名前をリンク先と同じ名前 (大文字違い) には変えない") {
            let d = dir()
            put(d, "t.txt", "T")
            symlink(d.appendingPathComponent("t.txt").path, d.appendingPathComponent("l").path)
            let before = tree(d)
            expectEqual(renameInPlace(d.appendingPathComponent("l"), to: "T.TXT"), .failed("同じ名前のファイルが既にあります。"))
            expectEqual(tree(d), before)
        }
        test(F_REN, .error, "ハードリンクの片方の名前にはできない (変えたと報告して何も変わらない、ではいけない)") {
            // a.txt と b.txt が同じ inode。isSameFile が true になり RENAME_EXCL 無しで rename(2) し、POSIX の決まりで何も起きないのに .renamed を返す
            let d = dir()
            let a = put(d, "a.txt", "A")
            link(a.path, d.appendingPathComponent("b.txt").path)
            let before = tree(d)
            let r = renameInPlace(a, to: "b.txt")
            expectEqual(r, .failed("同じ名前のファイルが既にあります。"))
            expectEqual(tree(d), before)
        }
        test(F_REN, .error, "隠しファイル (. 始まり) から普通の名前へは変えられる・普通から . 始まりへは断る") {
            let d = dir()
            let h = put(d, ".hidden", "H")
            expectEqual(renameInPlace(h, to: "shown"), .renamed(d.appendingPathComponent("shown")))
            if case .rejected = renameInPlace(d.appendingPathComponent("shown"), to: ".again") {} else { expect(false, "隠しへは断る") }
            expectEqual(tree(d), ["shown": "H"])
        }
        test(F_REN, .bv, "ちょうど 255 バイトの名前に変えられる・256 は断る") {
            let d = dir()
            let a = put(d, "a", "A")
            let n255 = String(repeating: "b", count: 255)
            expectEqual(renameInPlace(a, to: n255), .renamed(d.appendingPathComponent(n255)))
            if case .rejected = renameInPlace(d.appendingPathComponent(n255), to: n255 + "c") {} else { expect(false, "256 を断らない") }
            expectEqual(tree(d), [n255: "A"])
        }
        test(F_REN, .bv, "分解形にすると 255 バイトを超える名前 (が ×85) にも変えられる", pinned: true) {
            let d = dir()
            let a = put(d, "a", "A")
            let r = renameInPlace(a, to: String(repeating: "が", count: 85))
            if case .renamed = r {} else { expect(false, "結果 \(r)") }
            expectEqual(tree(d).map { $0.key.precomposedStringWithCanonicalMapping + "=" + $0.value }, [String(repeating: "が", count: 85) + "=A"])
        }
    }

    // MARK: - isSameFile

    static func sameFileTests() {
        test("同じファイルかの判定", .ep, "同じパス・大文字違い・ハードリンク・リンクと先・無い物") {
            let d = freshDir("same")
            let a = put(d, "a.txt", "A")
            let b = put(d, "b.txt", "A")
            link(a.path, d.appendingPathComponent("h.txt").path)
            symlink(a.path, d.appendingPathComponent("l").path)
            expect(isSameFile(a, a), "同じパス")
            expect(isSameFile(a, d.appendingPathComponent("A.TXT")), "大文字違い")
            expect(isSameFile(a, d.appendingPathComponent("h.txt")), "ハードリンク")
            expect(!isSameFile(a, b), "中身が同じ別ファイル")
            expect(!isSameFile(a, d.appendingPathComponent("l")), "リンクはリンク自体を見る")
            expect(!isSameFile(a, d.appendingPathComponent("none")), "無い")
            expect(!isSameFile(d.appendingPathComponent("none"), d.appendingPathComponent("none")), "両方無い")
        }
    }

    // MARK: - 並行

    static func concurrencyTest() {
        test(F_REN, .concurrency, "変える直前に別のスレッドが同じ名前を作っても上書きしない") {
            var r = SplitMix64(state: fuzzSeed &+ 61)
            var won = 0, lost = 0
            for i in 0..<fuzzN(400) {
                let d = freshDir("race")
                let a = put(d, "a.txt", "SRC-\(i)")
                let target = d.appendingPathComponent("b.txt").path
                let go = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
                var created = false
                let spin = r.int(3000)
                Thread {
                    go.wait()
                    var x = 0
                    for k in 0..<spin { x &+= k }
                    if x == -1 { print("") }
                    let fd = open(target, O_WRONLY | O_CREAT | O_EXCL, 0o644)
                    if fd >= 0 { created = true; _ = "RACER".withCString { write(fd, $0, 5) }; close(fd) }
                    done.signal()
                }.start()
                go.signal()
                let out = renameInPlace(a, to: "b.txt")
                done.wait()
                let t = tree(d)
                if created {
                    won += 1
                    expectEqual(t, ["a.txt": "SRC-\(i)", "b.txt": "RACER"], "#\(i) \(out)")
                    expectEqual(out, .failed("同じ名前のファイルが既にあります。"), "#\(i)")
                } else {
                    lost += 1
                    expectEqual(t, ["b.txt": "SRC-\(i)"], "#\(i) \(out)")
                }
                try? fm.removeItem(at: d)
            }
            print("  (名前の変更の並行: 割り込みが先 \(won) 回 / 後 \(lost) 回)")
        }
    }

    // MARK: - ファズ (元の種類を広げる)

    // 名前 → (種類, 中身・リンク先, inode)。lstat でたどらずに見る
    static func snapshot(_ d: URL) -> [String: String] {
        var out: [String: String] = [:]
        for (k, v) in tree(d) where !k.contains("/") {
            var st = stat()
            lstat(d.path + "/" + k, &st)
            out[k] = v + "#\(st.st_ino)"
        }
        return out
    }

    static func kindsFuzz() {
        test(F_REN, .fuzz, "元がファイル・フォルダ・リンク・隠し名・ハードリンクでも消えない・上書きしない") {
            var r = SplitMix64(state: fuzzSeed &+ 71)
            let pieces = ["a", "A", "report", "REPORT", "が", "か\u{3099}", "é", "e\u{301}", "写真", "😀", " ", "-", ".", "..", ".txt", ".TXT",
                          "/", ":", "\n", "\u{0}", "\u{200B}"]
            func apfsKey(_ s: String) -> String { s.decomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil) }
            var counts: [String: Int] = [:]
            for i in 0..<fuzzN(2000) {
                let d = freshDir("kf")
                var made: [String] = []
                func free(_ n: String) -> Bool {
                    !n.isEmpty && !n.contains("/") && !n.contains("\u{0}") && n != "." && n != ".." && n.utf8.count <= 255
                        && !made.contains { apfsKey($0) == apfsKey(n) }
                }
                func rname() -> String { (0..<(1 + r.int(3))).map { _ in r.pick(pieces) }.joined() }
                // 元の種類を選んで作る
                let kind = r.pick(["file", "folder", "link", "dangling", "hidden", "hardlink"])
                var src = kind == "hidden" ? "." + rname() : rname()
                if !free(src) { src = "s\(i)" }
                let sp = d.path + "/" + src
                switch kind {
                case "folder":
                    mkdir(sp, 0o755)
                    let fd = open(sp + "/inner", O_WRONLY | O_CREAT, 0o644); _ = "IN".withCString { write(fd, $0, 2) }; close(fd)
                case "link": symlink(d.path + "/target-\(i)", sp)
                case "dangling": symlink(d.path + "/none-\(i)", sp)
                default:
                    let fd = open(sp, O_WRONLY | O_CREAT | O_EXCL, 0o644); _ = "S\(i)".withCString { write(fd, $0, strlen($0)) }; close(fd)
                }
                made.append(src)
                if kind == "link" { let t = "target-\(i)"; let fd = open(d.path + "/" + t, O_WRONLY | O_CREAT, 0o644); close(fd); made.append(t) }
                if kind == "hardlink" { let h = "h\(i)"; link(sp, d.path + "/" + h); made.append(h) }
                for _ in 0..<r.int(3) {
                    let o = rname()
                    guard free(o) else { continue }
                    let fd = open(d.path + "/" + o, O_WRONLY | O_CREAT | O_EXCL, 0o644)
                    if fd >= 0 { _ = "O\(made.count)".withCString { write(fd, $0, strlen($0)) }; close(fd); made.append(o) }
                }
                let others = made.filter { $0 != src }
                var name = rname()
                switch r.int(5) {
                case 0 where !others.isEmpty: name = r.pick(others)
                case 1 where !others.isEmpty: name = r.pick(others).uppercased()
                case 2: name = src.uppercased()
                case 3: name = src.precomposedStringWithCanonicalMapping
                default: break
                }
                let before = snapshot(d)
                let out = renameInPlace(URL(fileURLWithPath: sp), to: name)
                let after = snapshot(d)
                // 消えない・上書きしない: 名前を除いた (種類, 中身, inode) の集まりが同じ
                expectEqual(after.values.sorted(), before.values.sorted(), "#\(i) \(kind) \(src.debugDescription) → \(name.debugDescription): \(out)")
                switch out {
                case .renamed:
                    // 変えたなら、元の名前 (正規化・大文字小文字違いを除く) は残っていない (B20 のハードリンクは別に検査)
                    if !(kind == "hardlink" && apfsKey(name) == apfsKey("h\(i)")) {
                        expect(after[src] == nil || apfsKey(name) == apfsKey(src), "#\(i) 変えたのに元の名前が残る \(src.debugDescription) → \(name.debugDescription)")
                    }
                default:
                    expect(after == before, "#\(i) 変えなかったのにフォルダが変わった \(out)")
                }
                counts["\(kind):" + "\(out)".components(separatedBy: "(")[0], default: 0] += 1
                try? fm.removeItem(at: d)
            }
            print("  (名前の変更のファズの内訳: \(counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")))")
        }
    }
}
