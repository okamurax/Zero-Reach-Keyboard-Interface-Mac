// chrome-extension/link-to-new-tab/content.js の検査。node --test tests/chrome/ で回す。
//
// 見出しの印: 「現状仕様として固定」= 決まっていない所は今の動きを固定 / 「不具合」= 正しい期待値で今は落ちる
// 乱数のファズの回数と種は FUZZ_N / FUZZ_SEED (既定 2000 回、種 1)。

import { describe, it } from "node:test";
import assert from "node:assert/strict";
import {
    FakeElement, makeDocument, makeWindow, makeEvent, htmlAnchor, htmlHref, svgAnchor, iframeElement, loadContent, TRIGGER, rng,
} from "./harness.mjs";

const BASE = "https://example.com/dir/page.html";
const ALLOWED = /^(https?|file|ftp):/;

// 1 フレームだけのページ。path は composedPath、under は elementsFromPoint が返す要素
function page({ path = [], under = [] } = {}) {
    const doc = makeDocument(BASE, () => under);
    const win = makeWindow(doc);
    return { doc, win, cs: loadContent(win) };
}

// リンク 1 つを Cmd+Shift+クリックした時に送られる URL (送られなければ null)
function clickLink(makeA, raw, opts = {}) {
    const doc = makeDocument(BASE, () => []);
    const win = makeWindow(doc);
    const cs = loadContent(win);
    const a = makeA(raw, doc);
    const e = cs.dispatch("pointerdown", { ...TRIGGER, button: 0, path: [a], ...opts });
    return { url: cs.sent[0]?.url ?? null, e, cs };
}

describe("登録", () => {
    it("7 種類のイベントを capture で window に登録する", () => {
        const { win } = page();
        assert.deepEqual(win.listeners.map((l) => [l.type, l.opts]), [
            ["pointerdown", { capture: true }], ["mousedown", { capture: true }],
            ["pointerup", { capture: true }], ["mouseup", { capture: true }],
            ["click", { capture: true }], ["auxclick", { capture: true }], ["dblclick", { capture: true }],
        ]);
    });
});

describe("isTrigger (修飾キーの同値分割: 16 通り)", () => {
    for (const meta of [false, true]) for (const shift of [false, true])
        for (const alt of [false, true]) for (const ctrl of [false, true]) {
            const want = meta && shift && !alt && !ctrl;
            it(`meta=${meta} shift=${shift} alt=${alt} ctrl=${ctrl} → ${want ? "動作" : "素通り"}`, () => {
                const { url, e } = clickLink(htmlAnchor, "https://a.example/", { meta, shift, alt, ctrl });
                assert.equal(url, want ? "https://a.example/" : null);
                assert.equal(e.prevented, want);
                assert.equal(e.stopped, want);
            });
        }
});

describe("ボタン (境界値)", () => {
    const cases = [[-1, null], [0, false], [1, true], [2, null], [3, null], [4, null]];
    for (const [button, newTab] of cases) {
        it(`button=${button} → ${newTab === null ? "素通り" : newTab ? "新しいタブ" : "今のタブ"}`, () => {
            const doc = makeDocument(BASE);
            const win = makeWindow(doc);
            const cs = loadContent(win);
            const e = cs.dispatch("pointerdown", { ...TRIGGER, button, path: [htmlAnchor("https://a.example/x", doc)] });
            if (newTab === null) {
                assert.deepEqual(cs.sent, []);
                assert.equal(e.prevented, false);
            } else {
                assert.deepEqual(cs.sent, [{ type: "openLink", url: "https://a.example/x", newTab }]);
                assert.equal(e.prevented, true);
            }
        });
    }
});

