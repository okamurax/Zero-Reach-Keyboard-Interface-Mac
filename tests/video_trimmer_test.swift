// DownloadsShelf の動画の切り出し (downloads-shelf/VideoTrimmer.swift) の検査。
// 合成した動画 (30fps・12 秒・2 秒ごとにキーフレーム) を本物の書き出しに通し、残ったコマが元の何コマ目かまで確かめる。
// - キーフレームの時刻がプレーヤー・ffmpeg と同じ、画面に出る時刻になっている
// - 「書き出す」(1 範囲) と「範囲を消して書き出す」(2 範囲) で、範囲の外のコマが混ざらず、中のコマも欠けない
// ffmpeg (libx264 入り) が無ければ飛ばす。ファイルは TMPDIR の下の一時フォルダの中だけで触る。
// ビルド: swiftc -O -parse-as-library downloads-shelf/VideoTrimmer.swift downloads-shelf/TransferFiles.swift tests/ds_testkit.swift tests/video_trimmer_test.swift

import Foundation

let F_KEY = "キーフレーム", F_CUT = "切り出し"
let ffmpeg = "/opt/homebrew/bin/ffmpeg"

// ffmpeg を動かして標準出力を返す。失敗したら nil
func runFF(_ args: [String]) -> String? {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: ffmpeg)
    p.arguments = ["-v", "error", "-y"] + args
    p.standardOutput = out
    p.standardInput = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
}

// 全部のコマの中身の印 (再エンコードしないので、同じコマなら元と同じになる)
func frameHashes(_ url: URL) -> [String] {
    (runFF(["-i", url.path, "-map", "0:v", "-fps_mode", "passthrough", "-f", "framemd5", "-"]) ?? "")
        .split(separator: "\n").filter { !$0.hasPrefix("#") }.map { String($0.split(separator: ",").last!).trimmingCharacters(in: .whitespaces) }
}

