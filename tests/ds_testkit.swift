// DownloadsShelf の検査 (shelf_logic_test / transfer_more_test / rename_more_test) が共通で使う道具。
// - 検査は「機能」と「種類」(同値分割・境界値・デシジョンテーブル・状態遷移・エラー・プロパティ・ファズ・セキュリティ・並行) で数え、
//   最後に表で出す
// - 失敗は「FAIL [機能/名前] 詳細」の 1 行で出す。tests/mutate_swift.py が元のソースで落ちる検査と比べるため、名前は固定の文字列にする
// - bug: を付けた検査は既知のバグ (正しい期待値で書いてあり、直るまで落ちる)。pinned: true は「現状仕様として固定」
// - ハングしうる物は runChild で自分自身を子プロセスとして起動し、時間切れなら殺して FAIL にする (検査全体は止まらない)
// - 乱数は SplitMix64 (FUZZ_SEED で種、FUZZ_N で回数。tests/rename_fuzz.swift と同じ決まり)

import Foundation

enum Kind: String, CaseIterable {
    case ep = "同値分割"
    case bv = "境界値"
    case table = "デシジョンテーブル"
    case state = "状態遷移"
    case error = "エラー"
    case property = "プロパティ"
    case fuzz = "ファズ"
    case security = "セキュリティ"
    case concurrency = "並行"
}

final class TestRun {
    static var current: (id: String, problems: [String])?
    static var stats: [String: [Kind: (n: Int, failed: Int)]] = [:]
    static var featureOrder: [String] = []
    static var failures: [String] = []
    static var knownBugFailures: [String] = []
    static var unexpectedPasses: [String] = []   // 既知のバグとして書いたのに通った (直った・再現しない)
    static var pinnedCount = 0
}

// 1 件の検査。中で expect を何度呼んでもよい。1 つでも外れればこの検査は失敗
func test(_ feature: String, _ kind: Kind, _ name: String, bug: String? = nil, pinned: Bool = false, _ body: () -> Void) {
    let id = "\(feature)/\(name)"
    TestRun.current = (id, [])
    body()
    let problems = TestRun.current!.problems
    TestRun.current = nil
    if TestRun.stats[feature] == nil { TestRun.featureOrder.append(feature) }
    var s = TestRun.stats[feature, default: [:]][kind, default: (0, 0)]
    s.n += 1
    if pinned { TestRun.pinnedCount += 1 }
    if !problems.isEmpty {
        s.failed += 1
        let tag = bug.map { " (既知のバグ \($0))" } ?? ""
        print("FAIL [\(id)]\(tag)\(pinned ? " 現状仕様として固定" : "")")
        for p in problems.prefix(5) { print("    - \(p)") }
        if problems.count > 5 { print("    - …ほか \(problems.count - 5) 件") }
        if bug != nil { TestRun.knownBugFailures.append(id) } else { TestRun.failures.append(id) }
    } else if let bug {
        print("NOTE [\(id)] 既知のバグ \(bug) として書いたが通った (直った?)")
        TestRun.unexpectedPasses.append(id)
    }
    TestRun.stats[feature, default: [:]][kind] = s
}

func expect(_ cond: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    guard !cond else { return }
    if TestRun.current == nil { fatalError("expect が test の外で呼ばれた (line \(line))") }
    TestRun.current!.problems.append("\(what()) (line \(line))")
}

func expectEqual<T: Equatable>(_ got: T, _ want: T, _ what: @autoclosure () -> String = "", line: Int = #line) {
    expect(got == want, "\(what()) 期待 \(String(reflecting: want)) / 実際 \(String(reflecting: got))", line: line)
}

// 最後に表を出して終了コードを決める。既知のバグも失敗として数える (直るまで赤のまま)
func finish(_ suite: String) -> Never {
    print("\n== \(suite): 機能別の検査数 (失敗数) ==")
    var total = 0, failed = 0
    for f in TestRun.featureOrder {
        let row = Kind.allCases.compactMap { k -> String? in
            guard let s = TestRun.stats[f]?[k] else { return nil }
            total += s.n; failed += s.failed
            return "\(k.rawValue) \(s.n)" + (s.failed > 0 ? " (\(s.failed))" : "")
        }.joined(separator: ", ")
        print("  \(f): \(row)")
    }
    print("\(suite): \(total) 件中 \(failed) 件失敗 (うち既知のバグ \(TestRun.knownBugFailures.count) 件、現状仕様として固定 \(TestRun.pinnedCount) 件)")
    exit(failed == 0 ? 0 : 1)
}

// MARK: - 乱数

struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    mutating func pick<T>(_ a: [T]) -> T { a[int(a.count)] }
    mutating func chance(_ p: Double) -> Bool { Double(next() % 1_000_000) / 1_000_000 < p }
}

let fuzzEnv = ProcessInfo.processInfo.environment
func fuzzN(_ fallback: Int) -> Int { Int(fuzzEnv["FUZZ_N"] ?? "") ?? fallback }
let fuzzSeed = UInt64(fuzzEnv["FUZZ_SEED"] ?? "") ?? 1

