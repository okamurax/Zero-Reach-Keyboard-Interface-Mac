// DownloadsShelf の動画の切り出し (downloads-shelf/VideoTrimmer.swift) の検査。
// 合成した動画 (30fps・12 秒・2 秒ごとにキーフレーム) を本物の書き出しに通し、残ったコマが元の何コマ目かまで確かめる。
// - キーフレームの時刻がプレーヤー・ffmpeg と同じ、画面に出る時刻になっている
// - 「書き出す」(1 範囲) と「範囲を消して書き出す」(2 範囲) で、範囲の外のコマが混ざらず、中のコマも欠けない
// - 「縞を消す」で縞のないコマが倍の数になり、範囲・長さ・音声はそのまま。失敗しても何も残さない
// ffmpeg (libx264 入り) が無ければ飛ばす。ファイルは TMPDIR の下の一時フォルダの中だけで触る。
// ビルド: swiftc -O -parse-as-library downloads-shelf/VideoTrimmer.swift downloads-shelf/TransferFiles.swift tests/ds_testkit.swift tests/video_trimmer_test.swift

import Foundation

let F_KEY = "キーフレーム", F_CUT = "切り出し", F_DEINT = "縞を消す", F_STATE = "書き出しの状態"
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
        await stripes()
        await exportStates()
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

    // 縞のある動画 (59.94 回/秒で動く絵を 29.97 コマに 2 回分ずつ重ねた物)。縞の印が付いた物と、印が落ちた物
    static func stripes() async {
        for (name, flags) in [("印あり", ["-flags", "+ilme+ildct"]), ("印なし", [])] {
            let dir = freshDir("vt"), src = dir.appendingPathComponent("clip.mp4"), clean = dir.appendingPathComponent("clean.mp4")
            let filter = "interlace=scan=tff,setsar=4/3" + (flags.isEmpty ? ",setfield=prog" : "")
            let input = ["-f", "lavfi", "-i", "testsrc2=s=320x240:r=60000/1001:d=12"], audio = ["-f", "lavfi", "-i", "sine=440:d=12"]
            _ = runFF(input + audio + ["-vf", filter, "-pix_fmt", "yuv420p", "-c:v", "libx264", "-crf", "10", "-g", "60"] + flags + ["-c:a", "aac", src.path])
            _ = runFF(input + ["-pix_fmt", "yuv420p", "-c:v", "libx264", "-crf", "10", clean.path])   // 縞にする前の絵
            let before = try? Data(contentsOf: src), keys = await VideoTrimmer.keyframes(of: src), duration = await VideoTrimmer.duration(of: src)
            guard keys.count == 6 else { test(F_DEINT, .ep, name) { expect(false, "試験用の動画を作れない (キーフレーム \(keys.count))") }; continue }
            let cases: [(String, [(start: Double, end: Double)], Int, String?)] = [
                ("真ん中", [(keys[1].time, keys[3].time)], 240, "between(n,120,359)"),
                ("真ん中を消す", [(0, keys[2].time), (keys[4].time, duration)], 480, nil),
            ]
            for (label, ranges, frames, pick) in cases {
                let plain = VideoTrimmer.outputURL(for: src)
                try? await VideoTrimmer.export(sourceURL: src, ranges: ranges, keyframes: keys, outputURL: plain)
                let out = VideoTrimmer.outputURL(for: src)
                var problem: String?
                do { try await VideoTrimmer.export(sourceURL: src, ranges: ranges, keyframes: keys, deinterlace: true, outputURL: out) } catch { problem = error.localizedDescription }
                let sound = [plain, out].map { runFF(["-i", $0.path, "-map", "0:a", "-c", "copy", "-f", "md5", "-"]) }
                let long = [await VideoTrimmer.duration(of: plain), await VideoTrimmer.duration(of: out)]
                test(F_DEINT, .ep, "\(name): \(label)") {
                    expectEqual(problem, nil)
                    expectEqual(frameHashes(out).count, frames, "コマ数は倍")
                    expect(sound[0] != nil && sound[0] == sound[1], "音声は写しただけ")
                    expect(abs(long[0] - long[1]) < 0.05, "長さ \(long)")
                    expectEqual(shape(out), "4:3 progressive")
                    if let pick {   // 縞にする前の絵と比べる。縞のままや、コマの順・範囲の間違いだと大きく下がる
                        let s = ssim(out, clean, pick)
                        expect(s > 0.95, "元の絵との近さ \(s)")
                    }
                }
                for u in [plain, out] { try? FileManager.default.removeItem(at: u) }
            }
            let left = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.sorted()
            test(F_DEINT, .error, "\(name): 書きかけを残さず、元のファイルは変えない") {
                expectEqual(left, ["clean.mp4", "clip.mp4"])
                expect(before != nil && before == (try? Data(contentsOf: src)), "元のファイル")
            }
        }
        // 映像が無くて作り直しだけが失敗する時
        let dir = freshDir("vt"), src = dir.appendingPathComponent("sound.mp4"), out = VideoTrimmer.outputURL(for: src)
        _ = runFF(["-f", "lavfi", "-i", "sine=440:d=4", "-c:a", "aac", src.path])
        var failed = false
        do { try await VideoTrimmer.export(sourceURL: src, ranges: [(0, 2)], keyframes: [], deinterlace: true, outputURL: out) } catch { failed = true }
        let left = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
        test(F_DEINT, .error, "作り直しに失敗したら、エラーを返して何も残さない") {
            expectEqual(failed, true)
            expectEqual(left, ["sound.mp4"])
        }
    }

    // 動画ごとの状態 (画面の外で覚える分)
    static func exportStates() async {
        let dir = freshDir("vt"), a = dir.appendingPathComponent("a.mp4"), b = dir.appendingPathComponent("b.mp4"), bad = dir.appendingPathComponent("bad.mp4")
        _ = runFF(["-f", "lavfi", "-i", "testsrc2=s=1280x720:r=30:d=12", "-pix_fmt", "yuv420p", "-c:v", "libx264", "-preset", "ultrafast", "-g", "60", a.path])
        _ = runFF(["-i", a.path, "-c", "copy", b.path])
        try? Data("動画ではない".utf8).write(to: bad)
        let keys = await VideoTrimmer.keyframes(of: a), whole = [(start: 0.0, end: 12.0)]
        typealias State = VideoExports.State
        let jobs = await VideoExports()
        func states() async -> [State?] { await MainActor.run { [a, b, bad].map { jobs.states[$0] } } }

        // 途中の表示を全部ためる
        var seen: [String] = []
        let watch = await MainActor.run { jobs.$states.sink { if let m = $0[a]?.message, m != seen.last { seen.append(m) } } }
        let first = await jobs.start(a, ranges: whole, keyframes: keys, deinterlace: true)
        let started = await states()
        let again = await jobs.start(a, ranges: whole, keyframes: keys, deinterlace: true)
        let other = await jobs.start(b, ranges: whole, keyframes: keys, deinterlace: false)
        let broken = await jobs.start(bad, ranges: whole, keyframes: [], deinterlace: false)
        await jobs.forget(a)
        let during = await states()
        for t in [first, other, broken] { await t?.value }
        try? await Task.sleep(nanoseconds: 100_000_000)   // 遅れて届く進み具合があれば届かせる
        let done = await states()
        watch.cancel()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.sorted()
        await jobs.forget(a)
        let after = await states()
        let next = await jobs.start(a, ranges: [(0, 2)], keyframes: keys, deinterlace: false)
        await next?.value
        let retried = await states()

        test(F_STATE, .state, "書き出している間は、同じ動画を始めず、画面を離れても忘れない。別の動画は同時に始められる") {
            expectEqual(started[0], State(running: true, message: "縞を消して書き出しています…"))
            expect(first != nil && again == nil && other != nil, "始めたか")
            expectEqual(during[0]?.running, true)
            expectEqual(during[1], State(running: true, message: nil))
        }
        test(F_STATE, .state, "終わると結果が動画ごとに残り、画面を離れると忘れて、また書き出せる") {
            expectEqual(done[0], State(running: false, message: "書き出し完了: a_.mp4"))
            expectEqual(done[1], State(running: false, message: "書き出し完了: b_.mp4"))
            expectEqual(files, ["a.mp4", "a_.mp4", "b.mp4", "b_.mp4", "bad.mp4"])
            expectEqual(after[0], nil)
            expectEqual(after[1], done[1], "ほかの動画の結果は残る")
            expectEqual(retried[0], State(running: false, message: "書き出し完了: a__.mp4"))
        }
        test(F_STATE, .error, "失敗は、その動画の結果として残る") {
            expectEqual([done[2]?.running, done[2]?.isError], [false, true])
            expect(done[2]?.message?.contains("書き出しに失敗しました") == true, "\(String(describing: done[2]?.message))")
        }
        test(F_STATE, .property, "進み具合は 0〜100% で増えていき、ほぼ 100% まで出る。最後は結果") {
            let percents = seen.compactMap { m in m.hasSuffix("%") ? Int(m.dropLast().split(separator: " ").last ?? "") : nil }
            expect(!percents.isEmpty && percents == percents.sorted() && percents.allSatisfy { (0...100).contains($0) } && (percents.last ?? 0) >= 95, "\(percents)")
            expectEqual(seen.last, "書き出し完了: a_.mp4")
        }
        test(F_STATE, .ep, "ffmpeg の進み具合の読み取り: 一番新しい時刻を秒で。まだ無い・N/A は無し") {
            expectEqual(VideoTrimmer.progressSeconds("frame=1\nout_time_us=500000\nprogress=continue\nout_time_us=2500000\nprogress=end\n"), 2.5)
            expectEqual(VideoTrimmer.progressSeconds("out_time_us=N/A\n"), nil)
            expectEqual(VideoTrimmer.progressSeconds(""), nil)
        }
    }

    // 画素の縦横比と、縞の印
    static func shape(_ url: URL) -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: ffmpeg.replacingOccurrences(of: "ffmpeg", with: "ffprobe"))
        p.arguments = ["-v", "error", "-select_streams", "v", "-show_entries", "stream=sample_aspect_ratio,field_order", "-of", "default=nk=1:nw=1", url.path]
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return "" }
        let s = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return s.split(separator: "\n").joined(separator: " ")
    }

    // 2 つの動画の絵の近さ (1 = 同じ)。b からは pick に当たるコマだけを使う
    static func ssim(_ a: URL, _ b: URL, _ pick: String) -> Double {
        let log = a.deletingLastPathComponent().appendingPathComponent("ssim.txt")
        defer { try? FileManager.default.removeItem(at: log) }
        guard runFF(["-i", a.path, "-i", b.path, "-lavfi",
                     "[0:v]setsar=1,setpts=N/TB/60[x];[1:v]select='\(pick)',setsar=1,setpts=N/TB/60[y];[x][y]ssim=stats_file=\(log.path)", "-f", "null", "-"]) != nil,
              let text = try? String(contentsOf: log, encoding: .utf8) else { return 0 }
        let all = text.split(separator: "\n").compactMap { line in line.split(separator: " ").first { $0.hasPrefix("All:") }.flatMap { Double($0.dropFirst(4)) } }
        return all.isEmpty ? 0 : all.reduce(0, +) / Double(all.count)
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
