// 設定ファイルの読み書き (Site.parse / Site.load / confText) と接続先一覧の組み立て
import Foundation

func fields(_ s: Site) -> [String] { [s.name, s.host, s.port, s.username, s.trustedCert] }

func registerSiteTests() {
    let F = "設定ファイル"

    // MARK: 同値分割 (読み取り)
    test(F, .ep, "4 項目をそのまま読む") { t in
        let s = Site.parse(name: "東京", text: "host = vpn.example.com\nport = 10443\nusername = alice\ntrusted-cert = 0a1b\n")
        t.eq(fields(s), ["東京", "vpn.example.com", "10443", "alice", "0a1b"])
    }
    test(F, .ep, "項目が無ければ既定値 (ポートは 443)") { t in
        t.eq(fields(Site.parse(name: "n", text: "")), ["n", "", "443", "", ""])
        t.eq(fields(Site.parse(name: "n", text: "set-dns = 1\n")), ["n", "", "443", "", ""])
    }
    test(F, .ep, "# で始まる行は飛ばす (前に空白があっても)") { t in
        let s = Site.parse(name: "n", text: "# host = a\n   \t# port = 1\nhost = b\n")
        t.eq(fields(s), ["n", "b", "443", "", ""])
    }
    test(F, .ep, "= の無い行は飛ばす") { t in
        t.eq(fields(Site.parse(name: "n", text: "host b\nusername\nhost = c")), ["n", "c", "443", "", ""])
    }
    test(F, .ep, "同じ項目が複数あれば最後のものが勝つ") { t in
        t.eq(fields(Site.parse(name: "n", text: "host = a\nport = 1\nhost = b\nport = 2\n")), ["n", "b", "2", "", ""])
    }
    test(F, .ep, "キーと値の前後の空白・タブは落とす (値の中の空白は残す)") { t in
        t.eq(fields(Site.parse(name: "n", text: "  host\t=\t a b \t\nusername=x")), ["n", "a b", "443", "x", ""])
    }
    test(F, .ep, "値の中の = はそのまま (最初の = で分ける)") { t in
        t.eq(Site.parse(name: "n", text: "username = a=b = c").username, "a=b = c")
    }
    test(F, .ep, "キーは大文字小文字を区別する", pinned: true) { t in
        t.eq(fields(Site.parse(name: "n", text: "Host = x\nPORT = 1\n")), ["n", "", "443", "", ""])
    }
    test(F, .ep, "行の途中の # は値の一部", pinned: true) { t in
        t.eq(Site.parse(name: "n", text: "host = a # c").host, "a # c")
    }
    test(F, .ep, "CRLF の行も読める") { t in
        t.eq(fields(Site.parse(name: "n", text: "host = a\r\nport = 1\r\nusername = u\r\n")), ["n", "a", "1", "u", ""])
    }
    test(F, .ep, "改行以外の行区切り (VT FF NEL U+2028 U+2029) でも行を分ける", pinned: true) { t in
        for sep in ["\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}", "\r"] {
            t.eq(fields(Site.parse(name: "n", text: "host = a\(sep)port = 1")), ["n", "a", "1", "", ""], "区切り \(sep.unicodeScalars.first!.value)")
        }
    }
    test(F, .bv, "値が空 (host =) は空文字") { t in
        t.eq(Site.parse(name: "n", text: "host = x\nhost =").host, "")
        t.eq(Site.parse(name: "n", text: "port=").port, "")
    }
    test(F, .bv, "= だけの行・キーが空の行は何も変えない") { t in
        t.eq(fields(Site.parse(name: "n", text: "=\n = x\n")), ["n", "", "443", "", ""])
    }
    test(F, .ep, "似た名前のキー (trusted-cert の綴り違い・前に空白入り) は読まない") { t in
        t.eq(Site.parse(name: "n", text: "trusted_cert = a\ntrusted - cert = b\ntrusted-cert= c").trustedCert, "c")
    }

    // MARK: 書き出し
    test(F, .ep, "confText: 証明書ありの形") { t in
        let s = Site(name: "n", host: "h", port: "10443", username: "u", trustedCert: "ab")
        t.eq(s.confText, "host = h\nport = 10443\nusername = u\ntrusted-cert = ab\nset-dns = 0\npppd-use-peerdns = 0\n")
    }
    test(F, .bv, "confText: 証明書が空なら trusted-cert 行を書かない") { t in
        let s = Site(name: "n", host: "h", port: "443", username: "u", trustedCert: "")
        t.eq(s.confText, "host = h\nport = 443\nusername = u\nset-dns = 0\npppd-use-peerdns = 0\n")
    }
    test(F, .ep, "手で足した項目 (realm など) は保存で消え、set-dns は 0 に戻る", pinned: true) { t in
        let s = Site.parse(name: "n", text: "host = h\nport = 1\nusername = u\nrealm = r\nset-dns = 1\notp = 123\n")
        t.eq(s.confText, "host = h\nport = 1\nusername = u\nset-dns = 0\npppd-use-peerdns = 0\n")
    }

    // MARK: 異常系 (ファイルから読む)
    test(F, .error, "load: ファイルが無ければ名前だけの既定値 (中途半端な値を持たない)") { t in
        let d = tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        t.eq(fields(Site.load("無い", dir: d.path)), ["無い", "", "443", "", ""])
        t.eq(fields(Site.load("x", dir: d.path + "/no-such-dir")), ["x", "", "443", "", ""])
    }
    test(F, .error, "load: 普通のファイルは読める") { t in
        let d = tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try! "host = h\nport = 8443\nusername = u\n".write(toFile: d.path + "/a.conf", atomically: true, encoding: .utf8)
        t.eq(fields(Site.load("a", dir: d.path)), ["a", "h", "8443", "u", ""])
    }
    test(F, .error, "load: UTF-8 でないファイルは全部既定値 (一部だけ読むことはない)", pinned: true) { t in
        let d = tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try! Data("host = h\nusername = caf\u{E9}\n".utf8.map { $0 } + [0xE9, 0x0A]).write(to: d.appendingPathComponent("a.conf"))
        t.eq(fields(Site.load("a", dir: d.path)), ["a", "", "443", "", ""])
    }
    test(F, .error, "load: 読めない権限のファイルは既定値", pinned: true) { t in
        if getuid() == 0 { t.fail("root では試せない"); return }
        let d = tempDir(); defer { chmod(d.path + "/a.conf", 0o644); try? FileManager.default.removeItem(at: d) }
        try! "host = h\n".write(toFile: d.path + "/a.conf", atomically: true, encoding: .utf8)
        chmod(d.path + "/a.conf", 0)
        t.eq(fields(Site.load("a", dir: d.path)), ["a", "", "443", "", ""])
    }
    test(F, .error, "load: 同じ名前のフォルダは既定値") { t in
        let d = tempDir(); defer { try? FileManager.default.removeItem(at: d) }
        try! FileManager.default.createDirectory(atPath: d.path + "/a.conf", withIntermediateDirectories: false)
        t.eq(fields(Site.load("a", dir: d.path)), ["a", "", "443", "", ""])
    }
    test(F, .error, "壊れた行が混ざっても、正しい行だけを読む") { t in
        let s = Site.parse(name: "n", text: "\u{0}\u{1}garbage\n=\n==\nhost == x\nport = 1\n\u{FFFD}\u{FFFD}\nusername = u")
        t.eq(fields(s), ["n", "= x", "1", "u", ""])
    }

    // MARK: 性質: 書いて読むと戻る
    test(F, .prop, "有効な接続先は confText → parse で元に戻る") { t in
        var g = rng(1)
        let pool: [Character] = Array("abcxyz019.-_@#=:/ \tAZé東京\u{0301}\u{3000}\u{A0}!$%")
        var valid = 0
        for _ in 0..<fuzzN {
            let raw = Site(name: "n").withInput(name: "n",
                                                host: randomString(&g, pool: pool, maxLen: 12),
                                                port: String(Int.random(in: 1...65535, using: &g)),
                                                username: randomString(&g, pool: pool, maxLen: 12))
            var s = raw
            s.trustedCert = Bool.random(using: &g) ? "" : String((0..<64).map { _ in Array("0123456789abcdef").randomElement(using: &g)! })
            guard checkEdit(s, password: "p", original: nil, existingNames: { [] }, isDown: { _ in true }) == .ok else { continue }
            valid += 1
            let back = Site.parse(name: s.name, text: s.confText)
            if fields(back) != fields(s) { t.fail("戻らない: \(String(reflecting: fields(s))) → \(String(reflecting: fields(back)))"); break }
        }
        t.ok(valid >= fuzzN / 4, "有効な例が少なすぎる: \(valid)")
    }

    // MARK: セキュリティ: 設定ファイルへの項目の書き足し
    test(F, .security, "入力確認を通った値は、openfortivpn (\\n 区切り) でもこのアプリ (改行類で区切り) でも同じ項目だけになる") { t in
        var g = rng(2)
        // 差し込みに使える文字は 1 回ずつ、ふつうの文字は多めに入れて、確認を通る例も十分に作る
        let safe: [Character] = ["a", "b", "1", "\t", "=", "#", "p", "o", "r", "t", "h", "s", "-", "\u{3000}", "é", "\u{0}"]
        let inject: [Character] = [" ", "\n", "\r", "\r\n", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"]
        let pool = safe + safe + safe + inject
        var checked = 0
        for _ in 0..<fuzzN {
            var s = Site(name: "n")
            s.host = "h" + randomString(&g, pool: pool, maxLen: 6)
            s.port = Bool.random(using: &g) ? "443" : "4" + randomString(&g, pool: ["4", "3", "\n", "\u{2028}", "\u{0B}"], maxLen: 3)
            s.username = "u" + randomString(&g, pool: pool, maxLen: 6)
            guard checkEdit(s, password: "p", original: nil, existingNames: { [] }, isDown: { _ in true }) == .ok else { continue }
            checked += 1
            let byLF = s.confText.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map { $0.prefix { $0 != " " } }
            let byApp = s.confText.split(whereSeparator: \.isNewline).map { $0.prefix { $0 != " " } }
            let want = ["host", "port", "username", "set-dns", "pppd-use-peerdns"]
            if byLF.map(String.init) != want || byApp.map(String.init) != want {
                t.fail("項目が増えた/崩れた: \(String(reflecting: s.host)) \(String(reflecting: s.port)) \(String(reflecting: s.username))"); break
            }
        }
        t.ok(checked >= fuzzN / 10, "確認を通った例が少なすぎる: \(checked)")
    }

    // MARK: ファズ
    test(F, .fuzz, "でたらめなバイト列を読んでも落ちず、値は改行を含まず前後の空白も無い") { t in
        var g = rng(3)
        let tokens = ["host", "port", "username", "trusted-cert", "=", " ", "\t", "#", "\n", "\r", "\u{2028}", "\u{85}", "x", "東"]
        for i in 0..<fuzzN {
            let text: String
            if i % 2 == 0 {
                let bytes = (0..<Int.random(in: 0...80, using: &g)).map { _ in UInt8.random(in: 0...255, using: &g) }
                text = String(decoding: bytes, as: UTF8.self)
            } else {
                text = (0..<Int.random(in: 0...30, using: &g)).map { _ in tokens.randomElement(using: &g)! }.joined()
            }
            let s = Site.parse(name: "n", text: text)
            for v in [s.host, s.port, s.username, s.trustedCert] {
                if v.contains(where: \.isNewline) { t.fail("値に改行: \(String(reflecting: text))"); return }
                if v != v.trimmingCharacters(in: .whitespaces) { t.fail("値の前後に空白: \(String(reflecting: text))"); return }
            }
        }
    }

    // MARK: 一覧の組み立て
    let G = "接続先一覧"
    test(G, .ep, "設定フォルダのファイル名から名前を出す (.conf で終わるものだけ、並べ替え)") { t in
        t.eq(confSiteNames(["b.conf", "a.conf", "x.conf.bak", "noext", "z.conf.conf", "東京.conf"]), ["a", "b", "z.conf", "東京"])
    }
    test(G, .bv, "拡張子の大文字・.conf だけの名前", pinned: true) { t in
        t.eq(confSiteNames(["y.CONF", ".conf", "conf", "a.conf"]), ["", "a"])
    }
    test(G, .ep, "並びは Swift の文字列順 (大文字が先)", pinned: true) { t in
        t.eq(confSiteNames(["b.conf", "B.conf", "a.conf", "_.conf"]), ["B", "_", "a", "b"])
    }
    test(G, .ep, "編集: 元の名前と新しい名前を除いて読み、編集したものを最後に足す (並べ替えない)") { t in
        var loaded: [String] = []
        let r = sitesAfterEdit(names: ["a", "b", "c", "d"], original: "b", site: Site(name: "d", host: "new"), load: { loaded.append($0); return Site(name: $0, host: "old-\($0)") })
        t.eq(loaded, ["a", "c"])
        t.eq(r.map(\.name), ["a", "c", "d"])
        t.eq(r.map(\.host), ["old-a", "old-c", "new"])
    }
    test(G, .ep, "追加: 既存を全部読み、新しいものを最後に足す") { t in
        let r = sitesAfterEdit(names: ["b", "a"], original: nil, site: Site(name: "c"), load: { Site(name: $0) })
        t.eq(r.map(\.name), ["b", "a", "c"])
    }
    test(G, .bv, "大文字小文字だけの名前変更 (Tokyo → tokyo) は元を除く") { t in
        let r = sitesAfterEdit(names: ["Tokyo", "osaka"], original: "Tokyo", site: Site(name: "tokyo"), load: { Site(name: $0) })
        t.eq(r.map(\.name), ["osaka", "tokyo"])
    }
    test(G, .error, "他の接続先が読めないと空の値のまま書き戻す", pinned: true) { t in
        let r = sitesAfterEdit(names: ["a"], original: nil, site: Site(name: "b", host: "h"), load: { Site.load($0, dir: "/nonexistent-fortivpn-test") })
        t.eq(r.map(fields), [["a", "", "443", "", ""], ["b", "h", "443", "", ""]])
    }
    test(G, .ep, "削除: 消すもの以外を読み、名前順に並べる") { t in
        var loaded: [String] = []
        let r = sitesAfterDelete(names: ["c", "a", "b"], deleting: "b", load: { loaded.append($0); return Site(name: $0) })
        t.eq(loaded, ["c", "a"])
        t.eq(r.map(\.name), ["a", "c"])
    }
    test(G, .bv, "削除: 最後の 1 件を消すと空、無い名前を消すと全部残る") { t in
        t.eq(sitesAfterDelete(names: ["a"], deleting: "a", load: { Site(name: $0) }).map(\.name), [])
        t.eq(sitesAfterDelete(names: ["b", "a"], deleting: "x", load: { Site(name: $0) }).map(\.name), ["a", "b"])
    }
}
