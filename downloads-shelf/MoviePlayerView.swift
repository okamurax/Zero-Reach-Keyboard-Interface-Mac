import SwiftUI

/// 動画の再生画面。映像・シークバー・ボタンの行 (前・再生/停止・次・リピート・音量・取り出す)。
/// プレビュー欄と、取り出した窓の両方で使う (窓では onDetach が nil で、取り出すボタンは出さない)
struct MoviePlayerView: View {
    @ObservedObject var movie: MoviePlayer
    var acceptsKeys: () -> Bool   // Space を受け取ってよいか
    var onDetach: (() -> Void)?
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(spacing: 6) {
            PlayerView(player: movie.player)
                .frame(minHeight: 60)
                .cornerRadius(8)
                // 映像のクリックで再生/停止 (AVPlayerView は SwiftUI のジェスチャーを受けないので、透明な面を上に重ねる)
                .overlay(Color.clear.contentShape(Rectangle()).onTapGesture { movie.toggle() })
                .overlay { if let m = movie.message { Text(m).foregroundColor(.secondary) } }

            HStack(spacing: 8) {
                Text(timeText(movie.time))
                Slider(value: Binding(get: { min(movie.time, max(movie.duration, 0.1)) }, set: { movie.scrub(to: $0) }),
                       in: 0...max(movie.duration, 0.1), onEditingChanged: { movie.scrubbing($0) })
                    .controlSize(.small)
                    .disabled(movie.duration <= 0)
                Text(timeText(movie.duration))
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(.secondary)

            HStack(spacing: 14) {
                button("backward.end.fill", "前の動画") { movie.step(-1) }.disabled(movie.neighbor(-1) == nil)
                button(movie.playing ? "pause.fill" : "play.fill", movie.playing ? "一時停止" : "再生", size: 20) { movie.toggle() }
                    .disabled(movie.message != nil)
                button("forward.end.fill", "次の動画") { movie.step(1) }.disabled(movie.neighbor(1) == nil)
                button("repeat", movie.repeats ? "リピートをやめる" : "この動画を繰り返す") { movie.repeats.toggle() }
                    .foregroundColor(movie.repeats ? .accentColor : .secondary)
                Spacer(minLength: 0)
                button(movie.muted || movie.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill", movie.muted ? "消音を解除" : "消音") {
                    movie.muted.toggle()
                }
                Slider(value: Binding(get: { movie.volume }, set: { movie.setVolume($0) }), in: 0...1)
                    .controlSize(.small)
                    .frame(width: 80)
                if let onDetach { button("macwindow.on.rectangle", "別の窓に取り出す", action: onDetach) }
            }
        }
        .background(ScrollWheelCatcher { movie.setVolume(movie.volume + $0) })   // 画面の上のスクロールで音量 (切り出し画面と同じ)
        .onAppear {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 49, acceptsKeys(), !event.modifierFlags.contains(.command) else { return event }
                movie.toggle()
                return nil
            }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
        }
    }

    private func button(_ symbol: String, _ tip: String, size: CGFloat = 14, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: size)).frame(width: 24, height: 24) }
            .buttonStyle(.borderless)
            .help(tip)
    }

    private func timeText(_ seconds: Double) -> String {
        let s = Int(max(seconds, 0))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
