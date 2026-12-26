import AVFoundation
import Combine
import Foundation
import os.log

/// 動画のトリミング処理をまとめたユーティリティ。
/// 速度重視のため再エンコードせず、パススルー（ストリームコピー）でカットする。
/// 縞 (インターレース) を消す時だけ、カットした後に映像を作り直す。
enum VideoTrimmer {

    enum TrimError: LocalizedError {
        case noExportSession
        case exportFailed(String)
        case invalidRange

        var errorDescription: String? {
            switch self {
            case .noExportSession:
                return "エクスポートセッションを作成できませんでした。"
            case .exportFailed(let message):
                return "書き出しに失敗しました: \(message)"
            case .invalidRange:
                return "開始位置は終了位置より前にしてください。"
            }
        }
    }

    /// 拡張子から出力コンテナ種別を推定する。
    static func fileType(for url: URL) -> AVFileType {
        switch url.pathExtension.lowercased() {
        case "mov": return .mov
        case "m4v": return .m4v
        case "mp4": return .mp4
        default: return .mp4
        }
    }

    /// 元動画のパスから「1文字だけ足した」書き出し先URLを作る。
    /// 例: movie.mp4 -> movie_.mp4 （衝突する場合は "_" を足して回避）
    /// 名前は fittedStem で FileRenamePs と同じように縮める (長い名前のままだと書き出せない・NAS に置けない)
    static func outputURL(for sourceURL: URL) -> URL {
        let dir = sourceURL.deletingLastPathComponent()
        let ext = sourceURL.pathExtension
        let base = sourceURL.deletingPathExtension().lastPathComponent

        var suffix = "_"
        while true {
            let tail = suffix + (ext.isEmpty ? "" : "." + ext)
            let candidate = dir.appendingPathComponent(fittedStem(base, tail: tail, dirPath: dir.path) + tail)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            suffix += "_"
        }
    }

    /// 名前の拡張子より前 (stem) を、../FileRenamePs/FileRename.ps1 と同じ手順で縮める。tail は後ろに付く "_.mp4" など。
    /// 1. フルパス (dirPath/stem+tail) が 255 文字 (UTF-16) 以下になるまで末尾を削る
    /// 2. 絵文字など (サロゲートペア・異体字セレクタ・ゼロ幅文字・U+2600〜2BFF の記号) を消し、連続する空白を 1 つにして前後の空白を除く。空になったら "renamed"
    /// 3. stem+tail が 255 バイト (UTF-8) 以下になるまで末尾を削る
    /// 削る時はサロゲートペアを分けない。どちらの削りも 1 文字 (UTF-16 で 1) は残す
    static func fittedStem(_ stem: String, tail: String, dirPath: String) -> String {
        let maxBytes = 255, maxPathChars = 255
        func dropLast(_ u: inout [UInt16]) {
            if u.count >= 2, UTF16.isTrailSurrogate(u[u.count - 1]) { u.removeLast(2) } else { u.removeLast() }
        }

        var units = Array(stem.utf16)
        let fixedChars = dirPath.utf16.count + 1 + tail.utf16.count
        while fixedChars + units.count > maxPathChars, units.count > 1 { dropLast(&units) }

        var kept: [UInt16] = []
        var i = 0
        while i < units.count {
            let c = units[i]
            if UTF16.isLeadSurrogate(c) { i += 2; continue }
            i += 1
            if UTF16.isTrailSurrogate(c) { continue }
            if (0xFE00...0xFE0F).contains(c) || (0x200B...0x200F).contains(c) || c == 0xFEFF || (0x2600...0x2BFF).contains(c) { continue }
            kept.append(c)
        }
        var cleaned = String(decoding: kept, as: UTF16.self)
            .replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty { cleaned = "renamed" }

        units = Array(cleaned.utf16)
        let limit = maxBytes - tail.utf8.count
        while String(decoding: units, as: UTF16.self).utf8.count > limit, units.count > 1 { dropLast(&units) }
        return String(decoding: units, as: UTF16.self)
    }

