// 管理者権限で動かす AppleScript の組み立て (adminScript)・証明書の指紋・証明書を取りに行く先
import Foundation

let scriptHead = "do shell script \""
let scriptTail = "\" with administrator privileges"

/// AppleScript の文字列リテラルの中身を osascript に読ませ、文字に戻す (管理者権限は使わない。id of で符号位置を返させる)
func appleScriptDecode(_ literal: String) -> String? {
    let r = run("/usr/bin/osascript", ["-e", "return id of \"" + literal + "\""])
    guard r.status == 0 else { return nil }
    let text = String(decoding: r.out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return "" }
    var s = String.UnicodeScalarView()
    for part in text.split(separator: ",") {
        guard let v = UInt32(part.trimmingCharacters(in: .whitespaces)), let u = Unicode.Scalar(v) else { return nil }
        s.append(u)
    }
    return String(s)
}

/// 組み立てた AppleScript を、権限なしで「文字列として読む → sh -c で動かす」まで通し、sh が受け取った引数を返す
func roundTrip(_ args: [String], printer: String) -> (decoded: String?, received: [String]?) {
    let script = adminScript(["/bin/sh", printer] + args)
    guard script.hasPrefix(scriptHead), script.hasSuffix(scriptTail) else { return (nil, nil) }
    let literal = String(script.dropFirst(scriptHead.count).dropLast(scriptTail.count))
    guard let decoded = appleScriptDecode(literal) else { return (nil, nil) }
    let r = run("/bin/sh", ["-c", decoded])
    guard r.status == 0 else { return (decoded, nil) }
    var parts = r.out.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    if parts.last == "" { parts.removeLast() }
    return (decoded, parts)
}

func registerScriptTests() {
    let F = "管理者スクリプト"
    test(F, .ep, "ふつうの引数は 1 つずつ単一引用符で包む") { t in
        t.eq(adminScript(["/bin/sh", "/Applications/FortiVPNMenu.app/Contents/Resources/setup.sh", "alice", "/tmp/fortivpn-menu-1/東京.conf"]),
             #"do shell script "'/bin/sh' '/Applications/FortiVPNMenu.app/Contents/Resources/setup.sh' 'alice' '/tmp/fortivpn-menu-1/東京.conf'" with administrator privileges"#)
    }
    test(F, .ep, "単一引用符は '\\'' にし、その \\ を AppleScript 用に \\\\ にする") { t in
        t.eq(adminScript(["it's"]), #"do shell script "'it'\\''s'" with administrator privileges"#)
    }
    test(F, .ep, "二重引用符は AppleScript 用に \\\" にする") { t in
        t.eq(adminScript([#"a"b"#]), #"do shell script "'a\"b'" with administrator privileges"#)
    }
    test(F, .ep, "\\ は AppleScript 用に \\\\ にする") { t in
        t.eq(adminScript([#"a\b"#]), #"do shell script "'a\\b'" with administrator privileges"#)
    }
    test(F, .ep, "$ ` 改行は単一引用符の中でそのまま") { t in
        t.eq(adminScript(["$HOME `id`\nx"]), "do shell script \"'$HOME `id`\nx'\" with administrator privileges")
    }
    test(F, .bv, "引数なし・空の引数") { t in
        t.eq(adminScript([]), #"do shell script "" with administrator privileges"#)
        t.eq(adminScript([""]), #"do shell script "''" with administrator privileges"#)
        t.eq(adminScript(["", ""]), #"do shell script "'' ''" with administrator privileges"#)
    }

    // 外のコマンドを使う検査 (権限は使わない)
    let dir = tempDir()
    let printer = dir.appendingPathComponent("printargs.sh").path
    try! "for a do printf '%s\\0' \"$a\"; done\n".write(toFile: printer, atomically: true, encoding: .utf8)

    test(F, .security, "シェルへの差し込み: 引数の中の '; touch …; ' は動かず、そのまま 1 つの引数で届く") { t in
        let marker = dir.appendingPathComponent("pwned-sh").path
        let evil = ["x'; touch \(marker); '", "$(touch \(marker))", "`touch \(marker)`", "a\ntouch \(marker)"]
        let r = roundTrip(evil, printer: printer)
        t.eq(r.received, evil)
        t.eq(FileManager.default.fileExists(atPath: marker), false, "差し込まれたコマンドが動いた")
    }
    test(F, .security, "AppleScript への差し込み: \" & (do shell script …) & \" は文字列のまま") { t in
        let marker = dir.appendingPathComponent("pwned-as").path
        let evil = ["\" & (do shell script \"touch \(marker)\") & \"", "\\\" & (do shell script \"touch \(marker)\") & \\\""]
        let r = roundTrip(evil, printer: printer)
        t.eq(r.received, evil)
        t.eq(FileManager.default.fileExists(atPath: marker), false, "差し込まれた AppleScript が動いた")
    }
    test(F, .prop, "でたらめな引数 (' \" \\ $ ` 改行 CR タブ 絵文字…) が AppleScript と sh を通ってそのまま届く") { t in
        var g = rng(6)
        let pool: [Character] = ["a", "Z", "0", "'", "\"", "\\", "$", "`", "\n", "\r", " ", "\t", ";", "|", "&", "(", ")", "*", "?", "~", "#", "!", "{", "}",
                                 "<", ">", "%", "é", "東", "😀", "\u{2028}", "-"]
        for _ in 0..<shellN {
            let args = (0..<Int.random(in: 1...4, using: &g)).map { _ in randomString(&g, pool: pool, maxLen: 10) }
            let r = roundTrip(args, printer: printer)
            if r.received != args {
                t.fail("届いた引数が違う: \(String(reflecting: args)) → \(String(reflecting: r.received)) (AppleScript で読んだ文字列: \(String(reflecting: r.decoded)))"); return
            }
        }
    }

    let C = "証明書"
    test(C, .ep, "指紋は SHA-256 の小文字 16 進 64 桁 (1 桁の値も 0 を補う)") { t in
        t.eq(certFingerprint(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
    test(C, .bv, "空のデータの指紋") { t in
        t.eq(certFingerprint(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }
    test(C, .ep, "取りに行く先はホストとポートをそのまま使う") { t in
        t.eq(gatewayURL(host: "vpn.example.com", port: "10443")?.absoluteString, "https://vpn.example.com:10443/")
        t.eq(gatewayURL(host: "192.0.2.1", port: "443")?.port, 443)
        t.eq(gatewayURL(host: "[2001:db8::1]", port: "8443")?.absoluteString, "https://[2001:db8::1]:8443/")
    }
    test(C, .ep, "URL にできないホスト・ポートは作らない (タブ・全角空白・+443 は入力確認を通るがここで失敗する)", pinned: true) { t in
        t.eq(gatewayURL(host: "a\tb", port: "443"), nil)
        t.eq(gatewayURL(host: "a\u{3000}b", port: "443"), nil)
        t.eq(gatewayURL(host: "h", port: "+443"), nil)
        t.eq(gatewayURL(host: "b.example:8443", port: "443"), nil)
    }
    test(C, .security, "証明書を確かめる相手は openfortivpn がつなぐ相手と同じ (違うなら URL を作らない)") { t in
        for (h, p) in [("a@b.example", "10443"), ("b.example#x", "10443"), ("b.example/x", "10443"), ("b.example?x", "10443"), ("a%41b.example", "10443")] {
            guard let u = gatewayURL(host: h, port: p) else { continue }
            t.ok(u.host == h && u.port == Int(p), "\(h) ポート \(p) を入れたのに \(u.host ?? "-"):\(u.port.map(String.init) ?? "既定 443") の証明書を見る")
        }
    }
}