// MARK: - 一時フォルダ (検査はこの中だけで行う)

let fm = FileManager.default
let testRoot: URL = {
    let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ds-test-\(getpid())-\(UUID().uuidString)")
    try! fm.createDirectory(at: u, withIntermediateDirectories: true)
    // /var → /private/var のような置き換えで、比較するパスが食い違わないように実際のパスにする
    return u.resolvingSymlinksInPath()
}()

// 新しい空の一時フォルダ
func freshDir(_ label: String = "t") -> URL {
    let u = testRoot.appendingPathComponent("\(label)-\(UUID().uuidString.prefix(8))")
    try! fm.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

// 後片付け。chmod で書けなくした所も戻してから消す
func removeTestRoot() {
    _ = try? Process.run(URL(fileURLWithPath: "/bin/chmod"), arguments: ["-R", "u+rwx", testRoot.path]).waitUntilExit()
    try? fm.removeItem(at: testRoot)
}

@discardableResult
func put(_ dir: URL, _ name: String, _ body: String) -> URL {
    let u = dir.appendingPathComponent(name)
    try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! body.write(to: u, atomically: false, encoding: .utf8)
    return u
}

func mkdir(_ dir: URL, _ name: String) -> URL {
    let u = dir.appendingPathComponent(name)
    try! fm.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

func readText(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }

// フォルダの中身を (相対パス → 中身) で。フォルダは "<dir>"、シンボリックリンクは "-> 先"。リンクはたどらない
func tree(_ dir: URL) -> [String: String] {
    var out: [String: String] = [:]
    func walk(_ path: String, _ rel: String) {
        guard let d = opendir(path) else { return }
        var names: [String] = []
        while let e = readdir(d) {
            let name = withUnsafeBytes(of: e.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(e.pointee.d_namlen)), as: UTF8.self)
            }
            if name != "." && name != ".." { names.append(name) }
        }
        closedir(d)
        for name in names {
            let p = path + "/" + name, r = rel.isEmpty ? name : rel + "/" + name
            var st = stat()
            guard lstat(p, &st) == 0 else { continue }
            switch st.st_mode & S_IFMT {
            case S_IFDIR: out[r] = "<dir>"; walk(p, r)
            case S_IFLNK:
                var buf = [Int8](repeating: 0, count: 1025)
                let n = readlink(p, &buf, 1024)
                out[r] = "-> " + String(decoding: buf.prefix(max(n, 0)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            default:
                let fd = open(p, O_RDONLY)
                if fd < 0 { out[r] = "<unreadable>"; continue }
                var data = [UInt8](), buf = [UInt8](repeating: 0, count: 4096)
                while true { let n = read(fd, &buf, buf.count); if n <= 0 { break }; data += buf.prefix(n) }
                close(fd)
                out[r] = String(decoding: data, as: UTF8.self)
            }
        }
    }
    walk(dir.path, "")
    return out
}

// 置いた場所の比較はパスで (フォルダの URL は末尾の / の有無で == にならない)
func isDone(_ r: TransferOutcome, at u: URL) -> Bool {
    if case .done(let got) = r { return got.path == u.path }
    return false
}

// MARK: - 子プロセス (ハングしうる検査)

// 子として呼ばれた時の入口。main の最初で呼ぶ。cases[name] を実行し、true なら 0 で終わる
func runAsChildIfRequested(_ cases: [String: () -> Bool]) {
    setvbuf(stdout, nil, _IOLBF, 0)   // 途中で落ちても、そこまでの出力が残るように
    let args = CommandLine.arguments
    guard args.count >= 3, args[1] == "--child" else { return }
    guard let body = cases[args[2]] else { print("子の検査 \(args[2]) が無い"); exit(3) }
    let ok = body()
    removeTestRoot()
    exit(ok ? 0 : 1)
}

enum ChildResult: Equatable { case passed, failed(String), timedOut }

// 自分自身を子プロセスで起動して name の検査を回す。timeout 秒で終わらなければ SIGKILL して timedOut
func runChild(_ name: String, timeout: Double) -> ChildResult {
    let p = Process()
    p.executableURL = Bundle.main.executableURL!
    p.arguments = ["--child", name]
    let out = testRoot.appendingPathComponent("child-\(UUID().uuidString).log")
    fm.createFile(atPath: out.path, contents: nil)
    let h = try! FileHandle(forWritingTo: out)
    p.standardOutput = h
    p.standardError = h
    try! p.run()
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { usleep(10_000) }
    if p.isRunning {
        kill(p.processIdentifier, SIGKILL)
        p.waitUntilExit()
        try? h.close()
        return .timedOut
    }
    try? h.close()
    let log = (try? String(contentsOf: out, encoding: .utf8)) ?? ""
    return p.terminationStatus == 0 ? .passed : .failed("終了コード \(p.terminationStatus): \(log.trimmingCharacters(in: .whitespacesAndNewlines))")
}
