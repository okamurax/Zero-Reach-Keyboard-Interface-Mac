// 接続の状態 (reduceTunnel)・出力の読み取り・メニューとアイコンの見た目
import Foundation

let upLine = "INFO:   Tunnel is up and running."
let authLine = "ERROR:  Could not authenticate to gateway. Please check the password, client certificate, etc."
let authMsg = "Could not authenticate to gateway. Please check the password, client certificate, etc."

/// Tunnel が出力にすることと同じ: 読んだ分を OutputLineBuffer に足し、揃った行ごとに状態を進める。
/// 終了の時は、貯めた最後の行を読んでから終了にする
struct Reader {
    var s: TunnelStatus
    var buf = OutputLineBuffer()
    init(_ s: TunnelStatus) { self.s = s }
    /// 読んだ 1 回分。消す指示の回数を返す
    @discardableResult
    mutating func feed(_ data: Data) -> Int {
        var deletes = 0
        for line in buf.feed(data) where reduceTunnel(&s, .output(line)) { deletes += 1 }
        return deletes
    }
    /// プロセスが終わった
    mutating func terminate() {
        for line in buf.finish() { reduceTunnel(&s, .output(line)) }
        reduceTunnel(&s, .terminated)
    }
}

/// 出力をそのまま 1 行ずつ分類した結果 (読む回の切れ目に依らない、あるべき結果)
func classifyWhole(_ text: String) -> [OutputLineKind] { outputLines(text).map { classifyOutputLine(String($0)) } }

func status(_ st: TunnelState, _ e: String? = nil) -> TunnelStatus { TunnelStatus(state: st, lastError: e) }

