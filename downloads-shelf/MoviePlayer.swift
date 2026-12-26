import AVFoundation
import Combine
import Foundation

// 動画の再生 (画面は MoviePlayerView.swift)。プレビュー欄と、取り出した窓とで使う。
// 状態はここが持ち、画面を作り直しても (窓へ取り出しても) 再生は途切れない。
// 再生できるのは Mac 標準の再生機能が読める形式 (mp4・mov など。mkv・avi は出ない)

// 一覧の中で、今の動画から dir (1 = 次、-1 = 前) の動画。端・今の動画が一覧に無い時は nil。無くなったファイルは飛ばす
func neighborVideo(of current: URL, in list: [URL], _ dir: Int, exists: (URL) -> Bool) -> URL? {
    guard var i = list.firstIndex(of: current) else { return nil }
    repeat { i += dir } while list.indices.contains(i) && !exists(list[i])
    return list.indices.contains(i) ? list[i] : nil
}

// 呼ぶのは画面 (メインスレッド) からだけ
final class MoviePlayer: ObservableObject {
    let player = AVPlayer()
    @Published private(set) var url: URL
    @Published private(set) var time = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var playing = false
    @Published private(set) var message: String?   // 再生できない時の理由
    // 音量と消音は切り出し画面と共通の設定。リピートも次の動画・次の起動へ引き継ぐ
    @Published var volume: Double { didSet { player.volume = Float(volume); defaults.set(volume, forKey: "cutterVolume") } }
    @Published var muted: Bool { didSet { player.isMuted = muted; defaults.set(muted, forKey: "cutterMuted") } }
    @Published var repeats: Bool { didSet { defaults.set(repeats, forKey: "playerRepeat") } }

    var list: () -> [URL] = { [] }       // 「次・前」でたどる動画 (並び順)
    var onStep: ((URL) -> Void)?         // 「次・前」の行き先を受け取る所 (プレビュー欄では一覧の選択を動かす)。無ければ自分で開く
    private let defaults: UserDefaults
    private var timer: Any?
    private var ended: NSObjectProtocol?
    private var loading: Task<Void, Never>?
    private var scrubbing = false        // シークバーをつかんでいる間は、再生の時刻でつまみを動かさない

    init(_ url: URL, play: Bool = false, defaults: UserDefaults = .standard) {
        self.url = url
        self.defaults = defaults
        volume = defaults.object(forKey: "cutterVolume") as? Double ?? 1
        muted = defaults.bool(forKey: "cutterMuted")
        repeats = defaults.bool(forKey: "playerRepeat")
        player.volume = Float(volume)
        player.isMuted = muted
        player.actionAtItemEnd = .pause
        timer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 5), queue: .main) { [weak self] t in
            guard let self, !self.scrubbing, self.playing else { return }
            self.time = min(max(t.seconds, 0), self.duration)
        }
        open(url, play: play)
    }

    func open(_ url: URL, play: Bool) {
        self.url = url
        time = 0
        duration = 0
        message = nil
        scrubbing = false
        let item = AVPlayerItem(url: url)
        if let ended { NotificationCenter.default.removeObserver(ended) }
        ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            self?.reachedEnd()
        }
        player.replaceCurrentItem(with: item)
        setPlaying(play)
        loading?.cancel()
        loading = Task { @MainActor [weak self] in
            let ok = (try? await item.asset.load(.isPlayable)) ?? false
            let length = (try? await item.asset.load(.duration))?.seconds ?? 0
            guard let self, !Task.isCancelled else { return }
            if ok, length.isFinite { self.duration = length } else { self.message = "この動画は再生できない形式です"; self.setPlaying(false) }
        }
    }

    // 後始末。画面を離れる時・窓を閉じる時に呼ぶ
    func stop() {
        loading?.cancel()
        setPlaying(false)
        if let timer { player.removeTimeObserver(timer) }
        if let ended { NotificationCenter.default.removeObserver(ended) }
        timer = nil
        ended = nil
        player.replaceCurrentItem(with: nil)
    }

    private func setPlaying(_ on: Bool) {
        playing = on
        if on { player.play() } else { player.pause() }
    }

    func toggle() {
        guard message == nil else { return }
        // 最後まで見た後に押したら、頭から
        if !playing, duration > 0, time >= duration - 0.05 { seek(0) }
        setPlaying(!playing)
    }

    private func reachedEnd() {
        if repeats {
            seek(0)
            player.play()
        } else {
            time = duration
            setPlaying(false)
        }
    }

    private func seek(_ to: Double, slack: Double = 0) {
        time = min(max(to, 0), duration)
        let t = CMTime(seconds: slack, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: t, toleranceAfter: t)
    }

    // シークバー。つかんで動かしている間は近くのコマで済ませ、離した所で正確に合わせる
    func scrub(to: Double) { seek(to, slack: scrubbing ? 0.3 : 0) }
    func scrubbing(_ on: Bool) {
        scrubbing = on
        if !on { seek(time) }
    }

    func setVolume(_ v: Double) {
        volume = min(max(v, 0), 1)
        if muted { muted = false }   // 音量を動かしたら消音を解く
    }

    func neighbor(_ dir: Int) -> URL? {
        neighborVideo(of: url, in: list(), dir) { FileManager.default.fileExists(atPath: $0.path) }
    }

    // 次・前の動画。止めていても再生を始める
    func step(_ dir: Int) {
        guard let next = neighbor(dir) else { return }
        if let onStep { onStep(next) } else { open(next, play: true) }
    }
}
