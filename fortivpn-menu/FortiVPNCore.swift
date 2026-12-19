// FortiVPNMenu の画面や OS の機能 (AppKit / キーチェーン / プロセス) に依らない部分。
// 中身は FortiVPNMenu.swift から動きを変えずに切り出したもの。tests/ から単体で試せるようにするために分けてある。
import Foundation
import CryptoKit

let confDir = "/etc/fortivpn-menu"

/// 接続先 1 件。openfortivpn の設定ファイルのうち、このアプリが扱う項目だけを持つ
struct Site {
    var name = ""
    var host = ""
    var port = "443"
    var username = ""
    var trustedCert = ""

    static func load(_ name: String, dir: String = confDir) -> Site {
        parse(name: name, text: (try? String(contentsOfFile: "\(dir)/\(name).conf", encoding: .utf8)) ?? "")
    }

    /// 設定ファイルの中身から読む。読めない・項目が無いときはその項目は既定のまま
    static func parse(name: String, text: String) -> Site {
        var s = Site(name: name)
        for line in text.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") else { continue }
            let key = t[..<eq].trimmingCharacters(in: .whitespaces)
            let value = t[t.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "host": s.host = value
            case "port": s.port = value
            case "username": s.username = value
            case "trusted-cert": s.trustedCert = value
            default: break
            }
        }
        return s
    }

    var confText: String {
        var t = "host = \(host)\nport = \(port)\nusername = \(username)\n"
        if !trustedCert.isEmpty { t += "trusted-cert = \(trustedCert)\n" }
        // DNS は変えない (2 拠点同時接続で取り合わないように)
        t += "set-dns = 0\npppd-use-peerdns = 0\n"
        return t
    }

    /// 入力欄の値を取り込む (前後の空白とタブは落とす。改行は落とさない)
    func withInput(name: String, host: String, port: String, username: String) -> Site {
        var s = self
        s.name = name.trimmingCharacters(in: .whitespaces)
        s.host = host.trimmingCharacters(in: .whitespaces)
        s.port = port.trimmingCharacters(in: .whitespaces)
        s.username = username.trimmingCharacters(in: .whitespaces)
        return s
    }
}

/// 保存前の入力確認の結果。retry は入力欄を出し直す、refuse は知らせるだけで終わる
enum EditCheck: Equatable {
    case ok
    case retry(String)
    case refuse(String)
}

/// 保存前の入力確認。上から順に見て最初に当たったものを返す。
/// existingNames / isDown は必要になったときだけ呼ぶ (呼ぶと接続の記録が作られるため、元と同じ順・条件で)
func checkEdit(_ site: Site, password: String, original: String?,
               existingNames: () -> [String], isDown: (String) -> Bool) -> EditCheck {
    if site.name.isEmpty || site.host.isEmpty || site.username.isEmpty { return .retry("名前・ホスト・ユーザー名は必須です。") }
    // 改行が混ざると設定ファイルに別の項目を書き足せてしまう
    if [site.host, site.port, site.username].contains(where: { $0.rangeOfCharacter(from: .newlines) != nil }) || site.host.contains(" ") {
        return .retry("ホスト・ポート・ユーザー名に改行は入れられません (ホストは空白も不可)。")
    }
    // [ ] は sudoers の規則でワイルドカードになり (別のパスの設定まで root で読ませられる)、# はそこで規則の行が切れる
    if site.name.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",:=\\\"'*?/[]#"))) != nil {
        return .retry("名前に空白や記号 , : = \\ \" ' * ? / [ ] # は使えません。")
    }
    // 設定の置き場 (APFS) は大文字小文字を区別しないので、Tokyo と tokyo は同じファイルになって上書きし合う
    if site.name != original && existingNames().contains(where: { $0 != original && $0.compare(site.name, options: .caseInsensitive) == .orderedSame }) {
        return .retry("\(site.name) はもうあります (大文字小文字だけ違う名前も同じ扱い)。")
    }
    if Int(site.port).map({ !(1...65535).contains($0) }) ?? true { return .retry("ポートは 1〜65535 の数字です。") }
    if original == nil && password.isEmpty { return .retry("パスワードを入れてください。") }
    if let o = original, o != site.name, !isDown(o) { return .refuse("\(o) は接続中です。切断してから名前を変えてください。") }
    return .ok
}

/// 編集の保存で書き込む接続先の一覧 (元の名前と新しい名前のものを除き、編集したものを最後に足す)
func sitesAfterEdit(names: [String], original: String?, site: Site, load: (String) -> Site) -> [Site] {
    var sites = names.filter { $0 != original && $0 != site.name }.map { load($0) }
    sites.append(site)
    return sites
}

/// 削除で書き込む接続先の一覧 (名前順)
func sitesAfterDelete(names: [String], deleting name: String, load: (String) -> Site) -> [Site] {
    var sites = names.filter { $0 != name }.map { load($0) }
    sites.sort { $0.name < $1.name }
    return sites
}

/// 設定フォルダのファイル名から接続先の名前を出す
func confSiteNames(_ files: [String]) -> [String] {
    files.filter { $0.hasSuffix(".conf") }.map { String($0.dropLast(5)) }.sorted()
}

/// コマンドを sh の引用符で包み、管理者権限で動かす AppleScript にする
func adminScript(_ command: [String]) -> String {
    let quoted = command.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    return "do shell script \"" + quoted.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        + "\" with administrator privileges"
}

/// 証明書 (DER) の SHA-256 を openfortivpn の trusted-cert と同じ形 (小文字 16 進) にする
func certFingerprint(_ der: Data) -> String {
    SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
}