    /// 複数の時間範囲 (秒・昇順) を順につないで、再エンコードなしで書き出す。deinterlace なら、その後で縞を消す (映像だけ作り直す)。
    /// 範囲の切れ目はキーフレームにしておくこと (間のフレームを作り直さないので、キーフレーム以外から始めると映像が崩れる)
    /// keyframes は keyframes(of:) の結果 (終わりのコマを数えて止めるのに使う)
    /// progress には、縞を消す間だけ、どこまで進んだか (0〜1) を渡す (写すだけの部分は数秒なので知らせない)
    static func export(sourceURL: URL, ranges: [(start: Double, end: Double)], keyframes: [Keyframe], deinterlace: Bool = false, outputURL: URL,
                       progress: @escaping (Double) -> Void = { _ in }) async throws {
        guard !ranges.isEmpty, ranges.allSatisfy({ $0.end > $0.start }) else { throw TrimError.invalidRange }
        if deinterlace, ffmpegPath() == nil { throw TrimError.exportFailed("縞を消すには ffmpeg のインストールが必要です") }

        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        // 出力が 4GB を超えると AVAssetExportSession のパススルーは -16364 で失敗する
        // （MP4/MOV マルチプレクサの 32bit 制限）。ffmpeg の stream copy は 64bit
        // atom を書けるため 4GB 超でも切り出せる。ffmpeg があれば優先して使う。
        //
        // 書き出し中は同じフォルダの隠しファイル (先頭に .、拡張子はそのまま) に書き、書き終えてから本来の名前に変える。
        // フォルダを見ているアプリ (DownloadsShelf など) は名前が付いた時に 1 度だけ読むので、直接書くと
        // 書き始めの中途半端な大きさ・壊れたサムネイルを拾ったまま残ってしまうため。
        // 隠しファイルの名前は短い決まった形にする (元の名前から作ると、長い名前だと 255 文字を超えて書けない)
        let partURL = outputURL.deletingLastPathComponent()
            .appendingPathComponent(".moviecutter-\(UUID().uuidString)").appendingPathExtension(outputURL.pathExtension)
        try? FileManager.default.removeItem(at: partURL)
        do {
            if let ffmpeg = ffmpegPath() {
                try await runFFmpeg(ffmpeg, source: sourceURL, ranges: ranges, keyframes: keyframes, output: partURL)
            } else {
                try await runAVExport(source: sourceURL, ranges: ranges, output: partURL)
            }
            if deinterlace, let ffmpeg = ffmpegPath() {
                let total = ranges.reduce(0) { $0 + $1.end - $1.start }
                try await removeStripes(ffmpeg, partURL) { progress(min(max($0 / total, 0), 1)) }
            }
            try FileManager.default.moveItem(at: partURL, to: outputURL)
        } catch {
            try? FileManager.default.removeItem(at: partURL)
            throw error
        }
    }

    // MARK: - ffmpeg（4GB 超対応・再エンコードなし）