func registerTunnelTests() {
    let F = "出力の分類"
    test(F, .ep, "接続完了の行") { t in
        t.eq(classifyOutputLine(upLine), .up)
        t.eq(classifyOutputLine("Tunnel is up and running"), .up)
    }
    test(F, .ep, "ERROR: で始まる行はエラー、前後の空白と ERROR: を落とす") { t in
        t.eq(classifyOutputLine("ERROR:  Could not resolve host"), .error("Could not resolve host", authFailed: false))
        t.eq(classifyOutputLine("ERROR:\tx\t"), .error("x", authFailed: false))
    }
    test(F, .ep, "認証失敗の行はエラーかつパスワードを消す") { t in
        t.eq(classifyOutputLine(authLine), .error(authMsg, authFailed: true))
    }
    test(F, .ep, "sudo のパスワード要求はエラー (行全体が残る)") { t in
        t.eq(classifyOutputLine("sudo: a password is required"), .error("sudo: a password is required", authFailed: false))
    }
    test(F, .ep, "それ以外の行は何もしない") { t in
        for l in ["INFO:   Connected to gateway.", "WARN:  x", "error: lower", "", "Could not authenticate to gateway", "Tunnel is up and runnin"] {
            t.eq(classifyOutputLine(l), .other, l)
        }
    }
    test(F, .bv, "判定の文字列に 1 文字足りない行は当てはまらない") { t in
        t.eq(classifyOutputLine("ERROR x"), .other)
        t.eq(classifyOutputLine("ERRORS: x"), .other)
        t.eq(classifyOutputLine("sudo: a password is require."), .other)
        t.eq(classifyOutputLine("ERROR:  Could not authenticat."), .error("Could not authenticat.", authFailed: false))
    }
    test(F, .bv, "ERROR: だけの行は空のエラー") { t in
        t.eq(classifyOutputLine("ERROR:"), .error("", authFailed: false))
    }
    test(F, .ep, "行頭以外の ERROR: はエラーにしない", pinned: true) { t in
        t.eq(classifyOutputLine("  ERROR: x"), .other)
        t.eq(classifyOutputLine("[x] ERROR: y"), .other)
    }
    test(F, .ep, "行の中の ERROR: は全部消す", pinned: true) { t in
        t.eq(classifyOutputLine("ERROR:  x ERROR: y"), .error("x  y", authFailed: false))
    }
    test(F, .table, "接続完了・ERROR:・password required・Could not authenticate の組み合わせ") { t in
        // 接続完了が最優先。Could not authenticate はエラー行のときだけ効く
        t.eq(classifyOutputLine("ERROR: Tunnel is up and running"), .up)
        t.eq(classifyOutputLine("x a password is required Tunnel is up and running"), .up)
        t.eq(classifyOutputLine("ERROR: Could not authenticate"), .error("Could not authenticate", authFailed: true))
        t.eq(classifyOutputLine("Could not authenticate: a password is required"), .error("Could not authenticate: a password is required", authFailed: true))
        t.eq(classifyOutputLine("INFO: Could not authenticate"), .other)
        t.eq(classifyOutputLine("ERROR: other"), .error("other", authFailed: false))
    }

    let R = "出力の読み取り"
    test(R, .ep, "読んだ分を行に分ける (CRLF も 1 つの区切り、空行は捨てる)") { t in
        t.eq(outputLines("a\r\nb\n\nc\n").map(String.init), ["a", "b", "c"])
        t.eq(outputLines("").map(String.init), [])
    }
    test(R, .ep, "空・UTF-8 でない分は捨てる、ふつうの文字はそのまま") { t in
        t.eq(decodeOutputChunk(Data()), nil)
        t.eq(decodeOutputChunk(Data([0xFF, 0x41])), nil)
        t.eq(decodeOutputChunk(Data("ERROR: 東京\n".utf8)), "ERROR: 東京\n")
    }
    test(R, .ep, "行の切れ目で分かれた出力は 1 回で読んだのと同じ結果") { t in
        var a = Reader(status(.connecting)), b = Reader(status(.connecting))
        a.feed(Data("INFO: x\n\(upLine)\nERROR: late\n".utf8))
        for c in ["INFO: x\n", "\(upLine)\n", "ERROR: late\n"] { b.feed(Data(c.utf8)) }
        t.eq(a.s, status(.up, "late"))
        t.eq(b.s, status(.up, "late"))
    }
    test(R, .prop, "行の途中で読む回が分かれても、接続完了を取りこぼさない") { t in
        var r = Reader(status(.connecting))
        r.feed(Data("INFO:   Tunnel is up".utf8))
        r.feed(Data(" and running.\n".utf8))
        t.eq(r.s, status(.up))
    }
    test(R, .prop, "文字の途中 (UTF-8 の途中) で分かれても、エラーの行を捨てない") { t in
        let bytes = Array("ERROR:  認証に失敗しました\n".utf8)
        var r = Reader(status(.connecting))
        r.feed(Data(bytes[..<9]))   // 「認」の 3 バイトの途中で切る
        r.feed(Data(bytes[9...]))
        t.eq(r.s, status(.connecting, "認証に失敗しました"))
    }
    test(R, .ep, "CR だけで終わる行も、その回で 1 行として読む (次の LF を待たない)") { t in
        var r = Reader(status(.connecting))
        r.feed(Data("\(upLine)\r".utf8))
        t.eq(r.s, status(.up))
    }
    test(R, .bv, "finish は残りを 1 回だけ返す (2 回目は空)") { t in
        var b = OutputLineBuffer()
        t.eq(b.feed(Data("ERROR:  a".utf8)), [])
        t.eq(b.finish(), ["ERROR:  a"])
        t.eq(b.finish(), [])
    }
    test(R, .ep, "UTF-8 として読めない行だけ捨て、同じ回の他の行は読む") { t in
        var r = Reader(status(.connecting))
        r.feed(Data([0xFF, 0x41, 0x0A]) + Data("ERROR:  x\n".utf8))
        t.eq(r.s, status(.connecting, "x"))
    }
    test(R, .prop, "出力をどこで区切って読んでも、分類した行の並びと最後の状態は同じ") { t in
        var g = rng(4)
        let pool = [upLine, authLine, "ERROR:  接続できません", "INFO:   Connected to gateway.", "sudo: a password is required", "DEBUG: ✓ 東京"]
        for _ in 0..<max(1, fuzzN / 5) {
            let text = (0..<Int.random(in: 1...6, using: &g)).map { _ in pool.randomElement(using: &g)! + "\n" }.joined()
            let bytes = Array(text.utf8)
            var cuts = Set((0..<Int.random(in: 1...5, using: &g)).map { _ in Int.random(in: 1..<bytes.count, using: &g) })
            cuts.insert(bytes.count)
            var wholeR = Reader(status(.connecting)), splitR = Reader(status(.connecting))
            let wholeDeletes = wholeR.feed(Data(bytes))
            var splitDeletes = 0, from = 0
            for c in cuts.sorted() { splitDeletes += splitR.feed(Data(bytes[from..<c])); from = c }
            let whole = wholeR.s, split = splitR.s
            if whole != split || wholeDeletes != splitDeletes {
                t.fail("切れ目 \(cuts.sorted()) で結果が違う: \(String(reflecting: text)) 1 回: \(whole) 分割: \(split)"); return
            }
        }
    }
    // B4 の核の側の確認 (今は通る)。パイプの後始末 (FortiVPNMenu.swift の terminationHandler) で落ちる分はここでは試せない。
    // 行をつなぐ直し (B3) を入れたとき、終了で溜めた最後の行を捨てないことの退行防止を兼ねる
    test(R, .error, "改行で終わらない最後の行も、終了の前に読まれている (B4 の核の部分)") { t in
        var r = Reader(status(.connecting))
        r.feed(Data("INFO: x\n".utf8))
        r.feed(Data("ERROR:  final".utf8))
        r.terminate()
        t.eq(r.s, status(.down, "final"))
    }
    test(R, .fuzz, "でたらめなバイト列を読んでも落ちず、状態は接続中か接続済みのまま・エラー文は整っている") { t in
        var g = rng(5)
        let tokens = [upLine, authLine, "ERROR:", "a password is required", "\n", "\r\n", " ", "\u{2028}", "東", "\u{FF}"]
        for i in 0..<fuzzN {
            var s = status(.connecting)
            let data: Data
            if i % 2 == 0 {
                data = Data((0..<Int.random(in: 0...120, using: &g)).map { _ in UInt8.random(in: 0...255, using: &g) })
            } else {
                data = Data((0..<Int.random(in: 0...12, using: &g)).map { _ in tokens.randomElement(using: &g)! }.joined().utf8)
            }
            var r = Reader(s)
            r.feed(data)
            for line in r.buf.finish() { reduceTunnel(&r.s, .output(line)) }   // 改行で終わらない最後の行も読む (終了はさせない)
            s = r.s
            if s.state == .down { t.fail("出力だけで切断になった"); return }
            if let e = s.lastError {
                if e.contains("ERROR:") || e.contains(where: \.isNewline) || e != e.trimmingCharacters(in: .whitespaces) {
                    t.fail("エラー文が整っていない: \(String(reflecting: e))"); return
                }
            }
        }
    }

    // MARK: 状態遷移
    let S = "接続の状態"
    test(S, .state, "全状態 × 全出来事の遷移表 (前のエラーは old)") { t in
        let events: [(String, TunnelEvent)] = [
            ("起動成功", .started), ("起動失敗", .startFailed("E")), ("接続完了の行", .output(upLine)),
            ("エラー行", .output("ERROR: bad")), ("認証失敗の行", .output(authLine)), ("その他の行", .output("INFO: x")), ("終了", .terminated),
        ]
        // 期待: [起動成功, 起動失敗, 接続完了, エラー, 認証失敗, その他, 終了] それぞれの (状態, エラー, 消すか)
        let expect: [TunnelState: [(TunnelState, String?, Bool)]] = [
            .down: [(.connecting, nil, false), (.down, "E", false), (.up, "old", false), (.down, "bad", false), (.down, authMsg, true), (.down, "old", false), (.down, "old", false)],
            .connecting: [(.connecting, nil, false), (.connecting, "E", false), (.up, "old", false), (.connecting, "bad", false), (.connecting, authMsg, true), (.connecting, "old", false), (.down, "old", false)],
            .up: [(.connecting, nil, false), (.up, "E", false), (.up, "old", false), (.up, "bad", false), (.up, authMsg, true), (.up, "old", false), (.down, "old", false)],
        ]
        for from in [TunnelState.down, .connecting, .up] {
            for (i, (label, e)) in events.enumerated() {
                var s = status(from, "old")
                let del = reduceTunnel(&s, e)
                let (st, err, d) = expect[from]![i]
                t.eq(s, status(st, err), "\(from) + \(label)")
                t.eq(del, d, "\(from) + \(label) の消す指示")
            }
        }
    }
    test(S, .state, "切断中に接続完了の行が来ると接続済みになる (終了後に遅れて届いた出力でも)", pinned: true) { t in
        var s = status(.down)
        reduceTunnel(&s, .output(upLine))
        t.eq(s, status(.up))
        t.eq(menuTitle("x", s.state), "x を切断")
    }
    test(S, .state, "ふつうの接続: 起動 → 接続完了 → 終了") { t in
        var s = TunnelStatus()
        t.eq(s, status(.down))
        reduceTunnel(&s, .started); t.eq(s, status(.connecting))
        reduceTunnel(&s, .output("INFO:   Connected to gateway.")); t.eq(s, status(.connecting))
        reduceTunnel(&s, .output(upLine)); t.eq(s, status(.up))
        t.eq(menuTitle("東京", s.state), "東京 を切断")
        reduceTunnel(&s, .terminated); t.eq(s, status(.down))
        t.eq(menuErrorTitle(s), nil)
    }
    test(S, .state, "認証失敗: エラーを残して切断、パスワードを消す指示は 1 回") { t in
        var s = TunnelStatus()
        var deletes = 0
        for e in [TunnelEvent.started, .output(authLine), .output("INFO:   Closed connection to gateway."), .terminated] where reduceTunnel(&s, e) { deletes += 1 }
        t.eq(s, status(.down, authMsg))
        t.eq(deletes, 1)
        t.eq(menuErrorTitle(s), "    " + authMsg)
    }
    test(S, .error, "起動失敗: 切断のまま (接続中にならない)、エラーを出す") { t in
        var s = TunnelStatus()
        reduceTunnel(&s, .startFailed("The file “sudo” doesn’t exist."))
        t.eq(s, status(.down, "The file “sudo” doesn’t exist."))
        t.eq(toggleAction(s.state), .connect)
        t.eq(menuErrorTitle(s), "    The file “sudo” doesn’t exist.")
    }
    test(S, .state, "次の起動で前のエラーは消える、終了ではエラーは残る") { t in
        var s = status(.down, "前のエラー")
        reduceTunnel(&s, .started); t.eq(s, status(.connecting))
        reduceTunnel(&s, .output("sudo: a password is required"))
        reduceTunnel(&s, .terminated); t.eq(s, status(.down, "sudo: a password is required"))
    }
    test(S, .state, "押したときの動き: 切断中は接続、接続中・接続済みは切断") { t in
        t.eq(toggleAction(.down), .connect)
        t.eq(toggleAction(.connecting), .disconnect)
        t.eq(toggleAction(.up), .disconnect)
    }
    test(S, .state, "2 回押し: 接続中に押すと切断を頼むだけで、状態は終了まで接続中のまま") { t in
        var s = TunnelStatus()
        t.eq(toggleAction(s.state), .connect)
        reduceTunnel(&s, .started)
        t.eq(toggleAction(s.state), .disconnect)
        t.eq(toggleAction(s.state), .disconnect)   // もう一度押しても切断の依頼のまま
        t.eq(s, status(.connecting))
        reduceTunnel(&s, .terminated)
        t.eq(toggleAction(s.state), .connect)
    }
    test(S, .state, "接続済みのときのエラー行は記録するがメニューには出さない", pinned: true) { t in
        var s = status(.up)
        reduceTunnel(&s, .output("ERROR:  something"))
        t.eq(s, status(.up, "something"))
        t.eq(menuErrorTitle(s), nil)
    }

    // MARK: メニューとアイコン
    let M = "メニューとアイコン"
    test(M, .ep, "接続項目の見出し") { t in
        t.eq(menuTitle("東京", .down), "東京 に接続")
        t.eq(menuTitle("東京", .connecting), "東京 接続中… (押すと中止)")
        t.eq(menuTitle("東京", .up), "東京 を切断")
    }
    test(M, .table, "エラー行は切断中でエラーがあるときだけ") { t in
        t.eq(menuErrorTitle(status(.down)), nil)
        t.eq(menuErrorTitle(status(.down, "e")), "    e")
        t.eq(menuErrorTitle(status(.connecting, "e")), nil)
        t.eq(menuErrorTitle(status(.up, "e")), nil)
    }
    test(M, .bv, "空のエラー文でも行を出す", pinned: true) { t in
        t.eq(menuErrorTitle(status(.down, "")), "    ")
    }
    test(M, .table, "アイコン: どれか接続済みなら塗り、接続済みも接続中も無ければ薄く") { t in
        let cases: [([TunnelState], String, Bool)] = [
            ([], "lock.shield", true), ([.down], "lock.shield", true), ([.down, .down], "lock.shield", true),
            ([.connecting], "lock.shield", false), ([.down, .connecting], "lock.shield", false),
            ([.up], "lock.shield.fill", false), ([.down, .up], "lock.shield.fill", false),
            ([.connecting, .up], "lock.shield.fill", false), ([.up, .connecting, .down], "lock.shield.fill", false),
        ]
        for (states, sym, dim) in cases {
            let l = iconLook(states)
            t.eq(l.symbol, sym, "\(states)")
            t.eq(l.dimmed, dim, "\(states)")
        }
    }
    let P = "パスワードを渡す"
    test(P, .ep, "読み手がいれば 1 行で渡して閉じる (読み手には改行付きの 1 行と、その後の終わりが届く)") { t in
        let p = Pipe()
        t.eq(sendPassword("pä ss", to: p.fileHandleForWriting), true)
        let got = p.fileHandleForReading.readDataToEndOfFile()   // 書き口が閉じていなければここで止まる
        t.eq(String(data: got, encoding: .utf8), "pä ss\n")
    }
    test(P, .error, "読み手 (sudo) が先に終わっていても落ちずに false を返す (SIGPIPE で落ちるとこのテスト自体が終わる)") { t in
        let p = Pipe()
        try? p.fileHandleForReading.close()
        t.eq(sendPassword("secret", to: p.fileHandleForWriting), false)
    }
}
