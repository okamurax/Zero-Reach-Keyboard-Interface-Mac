// chrome-extension/link-to-new-tab/background.js の検査 (content.js から来た URL の開き先)。

import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { loadLinkBackground } from "./harness.mjs";

const TAB = { id: 7, index: 3, windowId: 2 };

describe("振り分け", () => {
    it("newTab: false はクリックされたタブを遷移させる", () => {
        const bg = loadLinkBackground();
        bg.send({ type: "openLink", url: "https://a.example/", newTab: false }, { tab: TAB });
        assert.deepEqual(bg.calls, [["update", 7, { url: "https://a.example/" }]]);
    });
    it("newTab: true は右隣にバックグラウンドで開き、元タブを opener にする", () => {
        const bg = loadLinkBackground();
        bg.send({ type: "openLink", url: "https://a.example/", newTab: true }, { tab: TAB });
        assert.deepEqual(bg.calls, [["create", {
            url: "https://a.example/", active: false, index: 4, openerTabId: 7, windowId: 2,
        }]]);
    });
    it("index 0 のタブなら index 1 に開く (境界)", () => {
        const bg = loadLinkBackground();
        bg.send({ type: "openLink", url: "https://a.example/", newTab: true }, { tab: { id: 1, index: 0, windowId: 9 } });
        assert.equal(bg.calls[0][1].index, 1);
    });
    it("newTab が省略 / 偽の値なら今のタブ、真の値なら新しいタブ (現状仕様として固定)", () => {
        for (const [newTab, kind] of [[undefined, "update"], [0, "update"], ["", "update"], [1, "create"], ["yes", "create"]]) {
            const bg = loadLinkBackground();
            bg.send({ type: "openLink", url: "https://a.example/", newTab }, { tab: TAB });
            assert.equal(bg.calls[0][0], kind, String(newTab));
        }
    });
    it("返り値は undefined (応答の口を開けたままにしない)", () => {
        const bg = loadLinkBackground();
        assert.equal(bg.send({ type: "openLink", url: "https://a.example/", newTab: false }, { tab: TAB }), undefined);
    });
});

describe("無視するもの", () => {
    const cases = [
        ["タブ以外 (拡張のページ・service worker) から", { type: "openLink", url: "https://a/" }, {}],
        ["sender.tab が null", { type: "openLink", url: "https://a/" }, { tab: null }],
        ["type が違う", { type: "other", url: "https://a/" }, { tab: TAB }],
        ["type が無い", { url: "https://a/" }, { tab: TAB }],
        ["url が空", { type: "openLink", url: "" }, { tab: TAB }],
        ["url が無い", { type: "openLink" }, { tab: TAB }],
        ["msg が null", null, { tab: TAB }],
        ["msg が undefined", undefined, { tab: TAB }],
        ["msg が文字列", "openLink", { tab: TAB }],
    ];
    for (const [title, msg, sender] of cases) {
        it(title, () => {
            const bg = loadLinkBackground();
            assert.doesNotThrow(() => bg.send(msg, sender));
            assert.deepEqual(bg.calls, []);
        });
    }
});

describe("現状仕様として固定 (#10): background は URL の scheme を見直さない", () => {
    // scheme の絞り込みは content.js だけ。runtime.onMessage は自分の拡張の content script / ページからしか
    // 届かない (manifest に externally_connectable が無い) ので今は届く経路が無いが、多重の守りは無い。
    for (const url of ["javascript:alert(1)", "data:text/html,x", "chrome://settings", "file:///etc/passwd"]) {
        it(`${url} もそのまま tabs.update / create へ渡す`, () => {
            const bg = loadLinkBackground();
            bg.send({ type: "openLink", url, newTab: false }, { tab: TAB });
            bg.send({ type: "openLink", url, newTab: true }, { tab: TAB });
            assert.deepEqual(bg.calls.map((c) => c[0] === "update" ? c[2].url : c[1].url), [url, url]);
        });
    }
});