    /// よくあるインストール先から ffmpeg を探す。
    /// GUI アプリは PATH が最小限なので絶対パスで探す必要がある。
    private static func ffmpegPath() -> String? {
        let candidates = [
            "/opt/homebrew/bin/ffmpeg",  // Apple Silicon Homebrew
            "/usr/local/bin/ffmpeg",     // Intel Homebrew
            "/opt/local/bin/ffmpeg",     // MacPorts
            "/usr/bin/ffmpeg",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// ffmpeg で範囲を stream copy で切り出す。範囲が複数なら、範囲ごとに一時ファイルへ切り出してから concat でつなぐ。
    /// (1 回で同じファイルの複数範囲を concat の inpoint / outpoint で取ると、B フレームのある動画でつなぎ目のフレームが
    /// 重複・欠落した。2 段にすると書き込みが倍になるが、再エンコードなしなので 1.4GB で 1.3 秒程度)
    private static func runFFmpeg(_ ffmpeg: String, source: URL, ranges: [(start: Double, end: Double)],
                                  keyframes: [Keyframe], output: URL) async throws {
        if ranges.count == 1 {
            try await runFFmpeg(ffmpeg, arguments: cutArguments(source: source, range: ranges[0], keyframes: keyframes, output: output))
            return
        }

        // 一時ファイルは出力と同じフォルダの隠しファイル (output はすでに隠しファイル名)
        let dir = output.deletingLastPathComponent()
        let parts = ranges.indices.map { dir.appendingPathComponent(output.deletingPathExtension().lastPathComponent + ".part\($0)." + output.pathExtension) }
        let listURL = FileManager.default.temporaryDirectory.appendingPathComponent("moviecutter-concat-\(UUID().uuidString).txt")
        defer {
            for part in parts { try? FileManager.default.removeItem(at: part) }
            try? FileManager.default.removeItem(at: listURL)
        }

        for (range, part) in zip(ranges, parts) {
            try await runFFmpeg(ffmpeg, arguments: cutArguments(source: source, range: range, keyframes: keyframes, output: part))
        }
        let list = parts.map { "file '" + $0.path.replacingOccurrences(of: "'", with: "'\\''") + "'\n" }.joined()
        try list.write(to: listURL, atomically: true, encoding: .utf8)
        try await runFFmpeg(ffmpeg, arguments: [
            "-y", "-f", "concat", "-safe", "0", "-i", listURL.path,
            "-map", "0:v?", "-map", "0:a?", "-c", "copy",
            output.path,
        ])
    }

    /// 1 つの範囲を stream copy で切り出す ffmpeg の引数。
    /// 終わりは -t だけだと、B フレームのある動画で次のキーフレームから先が数コマ混ざる (-t は並べ替え前の時刻で比べるため)。
    /// なので映像はコマ数 (-frames:v) で止める。-t は音声のため
    private static func cutArguments(source: URL, range: (start: Double, end: Double), keyframes: [Keyframe], output: URL) -> [String] {
        var args = [
            "-y",
            "-ss", String(format: "%.6f", range.start),   // 入力側シーク（キーフレーム精度・高速）
            "-i", source.path,
            "-t", String(format: "%.6f", range.end - range.start),
        ]
        if let n = frameCount(of: range, in: keyframes) { args += ["-frames:v", String(n)] }
        return args + [
            "-map", "0:v?", "-map", "0:a?",          // 映像・音声のみ（あれば）コピー
            "-c", "copy",                            // 再エンコードなし
            "-avoid_negative_ts", "make_zero",
            output.path,
        ]
    }

    /// インターレースの縞を消して、同じ名前で置き換える。1 コマに重なっている 2 回分の絵を別々のコマに分けるので、コマ数は倍になる (29.97 → 59.94)。
    /// 縞の印が付いていない動画でも縞が出ていることがあるので、印は見ずに全部のコマにかける。音声は写すだけ
    private static func removeStripes(_ ffmpeg: String, _ url: URL, reached: @escaping (Double) -> Void) async throws {
        let work = url.deletingPathExtension().appendingPathExtension("deint").appendingPathExtension(url.pathExtension)
        defer { try? FileManager.default.removeItem(at: work) }
        try await runFFmpeg(ffmpeg, arguments: [
            "-y", "-progress", "pipe:1", "-i", url.path,
            "-map", "0:V:0", "-map", "0:a?",         // V: 表紙の絵は除く
            "-vf", "bwdif=mode=send_field:deint=all",
            // veryfast: 既定 (medium) の 2.6 倍速く、試した動画では画質 (SSIM) も大きさもほぼ同じだった
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p",
            "-c:a", "copy",
            work.path,
        ], reached: reached)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: work, to: url)
    }

    /// ffmpeg の -progress の出力から、書き終えた所 (秒)。まだ無ければ nil
    static func progressSeconds(_ text: String) -> Double? {
        text.split(separator: "\n").last { $0.hasPrefix("out_time_us=") }.flatMap { Double($0.dropFirst(12)) }.map { $0 / 1_000_000 }
    }

    /// ffmpeg を 1 回実行する。reached を渡すと、書き終えた所 (秒) を知らせる (arguments に -progress pipe:1 を付けておく)
    private static func runFFmpeg(_ ffmpeg: String, arguments: [String], reached: ((Double) -> Void)? = nil) async throws {
        // 進捗ログ（stderr）でパイプが詰まらないよう、一時ファイルへ流す。
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("moviecutter-ffmpeg-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ffmpeg)
        proc.arguments = arguments
        proc.standardError = logHandle
        proc.standardOutput = logHandle
        let pipe = reached.map { _ in Pipe() }
        if let pipe, let reached {
            proc.standardOutput = pipe
            pipe.fileHandleForReading.readabilityHandler = { h in
                let data = h.availableData
                if data.isEmpty { h.readabilityHandler = nil }   // 終わった
                if let seconds = progressSeconds(String(decoding: data, as: UTF8.self)) { reached(seconds) }
            }
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            proc.terminationHandler = { p in
                try? logHandle.close()
                if p.terminationStatus == 0 {
                    try? FileManager.default.removeItem(at: logURL)
                    cont.resume()
                } else {
                    let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
                    try? FileManager.default.removeItem(at: logURL)
                    let tail = String(log.suffix(800))
                    os_log("ffmpeg failed code=%d: %{public}@", log: Self.logger, type: .error,
                           Int(p.terminationStatus), tail)
                    // 画面には原因が書かれる最後の行だけ出す (ログの途中から出すと、原因が隠れて見えない)
                    let lastLine = log.split(whereSeparator: \.isNewline)
                        .map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty } ?? ""
                    cont.resume(throwing: TrimError.exportFailed("ffmpeg 失敗 (code \(p.terminationStatus)): \(lastLine)"))
                }
            }
            do {
                try proc.run()
                // 進み具合を知らせる方は長くかかるので、混んでいる時はほかのアプリに譲る。
                // qualityOfService = .utility は遅いコアだけで動き、空いていても 7 倍かかった (2026-12-26 に計測)
                if reached != nil { setpriority(PRIO_PROCESS, UInt32(proc.processIdentifier), 10) }
            } catch {
                try? logHandle.close()
                try? FileManager.default.removeItem(at: logURL)
                cont.resume(throwing: error)
            }
        }
    }

    // MARK: - AVAssetExportSession（ffmpeg 不在時のフォールバック・4GB 未満のみ）

    private static func runAVExport(source: URL, ranges: [(start: Double, end: Double)], output: URL) async throws {
        let asset = AVURLAsset(url: source)
        let timescale: CMTimeScale = 600
        func timeRange(_ r: (start: Double, end: Double)) -> CMTimeRange {
            CMTimeRange(start: CMTime(seconds: r.start, preferredTimescale: timescale),
                        end: CMTime(seconds: r.end, preferredTimescale: timescale))
        }

        // 範囲が複数なら、各範囲を順に並べた合成を作って丸ごと書き出す (これもパススルーで再エンコードなし)
        let exportAsset: AVAsset
        if ranges.count == 1 {
            exportAsset = asset
        } else {
            let composition = AVMutableComposition()
            var cursor = CMTime.zero
            for r in ranges {
                let range = timeRange(r)
                try await composition.insertTimeRange(range, of: asset, at: cursor)
                cursor = cursor + range.duration
            }
            exportAsset = composition
        }

        guard let exportSession = AVAssetExportSession(
            asset: exportAsset,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw TrimError.noExportSession
        }

        exportSession.outputURL = output
        exportSession.outputFileType = fileType(for: output)
        if ranges.count == 1 {
            exportSession.timeRange = timeRange(ranges[0])
        }

        await exportSession.export()

        switch exportSession.status {
        case .completed:
            return
        case .failed, .cancelled:
            let detail = describe(exportSession.error)
            os_log("AVExport failed: %{public}@ | %{public}@",
                   log: Self.logger, type: .error, output.path, detail)
            // 4GB 超が原因のことが多い旨を添える
            throw TrimError.exportFailed("\(detail)\n（出力が 4GB を超える場合は ffmpeg のインストールが必要です）")
        default:
            throw TrimError.exportFailed("予期しない状態: \(exportSession.status.rawValue)")
        }
    }

    private static let logger = OSLog(subsystem: "com.example.MovieCutter", category: "export")

    /// NSError をドメイン・コード・下位エラーまで含めて読める文字列にする。
    private static func describe(_ error: Error?) -> String {
        guard let ns = error as NSError? else { return "不明なエラー" }
        var parts = ["\(ns.localizedDescription) [\(ns.domain) \(ns.code)]"]
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("← \(underlying.domain) \(underlying.code): \(underlying.localizedDescription)")
        }
        return parts.joined(separator: " ")
    }