describe("リンクの URL (同値分割・境界値)", () => {
    const html = [
        ["https://ex.com/a?b#c", "https://ex.com/a?b#c"],
        ["http://ex.com", "http://ex.com/"],
        ["HTTPS://EX.COM/A", "https://ex.com/A"],
        ["/root", "https://example.com/root"],             // 相対 (Chrome が href を解決済み)
        ["sub/x", "https://example.com/dir/sub/x"],
        ["//cdn.ex.com/x", "https://cdn.ex.com/x"],
        ["?q=1", "https://example.com/dir/page.html?q=1"],
        // 現状仕様として固定: file: と ftp: も開く
        ["file:///Users/x/a.txt", "file:///Users/x/a.txt"],
        ["ftp://ftp.ex.com/pub", "ftp://ftp.ex.com/pub"],
        // 開かない
        ["javascript:alert(1)", null], ["JavaScript:alert(1)", null], ["  javascript:alert(1)", null],
        ["java\tscript:alert(1)", null], ["java\nscript:alert(1)", null],
        ["data:text/html,<script>alert(1)</script>", null], ["vbscript:msgbox", null],
        ["blob:https://ex.com/1234", null], ["about:blank", null], ["chrome://settings", null],
        ["mailto:a@ex.com", null], ["tel:123", null], ["filesystem:https://ex.com/x", null],
        ["httpx://ex.com", null], ["ws://ex.com", null],
    ];
    for (const [raw, want] of html) {
        it(`HTML <a href=${JSON.stringify(raw)}> → ${want}`, () => {
            const { url, e } = clickLink(htmlAnchor, raw);
            assert.equal(url, want);
            assert.equal(e.prevented, true, "リンクが無くても握りつぶす");
        });
    }
    const svg = [
        ["/svg/rel", "https://example.com/svg/rel"],          // baseVal は未解決なので content.js が解決する
        ["https://ex.com/s", "https://ex.com/s"],
        ["", null], ["javascript:alert(1)", null], ["data:,x", null],
    ];
    for (const [raw, want] of svg) {
        it(`SVG <a href.baseVal=${JSON.stringify(raw)}> → ${want}`, () => {
            assert.equal(clickLink(svgAnchor, raw).url, want);
        });
    }
    it("href プロパティが無い / 空 / 文字列でも baseVal でもない → 開かない", () => {
        for (const href of [undefined, "", null, 0, {}]) {
            const doc = makeDocument(BASE);
            const a = new FakeElement("a", { href, hrefAttr: true, doc });
            const cs = loadContent(makeWindow(doc));
            cs.dispatch("pointerdown", { ...TRIGGER, path: [a] });
            assert.deepEqual(cs.sent, [], String(href));
        }
    });
    it("composedPath の内側の a が開けない (javascript:) なら外側の a を使う", () => {
        const doc = makeDocument(BASE);
        const outer = htmlAnchor("https://outer.example/", doc);
        const inner = htmlAnchor("javascript:void(0)", doc, outer);
        const cs = loadContent(makeWindow(doc));
        cs.dispatch("pointerdown", { ...TRIGGER, path: [new FakeElement("span", { doc }), inner, outer, doc] });
        assert.deepEqual(cs.sent.map((m) => m.url), ["https://outer.example/"]);
        assert.deepEqual(doc.calls, [], "composedPath で見つかれば座標では探さない");
    });
    it("a 以外の要素・Element でない物は composedPath で飛ばす", () => {
        const doc = makeDocument(BASE);
        const fakeA = { localName: "a", href: "https://not-element.example/", ownerDocument: doc };
        const cs = loadContent(makeWindow(doc));
        cs.dispatch("pointerdown", { ...TRIGGER, path: [fakeA, new FakeElement("area", { href: "https://x/", doc })] });
        assert.deepEqual(cs.sent, []);
    });
});

