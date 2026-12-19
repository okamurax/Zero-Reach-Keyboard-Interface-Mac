// FortiVPNMenu: openfortivpn をメニューバーから接続・切断するだけの小さなアプリ。
// 本体 (Hammerspoon / DownloadsShelf) とは独立したサブプロジェクト。使わなくなったらフォルダごと消せる。
//
// 仕組み:
//   * 接続先は /etc/fortivpn-menu/<名前>.conf (root 所有の openfortivpn 設定ファイル)。1 ファイル = 1 拠点
//   * 追加・編集・削除はメニューから。保存のときだけ管理者パスワードを聞き、同梱の setup.sh が /etc と sudoers を書き直す
//   * ゲートウェイの証明書は保存時に取りに行き、指紋を見せて確認してから trusted-cert に書く
//   * 接続は `sudo -n openfortivpn -c <conf>`。sudoers でこの組み合わせだけパスワード無しにしてある (setup.sh)
//   * パスワードはログインキーチェーンに保存し、openfortivpn の標準入力へ渡す (設定ファイルやコマンド行には書かない)
//   * 拠点ごとに別プロセスなので同時接続できる。切断はそのプロセスに SIGTERM (sudo が子へ中継する)
// 画面や OS の機能に依らない部分 (設定ファイル・入力確認・出力の読み取り・状態) は FortiVPNCore.swift
import AppKit
import Security

let openfortivpn = "/opt/homebrew/bin/openfortivpn"
let keychainService = "fortivpn-menu"

enum Keychain {
    static func password(_ site: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: keychainService,
                                kSecAttrAccount as String: site,
                                kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func save(_ site: String, _ pass: String) {
        delete(site)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: keychainService,
                                kSecAttrAccount as String: site,
                                kSecValueData as String: Data(pass.utf8)]
        SecItemAdd(q as CFDictionary, nil)
    }
    static func delete(_ site: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: keychainService,
                                kSecAttrAccount as String: site]
        SecItemDelete(q as CFDictionary)
    }
}

/// ゲートウェイに TLS でつなぎ、証明書の SHA-256 (openfortivpn の trusted-cert と同じ形) と名前を取る。
/// 1 回ごとに作り直す (使い回すと、前の回の後始末が次の回の結果の受け取り先を消してしまう)
final class CertFetcher: NSObject, URLSessionDelegate {
    private var digest: String?
    private var subject: String?

    static func fetch(host: String, port: String, _ done: @escaping (_ digest: String?, _ subject: String?, _ error: String?) -> Void) {
        guard let url = gatewayURL(host: host, port: port) else { done(nil, nil, "アドレスが正しくありません"); return }
        let fetcher = CertFetcher()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: cfg, delegate: fetcher, delegateQueue: .main)
        session.dataTask(with: url) { _, _, error in
            session.finishTasksAndInvalidate()
            // 結果は次の周回で渡す (ここで続きのダイアログを出すと、この通信の後始末より先に次の通信が始まる)
            DispatchQueue.main.async {
                if let d = fetcher.digest { done(d, fetcher.subject, nil) }
                else { done(nil, nil, error?.localizedDescription ?? "証明書を取れませんでした") }
            }
        }.resume()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let trust = challenge.protectionSpace.serverTrust,
           let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first {
            digest = certFingerprint(SecCertificateCopyData(leaf) as Data)
            subject = SecCertificateCopySubjectSummary(leaf) as String?
        }
        // 証明書を見るだけでよいので、ここで打ち切る
        completionHandler(.cancelAuthenticationChallenge, nil)
    }
}

final class Tunnel {
    let name: String
    var conf: String { "\(confDir)/\(name).conf" }
    var status = TunnelStatus()
    var state: TunnelState { status.state }
    var lastError: String? { status.lastError }
    var process: Process?
    private var outputBuffer = OutputLineBuffer()   // メインスレッドだけで触る
    var onChange: () -> Void = {}

    init(name: String) { self.name = name }