// 元の何コマ目が並んでいるか。続きはまとめる (例: ["0-119", "240-359"])。元に無いコマは ?
func frameRuns(_ out: URL, of src: [String]) -> [String] {
    let at = Dictionary(src.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    var runs: [(Int, Int)] = []
    for h in frameHashes(out) {
        let i = at[h] ?? -1
        if let last = runs.last, i == last.1 + 1, i >= 0 { runs[runs.count - 1].1 = i } else { runs.append((i, i)) }
    }
    return runs.map { $0.0 < 0 ? "?" : "\($0.0)-\($0.1)" }
}

struct Clip {
    var name: String
    var rate = "30"
    var before: [String] = []   // 映像の入力の前に付ける指定
    var codec: [String]
    var first = 0.0             // 最初のコマが画面に出る時刻
    var step = 2.0              // キーフレームの間隔 (秒)
}

@main
enum VideoTrimmerTest {
    static func main() async {
        guard FileManager.default.isExecutableFile(atPath: ffmpeg) else { print("  (ffmpeg が無いので動画の検査は飛ばす)"); return }
        let b2 = ["-c:v", "libx264", "-g", "60", "-bf", "2"]
        let clips = [
            Clip(name: "B フレームなし", codec: ["-c:v", "libx264", "-g", "60", "-bf", "0"]),
            Clip(name: "B フレームあり", codec: b2),
            Clip(name: "B フレームあり 29.97fps", rate: "30000/1001", codec: ["-c:v", "libx264", "-g", "60", "-bf", "3"], step: 2.002),
            Clip(name: "映像が 0.5 秒遅れて始まる", before: ["-itsoffset", "0.5"], codec: b2, first: 0.5),
            Clip(name: "編集リストなし", codec: b2 + ["-use_editlist", "0"], first: 2.0 / 30),
        ]
        for c in clips {
            let dir = freshDir("vt"), src = dir.appendingPathComponent("clip.mp4")
            guard runFF(c.before + ["-f", "lavfi", "-i", "testsrc2=s=320x240:r=\(c.rate):d=12", "-f", "lavfi", "-i", "sine=440:d=12",
                                    "-pix_fmt", "yuv420p"] + c.codec + ["-c:a", "aac", src.path]) != nil else {
                test(F_CUT, .ep, c.name) { expect(false, "試験用の動画を作れない") }
                continue
            }
            await check(c.name, src, first: c.first, step: c.step)
        }
        await trimmedHead()
        countTests()
        removeTestRoot()
        finish("video_trimmer")
    }

    static func check(_ name: String, _ src: URL, first: Double, step: Double) async {
        let keys = await VideoTrimmer.keyframes(of: src)
        test(F_KEY, .ep, name) {
            expectEqual(keys.map(\.index), [0, 60, 120, 180, 240, 300], "何コマ目か")
            for (i, k) in keys.enumerated() { expect(abs(k.time - (first + step * Double(i))) < 0.001, "\(i) 個目の時刻 \(k.time)") }
        }
        guard keys.count == 6 else { return }
        let hashes = frameHashes(src), duration = await VideoTrimmer.duration(of: src)
        let cases: [(String, [(start: Double, end: Double)], [String])] = [
            ("真ん中", [(keys[1].time, keys[3].time)], ["60-179"]),
            ("先頭から", [(keys[0].time, keys[2].time)], ["0-119"]),
            ("末尾まで", [(keys[4].time, duration)], ["240-359"]),
            ("真ん中を消す", [(0, keys[2].time), (keys[4].time, duration)], ["0-119", "240-359"]),
        ]
        for (label, ranges, want) in cases {
            let out = VideoTrimmer.outputURL(for: src)
            var problem: String?
            do { try await VideoTrimmer.export(sourceURL: src, ranges: ranges, keyframes: keys, outputURL: out) } catch { problem = error.localizedDescription }
            let got = frameRuns(out, of: hashes)
            test(F_CUT, .bv, "\(name): \(label)") {
                expectEqual(problem, nil)
                expectEqual(got, want, "残ったコマ")
            }
        }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: src.deletingLastPathComponent().path))?.filter { $0.hasPrefix(".") }
        test(F_CUT, .error, "\(name): 書きかけの隠しファイルを残さない") { expectEqual(left, []) }
    }

    // 頭をキーフレーム以外で切り詰めた動画: 最初のキーフレームは画面に出る前にある
    static func trimmedHead() async {
        let dir = freshDir("vt"), full = dir.appendingPathComponent("full.mp4"), src = dir.appendingPathComponent("clip.mp4")
        _ = runFF(["-f", "lavfi", "-i", "testsrc2=s=320x240:r=30:d=12", "-pix_fmt", "yuv420p", "-c:v", "libx264", "-g", "60", "-bf", "2", full.path])
        _ = runFF(["-ss", "1", "-i", full.path, "-c", "copy", src.path])
        let keys = await VideoTrimmer.keyframes(of: src)
        test(F_KEY, .bv, "頭を切り詰めた動画: 画面に出る前のキーフレームは 0 秒にする") {
            expectEqual(keys.map { Int(($0.time * 1000).rounded()) }, [0, 1000, 3000, 5000, 7000, 9000])
        }
        guard keys.count == 6 else { return }
        let hashes = frameHashes(full), out = VideoTrimmer.outputURL(for: src)
        try? await VideoTrimmer.export(sourceURL: src, ranges: [(keys[1].time, keys[3].time)], keyframes: keys, outputURL: out)
        let mid = frameRuns(out, of: hashes)
        try? FileManager.default.removeItem(at: out)
        try? await VideoTrimmer.export(sourceURL: src, ranges: [(keys[0].time, keys[2].time)], keyframes: keys, outputURL: out)
        let head = frameRuns(out, of: hashes)
        test(F_CUT, .bv, "頭を切り詰めた動画") {
            expectEqual(mid, ["60-179"], "真ん中")
            expect(head.count == 1 && head[0].hasSuffix("-119"), "先頭から: 終わりは 119 コマ目 (実際 \(head))")
        }
    }

    static func countTests() {
        let keys = [(0.5, 0), (2.5, 60), (4.5, 120)].map { VideoTrimmer.Keyframe(time: $0.0, index: $0.1) }
        test(F_CUT, .table, "コマ数: 両端がキーフレームの時だけ数える") {
            let rows: [(Double, Double, Int?)] = [
                (0.5, 2.5, 60), (0, 4.5, 120), (2.5, 4.5, 60), (2.5004, 4.4996, 60),
                (2.5, 6, nil), (1, 4.5, nil), (2.5, 2.5, nil), (4.5, 2.5, nil),
            ]
            for (s, e, want) in rows { expectEqual(VideoTrimmer.frameCount(of: (s, e), in: keys), want, "\(s)〜\(e)") }
            expectEqual(VideoTrimmer.frameCount(of: (0, 2), in: []), nil, "キーフレームなし")
        }
    }
}