    /// 動画の長さ（秒）を取得する。
    static func duration(of url: URL) async -> Double {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return 0 }
        return CMTimeGetSeconds(duration)
    }

    /// 範囲に入る映像のコマ数。終わりがキーフレームでない (動画の末尾) か、始まりが分からなければ nil (最後まで写す)
    static func frameCount(of range: (start: Double, end: Double), in keyframes: [Keyframe]) -> Int? {
        func at(_ time: Double) -> Keyframe? { keyframes.first { abs($0.time - time) < 0.001 } }
        guard let end = at(range.end), let start = range.start <= 0 ? keyframes.first : at(range.start),
              end.index > start.index else { return nil }
        return end.index - start.index
    }

    /// 1 つのキーフレーム。time は画面に出る時刻 (秒。プレーヤー・ffmpeg と同じ)、index はファイルに入っている順で何コマ目か
    struct Keyframe {
        var time: Double
        var index: Int
    }

    /// 動画のキーフレーム（同期サンプル）を時刻の昇順で取得する。
    /// 圧縮サンプルの属性だけを読むためデコードは行わず、比較的高速。
    static func keyframes(of url: URL) async -> [Keyframe] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let reader = try? AVAssetReader(asset: asset) else {
            return []
        }

        // outputSettings: nil で圧縮サンプルのまま読み出す（デコードなし）
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        var found: [Keyframe] = []
        var index = 0
        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled { reader.cancelReading(); return [] }   // 全サンプルを読むので、途中で止められるように
            let count = CMSampleBufferGetNumSamples(sample)
            if count == 0 { continue }   // 編集の切れ目や終わりの印。コマではない
            // Output の付かない時刻はファイルの中の時刻で、画面に出る時刻とずれる (B フレームのある動画で 2 コマほど、
            // 映像が遅れて始まる動画ではその分も)
            let pts = CMSampleBufferGetOutputPresentationTimeStamp(sample)
            if isSyncSample(sample), pts.isValid {
                // 頭を切り詰めた動画では、最初のキーフレームが画面に出る前 (負の時刻) にある
                found.append(Keyframe(time: max(0, CMTimeGetSeconds(pts)), index: index))
            }
            index += count
        }
        reader.cancelReading()

        // 昇順に並べ、ごく近接した重複（1ms 未満）を除去する。
        var result: [Keyframe] = []
        for k in found.sorted(by: { $0.time < $1.time }) where result.last.map({ k.time - $0.time > 0.001 }) ?? true {
            result.append(k)
        }
        return result
    }

    /// サンプルがキーフレーム（同期サンプル）かどうか。
    /// 属性配列が無い、または NotSync が無い場合はキーフレーム扱い。
    private static func isSyncSample(_ sample: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[CFString: Any]],
              let first = attachments.first,
              let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool else {
            return true
        }
        return !notSync
    }

    /// 指定した時刻に最も近いキーフレーム時刻を返す。キーフレームが無ければ time をそのまま返す。
    static func nearestKeyframe(to time: Double, in keyframes: [Double]) -> Double {
        guard !keyframes.isEmpty else { return time }
        return keyframes.min(by: { abs($0 - time) < abs($1 - time) }) ?? time
    }
}

