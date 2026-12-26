// DownloadsShelf の動画の再生 (downloads-shelf/MoviePlayer.swift) の検査。音の無い 1 秒の動画を本物の AVPlayer で再生する。
// 画面 (MoviePlayerView.swift・取り出した窓) は試さない。設定は検査用の UserDefaults に書き、終わったら消す。
// ffmpeg (libx264 入り) が無ければ飛ばす。
// ビルド: swiftc -O -parse-as-library downloads-shelf/MoviePlayer.swift downloads-shelf/TransferFiles.swift tests/ds_testkit.swift tests/movie_player_test.swift

import AVFoundation

let F_PLAY = "再生", F_STEP = "次・前", F_VOL = "音量"

@main
enum MoviePlayerTest {
    // cond になるまで最大 limit 秒待つ
    static func wait(_ limit: Double = 5, _ cond: () -> Bool) {
        let end = Date().addingTimeInterval(limit)
        while !cond() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    static func main() {
        let ffmpeg = "/opt/homebrew/bin/ffmpeg"
        guard FileManager.default.isExecutableFile(atPath: ffmpeg) else { print("  (ffmpeg が無いので動画の検査は飛ばす)"); return }
        let suite = "movie-player-test-\(getpid())", defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let dir = freshDir("mp"), a = dir.appendingPathComponent("a.mp4"), b = dir.appendingPathComponent("b.mp4"), c = dir.appendingPathComponent("c.mp4")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffmpeg)
        p.arguments = ["-v", "error", "-f", "lavfi", "-i", "testsrc2=s=160x120:r=30:d=1", "-pix_fmt", "yuv420p", "-c:v", "libx264", a.path]
        try! p.run(); p.waitUntilExit()
        for u in [b, c] { try! FileManager.default.copyItem(at: a, to: u) }
        let bad = dir.appendingPathComponent("bad.mp4")
        try! Data("動画ではない".utf8).write(to: bad)

        let m = MoviePlayer(a, defaults: defaults)
        test(F_PLAY, .state, "開いただけでは再生しない。押すと再生、もう一度押すと一時停止で、その時刻に止まる") {
            wait { m.duration > 0 }
            expect(abs(m.duration - 1) < 0.05, "長さ \(m.duration)")
            expectEqual([m.playing, m.player.rate != 0], [false, false])
            m.toggle()
            expectEqual(m.playing, true)
            wait { m.time > 0.3 }
            m.toggle()
            let t = m.time
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            expectEqual([m.playing, m.player.rate != 0], [false, false])
            expect(t > 0.3 && t < 1 && m.time == t, "止めた時刻 \(t) → \(m.time)")
        }
        test(F_PLAY, .bv, "シークは 0〜長さに収める。つかんでいる間は再生が進んでもつまみが動かない") {
            for (to, want) in [(0.5, 0.5), (-1.0, 0), (99, m.duration)] {
                m.scrub(to: to)
                expectEqual(m.time, want)
            }
            m.scrub(to: 0)
            m.toggle()
            m.scrubbing(true)
            m.scrub(to: 0.25)
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            expectEqual(m.time, 0.25)
            m.scrubbing(false)
            wait { m.time > 0.3 }
            expect(m.time > 0.3, "離すとまた進む \(m.time)")
        }
        test(F_PLAY, .state, "最後まで行くと止まり、もう一度押すと頭から。リピートなら頭へ戻って続ける") {
            wait { !m.playing }
            expectEqual(m.playing, false)
            expectEqual(m.time, m.duration)
            m.toggle()
            expect(m.playing && m.time < 0.1, "頭から \(m.time)")
            m.repeats = true
            wait { m.time > 0.6 }
            wait { m.time < 0.5 }
            expect(m.playing && m.time < 0.5, "戻った \(m.time)")
            wait { m.time > 0.6 }
            expect(m.playing && m.time > 0.6, "続いている \(m.time)")
            m.repeats = false
        }
        test(F_STEP, .table, "並び順でたどり、端では動かない。無くなったファイルは飛ばし、一覧に無い動画からはどこへも行かない") {
            let list = [a, b, c], all: (URL) -> Bool = { _ in true }
            let cases: [(URL, Int, (URL) -> Bool, URL?)] = [
                (a, 1, all, b), (b, -1, all, a), (a, -1, all, nil), (c, 1, all, nil), (bad, 1, all, nil),
                (a, 1, { $0 != b }, c), (c, -1, { $0 != b }, a), (b, 1, { $0 != c }, nil),
            ]
            for (from, step, exists, want) in cases { expectEqual(neighborVideo(of: from, in: list, step, exists: exists), want, "\(from.lastPathComponent) \(step)") }
            expectEqual(neighborVideo(of: a, in: [], 1, exists: all), nil)
        }
        test(F_STEP, .state, "止めていても次の動画を頭から再生する。端では今の動画のまま。行き先を受け取る所があれば、そこへ渡すだけ") {
            m.list = { [a, b] }
            if m.playing { m.toggle() }
            m.step(1)
            expectEqual(m.url, b)
            expect(m.playing && m.time == 0, "再生 \(m.playing) \(m.time)")
            wait { m.time > 0.2 }
            expect(m.time > 0.2, "進んでいる \(m.time)")
            m.step(1)
            expectEqual(m.url, b)
            var asked: [URL] = []
            m.onStep = { asked.append($0) }
            m.step(-1)
            expectEqual(asked, [a])
            expectEqual(m.url, b)
        }
        test(F_VOL, .bv, "0〜1 に収め、動かすと消音を解く。リピート・音量・消音は次の再生画面へ引き継ぐ") {
            for (v, want) in [(0.4, 0.4), (-1.0, 0), (2, 1)] {
                m.muted = true
                m.setVolume(v)
                expectEqual(m.volume, want)
                expectEqual(m.player.volume, Float(want))
                expectEqual([m.muted, m.player.isMuted], [false, false])
            }
            m.setVolume(0.3); m.muted = true; m.repeats = true
            let n = MoviePlayer(b, defaults: defaults)
            expectEqual([n.volume, Double(n.player.volume).rounded(toPlaces: 3)], [0.3, 0.3])
            expectEqual([n.muted, n.player.isMuted, n.repeats], [true, true, true])
            n.stop()
        }
        test(F_PLAY, .error, "再生できないファイルは理由を出して、押しても再生中にならない。次の動画に移れば消える") {
            m.onStep = nil
            m.repeats = false
            m.open(bad, play: true)
            wait { m.message != nil }
            expectEqual(m.message, "この動画は再生できない形式です")
            m.toggle()
            expectEqual(m.playing, false)
            m.open(a, play: false)
            wait { m.duration > 0 }
            expectEqual(m.message, nil)
        }
        test(F_PLAY, .state, "後始末をすると再生が止まり、動画を手放す") {
            m.toggle()
            m.stop()
            expectEqual([m.playing, m.player.currentItem != nil], [false, false])
        }
        removeTestRoot()
        finish("movie_player")
    }
}

extension Double {
    func rounded(toPlaces n: Int) -> Double { (self * pow(10, Double(n))).rounded() / pow(10, Double(n)) }
}
