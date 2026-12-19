// FortiVPNCore のテスト用の小さな枠組み (XCTest はコマンドラインツールだけでは使えないため自前)。
// 結果は 1 件 1 行で出す: "RESULT<TAB>PASS|FAIL<TAB>機能<TAB>種類<TAB>名前"。tests/mutate.py もこれを読む。
import Foundation

enum Kind: String, CaseIterable {
    case ep = "同値分割"
    case bv = "境界値"
    case table = "デシジョンテーブル"
    case state = "状態遷移"
    case error = "異常系"
    case prop = "性質"
    case fuzz = "ファズ"
    case security = "セキュリティ"
}

final class T {
    var failures: [String] = []
    func fail(_ msg: String, line: Int = #line) { failures.append("L\(line): \(msg)") }
    func eq<V: Equatable>(_ actual: V, _ expected: V, _ msg: String = "", line: Int = #line) {
        if actual != expected { fail("\(msg) 期待 \(String(reflecting: expected)) / 実際 \(String(reflecting: actual))", line: line) }
    }
    func ok(_ cond: Bool, _ msg: String, line: Int = #line) { if !cond { fail(msg, line: line) } }
}

struct TestCase {
    let feature: String
    let kind: Kind
    let name: String
    let body: (T) -> Void
}

var allTests: [TestCase] = []

/// pinned: 仕様が決まっていない所を「今の動き」で固定したもの (名前に「現状仕様として固定」を付ける)
/// defect: 正しい期待値で書いた欠陥のテスト (直るまで落ちる)。記号 (B3 など) を名前に付ける
func test(_ feature: String, _ kind: Kind, _ name: String, pinned: Bool = false, defect: String? = nil, _ body: @escaping (T) -> Void) {
    var n = name
    if pinned { n += " [現状仕様として固定]" }
    if let d = defect { n += " [欠陥 \(d)]" }
    allTests.append(TestCase(feature: feature, kind: kind, name: n, body: body))
}

// MARK: 再現できる乱数 (FUZZ_SEED / FUZZ_N)

struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

let env = ProcessInfo.processInfo.environment
let fuzzSeed = UInt64(env["FUZZ_SEED"] ?? "") ?? 20261219
let fuzzN = Int(env["FUZZ_N"] ?? "") ?? 500
/// 外のコマンド (osascript / sh) を呼ぶ性質テストの回数。重いので別に絞れるようにする
let shellN = Int(env["SHELL_N"] ?? "") ?? 40

func rng(_ salt: UInt64) -> SplitMix64 { SplitMix64(state: fuzzSeed ^ (salt &* 0x1000_0000_01B3)) }

func randomString<G: RandomNumberGenerator>(_ g: inout G, pool: [Character], maxLen: Int) -> String {
    let n = Int.random(in: 0...maxLen, using: &g)
    return String((0..<n).map { _ in pool.randomElement(using: &g)! })
}

// MARK: 外のコマンド

@discardableResult
func run(_ exe: String, _ args: [String], stdin: Data? = nil) -> (status: Int32, out: Data, err: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let o = Pipe(), e = Pipe(), i = Pipe()
    p.standardOutput = o
    p.standardError = e
    p.standardInput = i
    do { try p.run() } catch { return (-1, Data(), "\(error)") }
    if let stdin { i.fileHandleForWriting.write(stdin) }
    try? i.fileHandleForWriting.close()
    let out = o.fileHandleForReading.readDataToEndOfFile()
    let err = e.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, out, String(decoding: err, as: UTF8.self))
}

func tempDir() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("fortivpn-core-test-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

// MARK: 実行と集計

func runAll() -> Int32 {
    let filter = env["TEST_FILTER"]
    var failed: [(TestCase, [String])] = []
    var counts: [String: [Kind: (pass: Int, fail: Int)]] = [:]
    for tc in allTests where filter.map({ tc.name.contains($0) || tc.feature.contains($0) }) ?? true {
        let t = T()
        tc.body(t)
        let pass = t.failures.isEmpty
        print("RESULT\t\(pass ? "PASS" : "FAIL")\t\(tc.feature)\t\(tc.kind.rawValue)\t\(tc.name)")
        var c = counts[tc.feature, default: [:]][tc.kind, default: (0, 0)]
        if pass { c.pass += 1 } else { c.fail += 1; failed.append((tc, t.failures)) }
        counts[tc.feature, default: [:]][tc.kind] = c
    }
    print("\n== 機能 × 種類 (成功/失敗) ==")
    for f in counts.keys.sorted() {
        let row = Kind.allCases.compactMap { k in counts[f]![k].map { "\(k.rawValue) \($0.pass)/\($0.fail)" } }
        print("  \(f): " + row.joined(separator: ", "))
    }
    if !failed.isEmpty {
        print("\n== 失敗 ==")
        for (tc, msgs) in failed {
            print("✗ [\(tc.feature)/\(tc.kind.rawValue)] \(tc.name)")
            for m in msgs.prefix(5) { print("    \(m)") }
            if msgs.count > 5 { print("    … ほか \(msgs.count - 5) 件") }
        }
    }
    let total = counts.values.flatMap(\.values).reduce(0) { $0 + $1.pass + $1.fail }
    print("\n合計 \(total) 件 / 失敗 \(failed.count) 件 (FUZZ_SEED=\(fuzzSeed) FUZZ_N=\(fuzzN) SHELL_N=\(shellN))")
    return failed.isEmpty ? 0 : 1
}