/// 動画ごとの書き出しの状態。画面 (CutterView) は選択を変えると作り直されるが、書き出しは裏で続くので、画面の外で覚える
@MainActor
final class VideoExports: ObservableObject {
    static let shared = VideoExports()

    struct State: Equatable {
        var running: Bool
        var message: String?
        var isError = false
    }
    @Published private(set) var states: [URL: State] = [:]

    /// 元と同じフォルダ・同じ名前に "_" を足して書き出す (保存ダイアログなし)。同じ動画を書き出している間は何もしない (同じ名前に 2 本書いてしまうため)
    @discardableResult
    func start(_ url: URL, ranges: [(start: Double, end: Double)], keyframes: [VideoTrimmer.Keyframe], deinterlace: Bool) -> Task<Void, Never>? {
        guard states[url]?.running != true else { return nil }
        let outputURL = VideoTrimmer.outputURL(for: url)
        let working = "縞を消して書き出しています…"
        states[url] = State(running: true, message: deinterlace ? working : nil)
        return Task {
            do {
                try await VideoTrimmer.export(sourceURL: url, ranges: ranges, keyframes: keyframes, deinterlace: deinterlace, outputURL: outputURL) { done in
                    Task { @MainActor in
                        // 終わった後に届いた分で、結果の表示を消さない
                        if self.states[url]?.running == true { self.states[url]?.message = "\(working) \(Int(done * 100))%" }
                    }
                }
                states[url] = State(running: false, message: "書き出し完了: \(outputURL.lastPathComponent)")
            } catch {
                states[url] = State(running: false, message: error.localizedDescription, isError: true)
            }
        }
    }

    /// 結果を見終わった (画面を離れた)。書き出している間は忘れない
    func forget(_ url: URL) {
        if states[url]?.running == false { states[url] = nil }
    }
}