describe("解釈できない href で例外を出さない (#9)", () => {
    // HTML の <a href="http://["> は Chrome でも a.href が属性のまま ("http://[") になり、new URL が投げる。
    // linkUrlOf は「開かない物は null」の作りで、README も「リンクが見つからなくても押下は握りつぶす」。
    // 今は content.js:55 の new URL が投げ、イベントのリスナーから例外が漏れる (拡張のエラーに残る)。
    for (const raw of ["http://[", "https://ex.com:99999/", "http://a b/"]) {
        it(`HTML <a href=${JSON.stringify(raw)}> を押しても例外を出さず、握りつぶして何も送らない`, () => {
            const doc = makeDocument(BASE);
            const cs = loadContent(makeWindow(doc));
            let e;
            assert.doesNotThrow(() => { e = cs.dispatch("pointerdown", { ...TRIGGER, path: [htmlAnchor(raw, doc)] }); });
            assert.equal(e.prevented, true);
            assert.deepEqual(cs.sent, []);
        });
    }
    it("壊れた href の a の下にある正しいリンクは、座標の探索で拾える", () => {
        // 透明な覆いの a が壊れていても、composedPath の次・座標の探索へ進むのが linkUrlOf の null の意味
        const good = htmlAnchor("https://good.example/", makeDocument(BASE));
        const doc = makeDocument(BASE, () => [good]);
        const cs = loadContent(makeWindow(doc));
        try {
            cs.dispatch("pointerdown", { ...TRIGGER, path: [htmlAnchor("http://[", doc)] });
        } catch { /* 上のテストで別に見る */ }
        assert.deepEqual(cs.sent.map((m) => m.url), ["https://good.example/"]);
    });
});

describe("座標での探索 (透明な覆い・iframe)", () => {
    it("composedPath に a が無ければ、クリック座標の要素を前面から順に closest で調べる", () => {
        const doc = makeDocument(BASE);
        const overlay = new FakeElement("div", { doc });
        const bad = htmlAnchor("javascript:x()", doc);
        const span = new FakeElement("span", { parent: htmlAnchor("https://under.example/", doc) });
        const doc2 = makeDocument(BASE, () => [overlay, bad, span]);
        const cs = loadContent(makeWindow(doc2));
        cs.dispatch("pointerdown", { ...TRIGGER, x: 33, y: 44, path: [overlay] });
        assert.deepEqual(cs.sent.map((m) => m.url), ["https://under.example/"]);
        assert.deepEqual(doc2.calls, [[33, 44]]);
    });
    it("href 属性の無い a は closest で拾わない", () => {
        const doc = makeDocument(BASE);
        const a = new FakeElement("a", { href: "https://no-attr.example/", hrefAttr: false, doc });
        const doc2 = makeDocument(BASE, () => [a]);
        const cs = loadContent(makeWindow(doc2));
        cs.dispatch("pointerdown", { ...TRIGGER, path: [] });
        assert.deepEqual(cs.sent, []);
    });
    it("same-origin の親フレームへ座標を換算して探す (枠の位置 + clientLeft/Top)", () => {
        const topDoc = makeDocument(BASE, () => [htmlAnchor("https://parent.example/", makeDocument(BASE))]);
        const top = makeWindow(topDoc);
        const frameDoc = makeDocument("about:blank", () => []);
        const frame = makeWindow(frameDoc, { parent: top, frameElement: iframeElement(100, 50, 2, 3) });
        const cs = loadContent(frame);
        cs.dispatch("pointerdown", { ...TRIGGER, button: 1, x: 10, y: 20, path: [] });
        assert.deepEqual(frameDoc.calls, [[10, 20]]);
        assert.deepEqual(topDoc.calls, [[112, 73]]);
        assert.deepEqual(cs.sent, [{ type: "openLink", url: "https://parent.example/", newTab: true }]);
    });
    it("2 段の iframe は座標を足し合わせて一番上まで辿る", () => {
        const topDoc = makeDocument(BASE, () => []);
        const top = makeWindow(topDoc);
        const midDoc = makeDocument(BASE, () => []);
        const mid = makeWindow(midDoc, { parent: top, frameElement: iframeElement(5, 6) });
        const innerDoc = makeDocument(BASE, () => []);
        const inner = makeWindow(innerDoc, { parent: mid, frameElement: iframeElement(1, 2, 1, 1) });
        const cs = loadContent(inner);
        cs.dispatch("pointerdown", { ...TRIGGER, x: 0, y: 0, path: [] });
        assert.deepEqual([innerDoc.calls, midDoc.calls, topDoc.calls], [[[0, 0]], [[2, 3]], [[7, 9]]]);
        assert.deepEqual(cs.sent, []);
    });
    it("cross-origin の親 (frameElement が投げる) は覗かない", () => {
        const topDoc = makeDocument(BASE, () => [htmlAnchor("https://parent.example/", makeDocument(BASE))]);
        const top = makeWindow(topDoc);
        const frameDoc = makeDocument(BASE, () => []);
        const cs = loadContent(makeWindow(frameDoc, { parent: top, frameElementThrows: true }));
        const e = cs.dispatch("pointerdown", { ...TRIGGER, path: [] });
        assert.deepEqual(topDoc.calls, []);
        assert.deepEqual(cs.sent, []);
        assert.equal(e.prevented, true);
    });
    it("frameElement が null (サンドボックス等) なら親は覗かない", () => {
        const topDoc = makeDocument(BASE, () => [htmlAnchor("https://parent.example/", makeDocument(BASE))]);
        const top = makeWindow(topDoc);
        const cs = loadContent(makeWindow(makeDocument(BASE), { parent: top, frameElement: null }));
        cs.dispatch("pointerdown", { ...TRIGGER, path: [] });
        assert.deepEqual(topDoc.calls, []);
    });
    it("自フレームで見つかれば親は覗かない", () => {
        const topDoc = makeDocument(BASE, () => []);
        const top = makeWindow(topDoc);
        const frameDoc = makeDocument(BASE, () => [htmlAnchor("https://self.example/", makeDocument(BASE))]);
        const cs = loadContent(makeWindow(frameDoc, { parent: top, frameElement: iframeElement(0, 0) }));
        cs.dispatch("pointerdown", { ...TRIGGER, path: [] });
        assert.deepEqual(topDoc.calls, []);
        assert.deepEqual(cs.sent.map((m) => m.url), ["https://self.example/"]);
    });
});

