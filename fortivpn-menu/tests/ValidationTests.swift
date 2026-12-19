// 保存前の入力確認 (checkEdit) と入力欄の取り込み (withInput)
import Foundation

let mRequired = "名前・ホスト・ユーザー名は必須です。"
let mNewline = "ホスト・ポート・ユーザー名に改行は入れられません (ホストは空白も不可)。"
let mName = "名前に空白や記号 , : = \\ \" ' * ? / [ ] # は使えません。"
func mDup(_ n: String) -> String { "\(n) はもうあります (大文字小文字だけ違う名前も同じ扱い)。" }
let mPort = "ポートは 1〜65535 の数字です。"
let mPass = "パスワードを入れてください。"
func mBusy(_ o: String) -> String { "\(o) は接続中です。切断してから名前を変えてください。" }

func chk(name: String = "tokyo", host: String = "vpn.example.com", port: String = "443", user: String = "alice",
         pass: String = "pw", original: String? = nil, existing: [String] = [], down: Bool = true) -> EditCheck {
    checkEdit(Site(name: name, host: host, port: port, username: user), password: pass, original: original,
              existingNames: { existing }, isDown: { _ in down })
}

func registerValidationTests() {
    let F = "入力確認"

    // MARK: 名前
    test(F, .ep, "名前: ふつうの名前・日本語の名前は通る (ASCII に限らない)", pinned: true) { t in
        for n in ["tokyo", "Tokyo-2", "東京", "a.b", "a_b", "-c", "..", "😀"] { t.eq(chk(name: n), .ok, n) }
    }
    test(F, .bv, "名前: 1 文字は通る、空は必須エラー") { t in
        t.eq(chk(name: "a"), .ok)
        t.eq(chk(name: ""), .retry(mRequired))
    }
    test(F, .ep, "名前: 禁止記号 , : = \\ \" ' * ? / はそれぞれ弾く") { t in
        for c in [",", ":", "=", "\\", "\"", "'", "*", "?", "/"] {
            t.eq(chk(name: "a\(c)b"), .retry(mName), "記号 \(c)")
            t.eq(chk(name: c), .retry(mName), "記号だけ \(c)")
        }
    }
    test(F, .ep, "名前: 空白・タブ・全角空白・改行類は弾く") { t in
        for c in [" ", "\t", "\u{3000}", "\u{A0}", "\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"] {
            t.eq(chk(name: "a\(c)b"), .retry(mName), "U+\(String(c.unicodeScalars.first!.value, radix: 16))")
        }
    }
    test(F, .security, "名前: sudoers でワイルドカードになる [ ] と行を切る # は弾く (S1/S2)") { t in
        for n in ["a[b", "a]b", "a#b", "a#1", "..[!x]..[!x]tmp[!x]evil", "[", "]", "#"] { t.eq(chk(name: n), .retry(mName), n) }
    }
    test(F, .ep, "名前: ! だけなら通る (角かっこの外の ! は fnmatch でも文字そのもの)") { t in
        t.eq(chk(name: "a!b"), .ok)
    }
    test(F, .bv, "名前: 長さの上限は無い (300 文字でも通る)", pinned: true) { t in
        t.eq(chk(name: String(repeating: "a", count: 300)), .ok)
    }

    // MARK: ホスト
    test(F, .ep, "ホスト: 名前・IPv4・IPv6 は通る") { t in
        for h in ["vpn.example.com", "192.0.2.1", "[2001:db8::1]", "東京.example"] { t.eq(chk(host: h), .ok, h) }
    }
    test(F, .ep, "ホスト: 空は必須エラー、空白入りは弾く") { t in
        t.eq(chk(host: ""), .retry(mRequired))
        t.eq(chk(host: "a b"), .retry(mNewline))
    }
    test(F, .ep, "ホスト: 改行類 (LF CR VT FF NEL U+2028 U+2029) は弾く") { t in
        for c in ["\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"] { t.eq(chk(host: "a\(c)b"), .retry(mNewline)) }
    }
    test(F, .ep, "ホスト: タブ・全角空白・NBSP は入力確認では通る (後の証明書取得で失敗する)", pinned: true) { t in
        for h in ["a\tb", "a\u{3000}b", "a\u{A0}b"] { t.eq(chk(host: h), .ok, String(reflecting: h)) }
    }
    test(F, .ep, "ホスト: URL で意味を持つ記号 @ # / ? % も通る (B8 は gatewayURL 側で見る)", pinned: true) { t in
        for h in ["a@b.example", "b.example#x", "b.example/x", "b.example?x", "a%41b"] { t.eq(chk(host: h), .ok, h) }
    }

    // MARK: ポート
    test(F, .bv, "ポート: 1 と 65535 は通る、0 と 65536 は弾く") { t in
        t.eq(chk(port: "1"), .ok)
        t.eq(chk(port: "65535"), .ok)
        t.eq(chk(port: "0"), .retry(mPort))
        t.eq(chk(port: "65536"), .retry(mPort))
        t.eq(chk(port: "2"), .ok)
        t.eq(chk(port: "65534"), .ok)
    }
    test(F, .ep, "ポート: 数字でないもの・負数・空は弾く") { t in
        for p in ["", "-1", "-0", "abc", "1e3", "0x1BB", "44 3", "４４３", "٤٤٣", "99999999999999999999", "443.0"] {
            t.eq(chk(port: p), .retry(mPort), String(reflecting: p))
        }
    }
    test(F, .ep, "ポート: +443 と 0443 は通る (Int として読めるため)", pinned: true) { t in
        for p in ["+443", "0443", "00001", "+65535"] { t.eq(chk(port: p), .ok, p) }
        t.eq(chk(port: "+0"), .retry(mPort))
    }
    test(F, .ep, "ポート: 改行入りは改行エラー (ポートのエラーより先)") { t in
        t.eq(chk(port: "443\n"), .retry(mNewline))
        t.eq(chk(port: "\u{2028}"), .retry(mNewline))
    }
    test(F, .ep, "ポート: 前後に空白が残っていれば弾く (取り込みで落ちる前提)") { t in
        t.eq(chk(port: " 443"), .retry(mPort))
    }

    // MARK: ユーザー名
    test(F, .ep, "ユーザー名: 空白・記号入りは通る") { t in
        for u in ["alice", "a b", "a=b", "#x", "DOMAIN\\user", "user@example.com", "ユーザー"] { t.eq(chk(user: u), .ok, u) }
    }
    test(F, .ep, "ユーザー名: 空は必須エラー、改行類は弾く") { t in
        t.eq(chk(user: ""), .retry(mRequired))
        for c in ["\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}"] { t.eq(chk(user: "a\(c)b"), .retry(mNewline)) }
    }

    // MARK: パスワード
    test(F, .ep, "パスワード: 追加では必須、編集では空でよい") { t in
        t.eq(chk(pass: "", original: nil), .retry(mPass))
        t.eq(chk(pass: "", original: "tokyo"), .ok)
        t.eq(chk(pass: " ", original: nil), .ok)
    }

    // MARK: 重複と名前変更
    test(F, .ep, "重複: 同じ名前が既にあれば弾く、編集で名前を変えなければ通る") { t in
        t.eq(chk(name: "tokyo", existing: ["osaka", "tokyo"]), .retry(mDup("tokyo")))
        t.eq(chk(name: "tokyo", original: "tokyo", existing: ["tokyo"]), .ok)
        t.eq(chk(name: "osaka", original: "tokyo", existing: ["osaka", "tokyo"]), .retry(mDup("osaka")))
    }
    test(F, .ep, "重複: Unicode の正規化違い (é と e+́) は同じ名前として弾く") { t in
        t.eq(chk(name: "caf\u{E9}", existing: ["cafe\u{301}"]), .retry(mDup("caf\u{E9}")))
    }
    test(F, .security, "重複: 大文字小文字だけ違う名前は弾く (ファイルシステムが区別せず他の接続先を上書きする)") { t in
        t.eq(chk(name: "tokyo", existing: ["Tokyo"]), .retry(mDup("tokyo")))
        t.eq(chk(name: "TOKYO", original: "osaka", existing: ["osaka", "Tokyo"]), .retry(mDup("TOKYO")))
    }
    test(F, .ep, "重複: 自分自身の大文字小文字だけの変更は通る") { t in
        t.eq(chk(name: "tokyo", original: "Tokyo", existing: ["Tokyo"]), .ok)
    }
    test(F, .state, "名前変更: 元が接続中なら知らせるだけで終わる (出し直さない)、切れていれば通る") { t in
        t.eq(chk(name: "osaka", original: "tokyo", down: false), .refuse(mBusy("tokyo")))
        t.eq(chk(name: "osaka", original: "tokyo", down: true), .ok)
        t.eq(chk(name: "tokyo", original: "tokyo", down: false), .ok)
    }
    test(F, .ep, "重複と接続の問い合わせは必要なときだけ・元と同じ順で呼ぶ") { t in
        func calls(name: String, original: String?, host: String = "h") -> (Int, [String]) {
            var n = 0; var asked: [String] = []
            _ = checkEdit(Site(name: name, host: host, port: "443", username: "u"), password: "p", original: original,
                          existingNames: { n += 1; return [] }, isDown: { asked.append($0); return true })
            return (n, asked)
        }
        t.eq(calls(name: "a", original: nil).0, 1); t.eq(calls(name: "a", original: nil).1, [])
        t.eq(calls(name: "a", original: "a").0, 0); t.eq(calls(name: "a", original: "a").1, [])
        t.eq(calls(name: "b", original: "a").0, 1); t.eq(calls(name: "b", original: "a").1, ["a"])
        t.eq(calls(name: "b", original: "a", host: "").0, 0); t.eq(calls(name: "b", original: "a", host: "").1, [])
    }

    // MARK: デシジョンテーブル: 8 段の確認の順 (複数当てはまるとき最初のものが勝つ)
    test(F, .table, "複数の違反があるとき、確認の順で最初のものだけを返す (全組み合わせ)") { t in
        // 1 必須 (ユーザー名を空) 2 改行・空白 (ホストに空白) 3 名前の記号 4 重複 5 ポート 6 パスワード 7 接続中の名前変更 / 違反なし → ok
        var rows = 0
        for mask in 0..<(1 << 7) {
            let on = { (i: Int) in mask & (1 << (i - 1)) != 0 }
            if on(6) && on(7) { continue }   // 6 は追加、7 は編集のときだけ起きるので同時には起きない
            let name = on(3) ? "a,b" : "tokyo"
            // 6 以外は編集 (元の名前は別) にして、7 は元が接続中かどうかだけで切り替える
            let original: String? = on(6) ? nil : (on(7) ? "old" : "prev")
            let r = chk(name: name, host: on(2) ? "a b" : "h", port: on(5) ? "0" : "443", user: on(1) ? "" : "u",
                        pass: on(6) ? "" : "pw", original: original,
                        existing: on(4) ? [name] : [], down: !on(7))
            let expected: EditCheck
            switch (1...7).first(where: on) {
            case 1: expected = .retry(mRequired)
            case 2: expected = .retry(mNewline)
            case 3: expected = .retry(mName)
            case 4: expected = .retry(mDup(name))
            case 5: expected = .retry(mPort)
            case 6: expected = .retry(mPass)
            case 7: expected = .refuse(mBusy("old"))
            default: expected = .ok
            }
            t.eq(r, expected, "違反 \(String(mask, radix: 2))")
            rows += 1
        }
        t.eq(rows, 96)
    }
    test(F, .table, "代表の組: 必須と記号と重複が重なれば必須が勝つ") { t in
        t.eq(chk(name: "a,b", host: "", existing: ["a,b"]), .retry(mRequired))
        t.eq(chk(name: "a b", host: "x y"), .retry(mNewline))
        t.eq(chk(name: "a,b", port: "0", pass: ""), .retry(mName))
        t.eq(chk(name: "x", port: "0", pass: "", existing: ["x"]), .retry(mDup("x")))
        t.eq(chk(port: "70000", pass: ""), .retry(mPort))
    }

    // MARK: 入力欄の取り込み
    let G = "入力の取り込み"
    test(G, .ep, "前後の空白・タブ・全角空白を落とし、中は残す") { t in
        let s = Site(trustedCert: "keep").withInput(name: " \t東京\u{3000}", host: "  a b ", port: "\t443 ", username: " u v ")
        t.eq(fields(s), ["東京", "a b", "443", "u v", "keep"])
    }
    test(G, .ep, "4 つの欄はそれぞれ入力の値になる (元の値は残さない)") { t in
        let s = Site(name: "old", host: "old.example", port: "10443", username: "olduser").withInput(name: "n", host: "h", port: "8443", username: "u")
        t.eq(fields(s), ["n", "h", "8443", "u", ""])
    }
    test(G, .bv, "ポートの改行も落とさない (後の確認で改行エラーになる)") { t in
        let s = Site().withInput(name: "n", host: "h", port: "443\n", username: "u")
        t.eq(s.port, "443\n")
        t.eq(checkEdit(s, password: "p", original: nil, existingNames: { [] }, isDown: { _ in true }), .retry(mNewline))
    }
    test(G, .bv, "改行は落とさない (後の確認で弾かれる)") { t in
        let s = Site().withInput(name: " a\n", host: "\nh", port: "443", username: "u\r")
        t.eq(fields(s), ["a\n", "\nh", "443", "u\r", ""])
        t.eq(checkEdit(s, password: "p", original: nil, existingNames: { [] }, isDown: { _ in true }), .retry(mNewline))
    }
    test(G, .bv, "空白だけの入力は空になり必須エラー") { t in
        let s = Site().withInput(name: "   ", host: "h", port: "443", username: "u")
        t.eq(s.name, "")
        t.eq(checkEdit(s, password: "p", original: nil, existingNames: { [] }, isDown: { _ in true }), .retry(mRequired))
    }
}
