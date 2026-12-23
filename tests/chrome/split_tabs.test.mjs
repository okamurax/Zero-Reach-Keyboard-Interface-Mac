// chrome-extension/split-tabs/background.js の検査 (F13+V = Opt+Shift+V のタブ分割)。
// README: 「右隣が無い、グループや固定の状態が違うなど Chrome が分割を断る場合は何もしない」

import { describe, it } from "node:test";
import assert from "node:assert/strict";
import { loadSplit } from "./harness.mjs";

const ACTIVE = { id: 10, index: 2, windowId: 5 };
const RIGHT = { id: 11, index: 3, windowId: 5 };

// 今のタブ・右隣を返す query
function tabs(active, right) {
    return (q) => (q.active ? (active ? [active] : []) : (right ? [right] : []));
}

describe("分岐", () => {
    it("toggle-split 以外のコマンドは何もしない", async () => {
        const s = loadSplit({ query: tabs(ACTIVE, RIGHT) });
        await s.command("other");
        await s.command(undefined);
        assert.deepEqual(s.calls, []);
    });
    it("前面のタブが無ければ何もしない", async () => {
        const s = loadSplit({ query: tabs(null, RIGHT) });
        await s.command("toggle-split");
        assert.deepEqual(s.calls, [["query", { active: true, currentWindow: true }]]);
    });
    it("分割していなければ右隣と分割する", async () => {
        const s = loadSplit({ query: tabs(ACTIVE, RIGHT) });
        await s.command("toggle-split");
        assert.deepEqual(s.calls, [
            ["query", { active: true, currentWindow: true }],
            ["query", { windowId: 5, index: 3 }],
            ["createSplit", [10, 11]],
        ]);
    });
    for (const splitViewId of [undefined, null, -1]) {
        it(`splitViewId=${splitViewId} は分割していない扱い`, async () => {
            const s = loadSplit({ query: tabs({ ...ACTIVE, splitViewId }, RIGHT) });
            await s.command("toggle-split");
            assert.deepEqual(s.calls.at(-1), ["createSplit", [10, 11]]);
        });
    }
    for (const splitViewId of [0, 1, 42]) {
        it(`splitViewId=${splitViewId} は分割中なので解除する (境界: 0 も分割中。現状仕様として固定)`, async () => {
            const s = loadSplit({ query: tabs({ ...ACTIVE, splitViewId }, RIGHT) });
            await s.command("toggle-split");
            assert.deepEqual(s.calls, [["query", { active: true, currentWindow: true }], ["unsplit", splitViewId]]);
        });
    }
    it("右隣が無ければ何もしない", async () => {
        const s = loadSplit({ query: tabs(ACTIVE, null) });
        await s.command("toggle-split");
        assert.equal(s.calls.some((c) => c[0] === "createSplit"), false);
    });
});

describe("Chrome が断った時", () => {
    it("createSplit が断られても何もしない (Promise を reject しない = 拡張のエラーに残らない)", async () => {
        // 今は await chrome.tabs.createSplit の reject がリスナーの外へ漏れ、unhandled rejection になる
        // (split-tabs/background.js:14)。README は「Chrome が分割を断る場合は何もしない」
        const s = loadSplit({
            query: tabs(ACTIVE, { ...RIGHT, pinned: true }),
            createSplit: () => { throw new Error("Tabs must be in the same group and pinned state"); },
        });
        await assert.doesNotReject(s.command("toggle-split"));
        assert.deepEqual(s.calls.at(-1), ["createSplit", [10, 11]]);
    });
    it("unsplit が断られても何もしない (右隣との分割にも進まない)", async () => {
        const s = loadSplit({
            query: tabs({ ...ACTIVE, splitViewId: 3 }, RIGHT),
            unsplit: () => { throw new Error("No split view with id 3"); },
        });
        await assert.doesNotReject(s.command("toggle-split"));
        assert.deepEqual(s.calls, [["query", { active: true, currentWindow: true }], ["unsplit", 3]]);
    });
    it("現状仕様として固定: tabs.query の失敗は reject が漏れる", async () => {
        const s = loadSplit({ query: () => { throw new Error("query failed"); } });
        await assert.rejects(s.command("toggle-split"), /query failed/);
    });
});