describe("握りつぶしの状態 (armed) の遷移", () => {
    const FOLLOW = ["mousedown", "pointerup", "mouseup", "click", "auxclick", "dblclick"];
    function armed() {
        const doc = makeDocument(BASE);
        const cs = loadContent(makeWindow(doc));
        const down = cs.dispatch("pointerdown", { ...TRIGGER, path: [htmlAnchor("https://a.example/", doc)] });
        assert.equal(down.prevented, true);
        return cs;
    }
    it("押した後は修飾キーが無くても続くイベントを全部握りつぶす", () => {
        const cs = armed();
        for (const t of FOLLOW) {
            const e = cs.dispatch(t, { button: 0 });
            assert.deepEqual([t, e.prevented, e.stopped], [t, true, true]);
        }
        assert.equal(cs.sent.length, 1, "送るのは pointerdown の 1 回だけ");
    });
    it("押していない時の修飾なしのイベントは触らない", () => {
        const cs = page().cs;
        for (const t of FOLLOW) assert.equal(cs.dispatch(t).prevented, false, t);
    });
    it("現状仕様として固定: 判定は pointerdown だけ (Cmd+Shift の mousedown / click だけでは何もしない)", () => {
        const cs = page({ path: [] }).cs;
        for (const t of FOLLOW) assert.equal(cs.dispatch(t, TRIGGER).prevented, false, t);
        assert.deepEqual(cs.sent, []);
    });
    it("離してから 500ms で解除 (499ms はまだ握る、500ms で解除)", () => {
        const cs = armed();
        cs.dispatch("pointerup");
        cs.clock.advance(499);
        assert.equal(cs.dispatch("click").prevented, true);
        cs.clock.advance(1);
        assert.equal(cs.dispatch("click").prevented, false);
    });
    it("2 回目の離し (mouseup) で 500ms を数え直す", () => {
        const cs = armed();
        cs.dispatch("pointerup");
        cs.clock.advance(300);
        cs.dispatch("mouseup");
        cs.clock.advance(499);
        assert.equal(cs.dispatch("click").prevented, true, "pointerup から 799ms");
        cs.clock.advance(1);
        assert.equal(cs.dispatch("click").prevented, false);
    });
    it("押したままなら何秒経っても解除しない (長押し後の click を通さない)", () => {
        const cs = armed();
        cs.clock.advance(10000);
        assert.equal(cs.dispatch("click").prevented, true);
        assert.equal(cs.dispatch("pointerup").prevented, true);
    });
    it("click / dblclick では解除しない (ダブルクリックの dblclick を通さない)", () => {
        const cs = armed();
        cs.dispatch("pointerup");
        cs.dispatch("click");
        cs.clock.advance(100);
        const down2 = cs.dispatch("pointerdown", { ...TRIGGER, path: [] });
        cs.dispatch("pointerup");
        const click2 = cs.dispatch("click");
        const dbl = cs.dispatch("dblclick");
        assert.deepEqual([down2.prevented, click2.prevented, dbl.prevented], [true, true, true]);
        assert.equal(cs.sent.length, 1, "2 回目の押下はリンクが無いので送らない");
    });
    it("Cmd+Shift で 2 回押すと 2 回とも送る (押下ごとに 1 回)", () => {
        const doc = makeDocument(BASE);
        const cs = loadContent(makeWindow(doc));
        const a = htmlAnchor("https://a.example/", doc);
        for (let i = 0; i < 2; i++) {
            cs.dispatch("pointerdown", { ...TRIGGER, path: [a] });
            cs.dispatch("pointerup");
            cs.dispatch("click");
        }
        assert.deepEqual(cs.sent.map((m) => m.url), ["https://a.example/", "https://a.example/"]);
    });
    it("次の普通の押下ですぐ解除し、その押下とクリックはページへ渡す", () => {
        const cs = armed();
        cs.dispatch("pointerup");
        const down = cs.dispatch("pointerdown", { button: 0 });
        const click = cs.dispatch("click");
        assert.deepEqual([down.prevented, click.prevented], [false, false]);
    });
    it("握っている間の右ボタンの押下は解除してページへ渡す", () => {
        const cs = armed();
        const right = cs.dispatch("pointerdown", { ...TRIGGER, button: 2 });
        assert.equal(right.prevented, false);
        assert.equal(cs.dispatch("contextmenu").prevented, false);
        assert.equal(cs.dispatch("mouseup").prevented, false);
    });
    it("解除の後に残ったタイマーが次の握りを早く解かない", () => {
        const cs = armed();
        cs.dispatch("pointerup");                    // 500ms 後の解除を予約
        cs.clock.advance(100);
        cs.dispatch("pointerdown", { ...TRIGGER, path: [] });   // 押し直し: 予約を消して握り直す
        cs.clock.advance(450);                        // 最初の予約の時刻 (500ms) を過ぎる
        assert.equal(cs.dispatch("click").prevented, true, "押している間は解除しない");
    });
    it("リンクが無くても押下は握りつぶす (広告の覆い)", () => {
        const cs = page({ path: [new FakeElement("div")] }).cs;
        const e = cs.dispatch("pointerdown", { ...TRIGGER, path: [new FakeElement("div")] });
        assert.equal(e.prevented, true);
        assert.equal(cs.dispatch("click").prevented, true);
        assert.deepEqual(cs.sent, []);
    });
    it("拡張の再読み込み後 (sendMessage が投げる) は警告だけで例外を出さない", () => {
        const doc = makeDocument(BASE);
        const win = makeWindow(doc);
        const cs = loadContent(win, { sendMessageThrows: true });
        const e = cs.dispatch("pointerdown", { ...TRIGGER, path: [htmlAnchor("https://a.example/", doc)] });
        assert.equal(e.prevented, true);
        assert.equal(cs.warns.length, 1);
        assert.match(String(cs.warns[0][0]), /タブをリロード/);
    });
});