/// 証明書を取りに行く先
// ホスト名に URL の区切り (/ ? # @ % \) が入ると、別のホストやポートを指す URL になってしまう
// (例: "a@b" はユーザー名 a のホスト b)。その時と、組み立てた結果のポートが指定と違う時は nil
func gatewayURL(host: String, port: String) -> URL? {
    if host.contains(where: { "/?#@%\\".contains($0) }) { return nil }
    guard let url = URL(string: "https://\(host):\(port)/"),
          let p = Int(port), url.port == p else { return nil }
    return url
}

// MARK: 接続の状態

enum TunnelState { case down, connecting, up }

struct TunnelStatus: Equatable {
    var state = TunnelState.down
    var lastError: String?
}

enum TunnelEvent: Equatable {
    case started               // openfortivpn (sudo) を起動できた
    case startFailed(String)   // 起動できなかった
    case output(String)        // 出力 1 行
    case terminated            // プロセスが終わった
}

enum OutputLineKind: Equatable {
    case up
    case error(String, authFailed: Bool)
    case other
}

func classifyOutputLine(_ line: String) -> OutputLineKind {
    if line.contains("Tunnel is up and running") { return .up }
    if line.hasPrefix("ERROR:") || line.contains("a password is required") {
        return .error(line.replacingOccurrences(of: "ERROR:", with: "").trimmingCharacters(in: .whitespaces),
                      authFailed: line.contains("Could not authenticate"))
    }
    return .other
}

/// 状態を進める。true を返したらキーチェーンのパスワードを消す (次の接続で聞き直す)
@discardableResult
func reduceTunnel(_ s: inout TunnelStatus, _ e: TunnelEvent) -> Bool {
    switch e {
    case .started:
        s.lastError = nil
        s.state = .connecting
    case .startFailed(let message):
        s.lastError = message
    case .output(let line):
        switch classifyOutputLine(line) {
        case .up: s.state = .up
        case .error(let message, let authFailed):
            s.lastError = message
            return authFailed
        case .other: break
        }
    case .terminated:
        s.state = .down
    }
    return false
}

/// パイプから 1 回で読めた分を文字にする。空や UTF-8 として読めないものは nil (捨てる)
func decodeOutputChunk(_ data: Data) -> String? {
    guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return nil }
    return text
}

/// 文字を行に分ける (CRLF も 1 つの区切り、空行は捨てる)
func outputLines(_ text: String) -> [Substring] {
    text.split(whereSeparator: \.isNewline)
}

/// パイプから読んだ分を行にまとめる。パイプは行や文字の途中でも区切って渡してくるので、
/// 改行 (LF / CR) が来るまで貯めてから文字にする (改行のバイトは UTF-8 の文字の途中には現れない)。
/// UTF-8 として読めない行だけ捨てる
struct OutputLineBuffer {
    private var pending = Data()

    /// 読んだ分を足し、改行まで揃った行を返す
    mutating func feed(_ data: Data) -> [String] {
        pending.append(data)
        guard let last = pending.lastIndex(where: { $0 == 0x0A || $0 == 0x0D }) else { return [] }
        let cut = pending.index(after: last)
        let complete = pending[..<cut]
        pending = Data(pending[cut...])
        return Self.lines(complete)
    }

    /// 終わった時に、改行で終わっていない最後の行を返す
    mutating func finish() -> [String] {
        defer { pending = Data() }
        return Self.lines(pending)
    }

    private static func lines(_ bytes: Data) -> [String] {
        bytes.split(whereSeparator: { $0 == 0x0A || $0 == 0x0D })
            .compactMap { decodeOutputChunk(Data($0)) }
            .flatMap { outputLines($0).map(String.init) }   // U+2028 などの改行もこれまでどおり区切る
    }
}

enum ToggleAction: Equatable { case connect, disconnect }

func toggleAction(_ state: TunnelState) -> ToggleAction {
    state != .down ? .disconnect : .connect
}

func menuTitle(_ name: String, _ state: TunnelState) -> String {
    switch state {
    case .down: return "\(name) に接続"
    case .connecting: return "\(name) 接続中… (押すと中止)"
    case .up: return "\(name) を切断"
    }
}

/// 接続項目の下に出すエラー行 (切れているときだけ)
func menuErrorTitle(_ s: TunnelStatus) -> String? {
    if let e = s.lastError, s.state == .down { return "    \(e)" }
    return nil
}

/// メニューバーのアイコン: どれかつながっていれば塗り、つながりも接続中も無ければ薄く
func iconLook(_ states: [TunnelState]) -> (symbol: String, dimmed: Bool) {
    let anyUp = states.contains { $0 == .up }
    let anyBusy = states.contains { $0 == .connecting }
    return (anyUp ? "lock.shield.fill" : "lock.shield", !anyUp && !anyBusy)
}

// MARK: パスワードを渡す

/// パスワードを 1 行で書いて閉じる。書けたら true。
/// 読み手 (sudo) が先に終わっていても落ちない: そのままだと SIGPIPE でアプリごと終わり、
/// 古い write(_:) は失敗を例外 (Objective-C) で投げてやはり落ちる。終わった理由は sudo の出力の側でメニューに出る
@discardableResult
func sendPassword(_ password: String, to h: FileHandle) -> Bool {
    _ = fcntl(h.fileDescriptor, F_SETNOSIGPIPE, 1)
    defer { try? h.close() }
    do { try h.write(contentsOf: Data((password + "\n").utf8)); return true } catch { return false }
}