    func connect(password: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", openfortivpn, "-c", conf]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        p.standardError = output
        outputBuffer = OutputLineBuffer()
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        p.terminationHandler = { [weak self] _ in
            output.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.process = nil
                // 改行で終わっていない最後の行 (終わり際のエラーなど) も読んでから終了にする
                for line in self.outputBuffer.finish() where reduceTunnel(&self.status, .output(line)) { Keychain.delete(self.name) }
                reduceTunnel(&self.status, .terminated)
                self.onChange()
            }
        }
        do { try p.run() } catch {
            reduceTunnel(&status, .startFailed(error.localizedDescription))
            onChange()
            return
        }
        process = p
        reduceTunnel(&status, .started)
        onChange()
        // パスワードは標準入力から 1 行で渡す (openfortivpn は端末でなければ stdin から読む)
        sendPassword(password, to: input.fileHandleForWriting)
    }

    func disconnect() { process?.terminate() }

    private func consume(_ data: Data) {
        for line in outputBuffer.feed(data) {
            if reduceTunnel(&status, .output(line)) { Keychain.delete(name) }  // 次の接続で聞き直す
        }
        onChange()
    }
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var tunnels: [String: Tunnel] = [:]
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        updateIcon()
        // build.sh の pkill・kill などで止められても、普通の「終了」と同じく接続を切ってから終わる
        // (既定のままだと即座に終わり、openfortivpn が動いたまま残る)。SIGKILL は受け止められない
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler { NSApp.terminate(nil) }
            s.resume()
            signalSources.append(s)
        }
    }

    func applicationWillTerminate(_ n: Notification) {
        for t in tunnels.values { t.disconnect() }
        for t in tunnels.values { t.process?.waitUntilExit() }
    }

    func siteNames() -> [String] {
        confSiteNames((try? FileManager.default.contentsOfDirectory(atPath: confDir)) ?? [])
    }

    func tunnel(_ name: String) -> Tunnel {
        if let t = tunnels[name] { return t }
        let t = Tunnel(name: name)
        t.onChange = { [weak self] in self?.updateIcon() }
        tunnels[name] = t
        return t
    }

    // メニューは開くたびに作り直す (設定ファイルの追加・削除もそのまま反映される)
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let names = siteNames()
        if names.isEmpty {
            menu.addItem(withTitle: "\(confDir) に接続先がありません", action: nil, keyEquivalent: "")
        }
        for name in names {
            let t = tunnel(name)
            let mi = NSMenuItem(title: menuTitle(name, t.state), action: #selector(toggle(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = name
            mi.state = t.state == .up ? .on : .off
            menu.addItem(mi)
            if let e = menuErrorTitle(t.status) {
                let err = NSMenuItem(title: e, action: nil, keyEquivalent: "")
                err.isEnabled = false
                menu.addItem(err)
            }
        }
        menu.addItem(.separator())
        let add = NSMenuItem(title: "接続先を追加…", action: #selector(addSite), keyEquivalent: "")
        add.target = self
        menu.addItem(add)
        if !names.isEmpty {
            for (title, action) in [("接続先を編集", #selector(editSite(_:))), ("接続先を削除", #selector(deleteSite(_:)))] {
                let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                let sub = NSMenu()
                for name in names {
                    let mi = NSMenuItem(title: name, action: action, keyEquivalent: "")
                    mi.target = self
                    mi.representedObject = name
                    sub.addItem(mi)
                }
                parent.submenu = sub
                menu.addItem(parent)
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }

    // MARK: 接続先の追加・編集・削除

    @objc func addSite() { edit(Site(), original: nil) }

    @objc func editSite(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        edit(Site.load(name), original: name)
    }

    @objc func deleteSite(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        if tunnel(name).state != .down { message("\(name) は接続中です。切断してから削除してください。"); return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "\(name) を削除しますか?"
        alert.addButton(withTitle: "削除")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        install(sitesAfterDelete(names: siteNames(), deleting: name, load: { Site.load($0) })) { [self] ok in
            guard ok else { return }
            Keychain.delete(name)
            tunnels[name] = nil
        }
    }

    /// 入力欄を出し、保存なら証明書を確かめてから書き込む。入力が足りなければもう一度出す
    func edit(_ start: Site, original: String?, password startPassword: String = "") {
        NSApp.activate(ignoringOtherApps: true)
        let fields: [(String, NSTextField)] = [
            ("名前", NSTextField(string: start.name)),
            ("ホスト", NSTextField(string: start.host)),
            ("ポート", NSTextField(string: start.port)),
            ("ユーザー名", NSTextField(string: start.username)),
            ("パスワード", NSSecureTextField(string: startPassword)),
        ]
        fields[4].1.placeholderString = original == nil ? "" : "変えないなら空のまま"
        let grid = NSGridView(views: fields.map { [NSTextField(labelWithString: $0.0), $0.1] })
        grid.column(at: 0).xPlacement = .trailing
        grid.rowSpacing = 8
        for (_, f) in fields { f.widthAnchor.constraint(equalToConstant: 240).isActive = true }
        grid.frame = NSRect(x: 0, y: 0, width: 330, height: 5 * 22 + 4 * 8)

        let alert = NSAlert()
        alert.messageText = original == nil ? "接続先を追加" : "\(original!) を編集"
        alert.informativeText = "保存するときに管理者のパスワードを聞きます。"
        alert.accessoryView = grid
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "キャンセル")
        alert.window.initialFirstResponder = fields[0].1
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        var site = start.withInput(name: fields[0].1.stringValue, host: fields[1].1.stringValue,
                                   port: fields[2].1.stringValue, username: fields[3].1.stringValue)
        let password = fields[4].1.stringValue
        let retry = { (why: String) in
            self.message(why)
            self.edit(site, original: original, password: password)
        }
        switch checkEdit(site, password: password, original: original,
                         existingNames: { self.siteNames() }, isDown: { self.tunnel($0).state == .down }) {
        case .ok: break
        case .retry(let why): retry(why); return
        case .refuse(let why): message(why); return
        }

        CertFetcher.fetch(host: site.host, port: site.port) { [self] digest, subject, error in
            guard let digest else { retry("ゲートウェイにつながりません: \(error ?? "")"); return }
            if digest != site.trustedCert {
                NSApp.activate(ignoringOtherApps: true)
                let a = NSAlert()
                a.messageText = "この証明書を信用しますか?"
                a.informativeText = "\(site.host):\(site.port)\n\(subject ?? "")\n\nSHA-256:\n\(digest)"
                    + (site.trustedCert.isEmpty ? "" : "\n\n前に信用していた証明書と違います。")
                a.addButton(withTitle: "信用して保存")
                a.addButton(withTitle: "キャンセル")
                guard a.runModal() == .alertFirstButtonReturn else { return }
                site.trustedCert = digest
            }
            install(sitesAfterEdit(names: siteNames(), original: original, site: site, load: { Site.load($0) })) { [self] ok in
                guard ok else { return }
                if let o = original, o != site.name {
                    if password.isEmpty, let old = Keychain.password(o) { Keychain.save(site.name, old) }
                    Keychain.delete(o)
                    tunnels[o] = nil
                }
                if !password.isEmpty { Keychain.save(site.name, password) }
            }
        }
    }

    /// 接続先の一覧をそっくり書き込む。設定ファイルを一時フォルダに書き、同梱の setup.sh を管理者権限で動かす
    func install(_ sites: [Site], _ done: @escaping (Bool) -> Void) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("fortivpn-menu-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
            var args = [Bundle.main.path(forResource: "setup", ofType: "sh")!, NSUserName()]
            for s in sites {
                let f = tmp.appendingPathComponent("\(s.name).conf")
                try s.confText.write(to: f, atomically: true, encoding: .utf8)
                args.append(f.path)
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", adminScript(["/bin/sh"] + args)]
            let err = Pipe()
            p.standardError = err
            p.terminationHandler = { p in
                let text = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                try? FileManager.default.removeItem(at: tmp)
                DispatchQueue.main.async {
                    // 管理者パスワードの入力をキャンセルしたとき (-128) は黙って戻る
                    if p.terminationStatus != 0 && !text.contains("-128") { self.message("保存できませんでした:\n\(text)") }
                    done(p.terminationStatus == 0)
                }
            }
            try p.run()
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            message("保存できませんでした: \(error.localizedDescription)")
            done(false)
        }
    }

    func message(_ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = text
        a.runModal()
    }

    @objc func toggle(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String else { return }
        let t = tunnel(name)
        if toggleAction(t.state) == .disconnect { t.disconnect(); return }
        guard let pass = Keychain.password(name) ?? askPassword(name) else { return }
        t.connect(password: pass)
    }

    func askPassword(_ name: String) -> String? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "\(name) のパスワード"
        alert.informativeText = "キーチェーンに保存し、次回からは聞きません。"
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "接続")
        alert.addButton(withTitle: "キャンセル")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return nil }
        Keychain.save(name, field.stringValue)
        return field.stringValue
    }

    func updateIcon() {
        let look = iconLook(tunnels.values.map(\.state))
        let img = NSImage(systemSymbolName: look.symbol, accessibilityDescription: "VPN")
        img?.isTemplate = true
        item.button?.image = img
        item.button?.appearsDisabled = look.dimmed
    }
}

// ファイルが 2 つになったので、始まりは @main で示す (2 ファイル以上だと地の文の実行文が書けない)。
// delegate は弱参照なので、run の間 App を確実に生かしておく (元はグローバル変数で生きていた)
@main enum Main {
    static func main() {
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