// --- ファズ ---

const N = Number(process.env.FUZZ_N || 2000);
const SEED = Number(process.env.FUZZ_SEED || 1);
const SCHEMES = ["http://", "https://", "file://", "ftp://", "javascript:", "data:", "blob:", "about:", "chrome://",
    "mailto:", "JAVASCRIPT:", " java\tscript:", "vbscript:", "ws://", "", "//", "http:", "https:/", "\u0000http://",
    "http://[", "http://[::1]", "http://%", "file:", "ftp:"];
const CHARS = ["a", "b", "/", ".", ":", "@", "?", "#", "%", "%2", "%zz", "[", "]", " ", "\t", "\n", "\\", "\u0000",
    "é", "あ", "😀", "\ud800", "<", ">", "\"", "'", "`", "^", "|", "{", "}", "1", "99999", "..", "-"];

function randomHref(r) {
    let s = SCHEMES[Math.floor(r() * SCHEMES.length)];
    const n = Math.floor(r() * 12);
    for (let i = 0; i < n; i++) s += CHARS[Math.floor(r() * CHARS.length)];
    return s;
}

// 参照: README / content.js の注釈どおりなら、送る URL はこれ (解釈できない物・空の href は null)。
// HTML の <a> は Chrome が href を解決済み (空なら今のページ)、SVG は baseVal が空なら null
function referenceUrl(raw, kind) {
    const href = kind === "svg" ? raw : htmlHref(raw, BASE);
    if (!href) return null;
    try {
        const u = new URL(href, BASE).href;
        return ALLOWED.test(u) ? u : null;
    } catch {
        return null;
    }
}

function fuzzOnce(raw, kind) {
    const doc = makeDocument(BASE);
    const cs = loadContent(makeWindow(doc));
    const a = kind === "svg" ? svgAnchor(raw, doc) : htmlAnchor(raw, doc);
    let err = null;
    let e = null;
    try {
        e = cs.dispatch("pointerdown", { ...TRIGGER, path: [a] });
    } catch (x) {
        err = x;
    }
    return { cs, err, e };
}

describe("ファズ: リンクの URL", () => {
    it(`安全: 許した scheme (http/https/file/ftp) 以外は background へ届かない (${N} 回 × HTML/SVG、種 ${SEED})`, () => {
        const r = rng(SEED);
        const bad = [];
        let sentCount = 0;
        for (let i = 0; i < N; i++) {
            const raw = randomHref(r);
            for (const kind of ["html", "svg"]) {
                const { cs, err } = fuzzOnce(raw, kind);
                for (const m of cs.sent) {
                    sentCount++;
                    if (!ALLOWED.test(m.url) || new URL(m.url).href !== m.url) bad.push([kind, raw, m.url]);
                }
                // 例外が出なかった時は、送った URL が参照と一致する
                if (!err && (cs.sent[0]?.url ?? null) !== referenceUrl(raw, kind)) bad.push([kind, raw, cs.sent[0]?.url, "参照と違う"]);
            }
        }
        assert.deepEqual(bad, []);
        assert.ok(sentCount > N / 4, `送った回数が少なすぎる (${sentCount})`);
    });
    it(`安全: 例外の時も押下は握りつぶしている (${N} 回)`, () => {
        const r = rng(SEED);
        for (let i = 0; i < N; i++) {
            const raw = randomHref(r);
            const doc = makeDocument(BASE);
            const cs = loadContent(makeWindow(doc));
            // 例外だと dispatch の戻り値が取れないので、イベントを外で作ってリスナーへ直接渡す
            const ev = makeEvent("pointerdown", { ...TRIGGER, path: [htmlAnchor(raw, doc)] });
            try { cs.listeners[0].fn(ev); } catch { /* 下の「どんな href でも例外を出さない」で数える */ }
            assert.equal(ev.prevented, true, JSON.stringify(raw));
        }
    });
    it(`どんな href でも例外を出さない (${N} 回 × HTML/SVG、種 ${SEED})`, () => {
        const r = rng(SEED);
        const thrown = [];
        for (let i = 0; i < N; i++) {
            const raw = randomHref(r);
            for (const kind of ["html", "svg"]) {
                const { err } = fuzzOnce(raw, kind);
                if (err) thrown.push(`${kind} ${JSON.stringify(raw)}: ${err.message}`);
            }
        }
        assert.deepEqual(thrown.slice(0, 5), [], `例外 ${thrown.length} 件 / ${N * 2} 件 (先頭 5 件)`);
    });
});
