// Chrome 拡張 (chrome-extension/) を node:vm の中で動かすための偽物一式。
// 本物のファイルを読み込んで動かす (中身は書き換えない)。CHROME_EXT_DIR で読み込み元を変えられる
// (変異の検査 tests/chrome/mutate.mjs が一時フォルダの写しを指す)。
//
// 真似るもの: 手で進める時計 (setTimeout / clearTimeout)、window / frame / document の
// elementsFromPoint・frameElement・getBoundingClientRect、Element と closest("a[href]")、
// イベント (修飾キー・ボタン・座標・composedPath・preventDefault)、chrome.runtime / tabs / commands。
// URL は Node の WHATWG URL をそのまま使う (Chrome と同じ仕様の実装)。

import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
export const EXT_DIR = process.env.CHROME_EXT_DIR || path.join(ROOT, "chrome-extension");

export class Clock {
    constructor() {
        this.now = 0;
        this.timers = new Map();
        this.seq = 1;
        this.setTimeout = (fn, ms) => {
            const id = this.seq++;
            this.timers.set(id, { at: this.now + Math.max(0, Number(ms) || 0), fn });
            return id;
        };
        this.clearTimeout = (id) => { this.timers.delete(id); };
    }

    advance(ms) {
        const end = this.now + ms;
        for (;;) {
            let next = null;
            for (const [id, t] of this.timers) {
                if (t.at <= end && (!next || t.at < next[1].at)) next = [id, t];
            }
            if (!next) break;
            this.timers.delete(next[0]);
            this.now = next[1].at;
            next[1].fn();
        }
        this.now = end;
    }
}

// --- DOM の偽物 ---

export class FakeElement {
    constructor(localName, { href, hrefAttr, parent = null, doc = null } = {}) {
        this.localName = localName;
        this.parentElement = parent;
        this.ownerDocument = doc ?? parent?.ownerDocument ?? null;
        // href プロパティ (HTML の <a> は解決済みの文字列、SVG の <a> は { baseVal })
        if (href !== undefined) this.href = href;
        this.hrefAttr = hrefAttr ?? (href !== undefined);   // href 属性があるか (closest("a[href]") 用)
    }

    closest(selector) {
        if (selector !== "a[href]") throw new Error(`closest(${selector}) は真似ていない`);
        for (let el = this; el; el = el.parentElement) {
            if (el.localName === "a" && el.hrefAttr) return el;
        }
        return null;
    }
}

export function makeDocument(baseURI, elementsAt = () => []) {
    const doc = {
        baseURI,
        calls: [],
        elementsFromPoint(x, y) {
            doc.calls.push([x, y]);
            return elementsAt(x, y);
        },
    };
    return doc;
}

// Chrome の HTMLAnchorElement.href と同じ: 解決できれば絶対 URL、できなければ属性の文字列そのまま
export function htmlHref(raw, base) {
    try {
        return new URL(raw, base).href;
    } catch {
        return raw;
    }
}

export function htmlAnchor(raw, doc, parent = null) {
    return new FakeElement("a", { href: htmlHref(raw, doc.baseURI), hrefAttr: true, parent, doc });
}

export function svgAnchor(raw, doc, parent = null) {
    return new FakeElement("a", { href: { baseVal: raw }, hrefAttr: true, parent, doc });
}

// window の偽物。top / parent / frameElement を組み立てる
export function makeWindow(doc, { parent = null, frameElement = null, frameElementThrows = false } = {}) {
    const w = { document: doc, listeners: [] };
    w.parent = parent ?? w;
    w.top = parent ? parent.top : w;
    Object.defineProperty(w, "frameElement", {
        get() {
            if (frameElementThrows) throw new Error("SecurityError: cross-origin");
            return frameElement;
        },
    });
    w.addEventListener = (type, fn, opts) => { w.listeners.push({ type, fn, opts: structuredClone(opts) }); };
    return w;
}

export function iframeElement(left, top, clientLeft = 0, clientTop = 0) {
    return { getBoundingClientRect: () => ({ left, top }), clientLeft, clientTop };
}

export function makeEvent(type, { button = 0, meta = false, shift = false, alt = false, ctrl = false,
    path: p = [], x = 10, y = 20 } = {}) {
    return {
        type, button, metaKey: meta, shiftKey: shift, altKey: alt, ctrlKey: ctrl, clientX: x, clientY: y,
        prevented: false, stopped: false,
        composedPath: () => p,
        preventDefault() { this.prevented = true; },
        stopImmediatePropagation() { this.stopped = true; },
    };
}

export const TRIGGER = { meta: true, shift: true };

function load(rel, globals) {
    const file = path.join(EXT_DIR, rel);
    const ctx = vm.createContext({ URL, console, ...globals });
    new vm.Script(fs.readFileSync(file, "utf8"), { filename: file }).runInContext(ctx);
    return ctx;
}

// link-to-new-tab/content.js を読み込む。win は makeWindow で作った、スクリプトが動くフレーム
export function loadContent(win, { sendMessageThrows = false } = {}) {
    const clock = new Clock();
    const sent = [];
    const warns = [];
    const chrome = {
        runtime: {
            sendMessage(msg) {
                if (sendMessageThrows) throw new Error("Extension context invalidated.");
                sent.push(structuredClone(msg));   // vm の中の物は realm が違うので、こちらの realm へ写す
            },
        },
    };
    load("link-to-new-tab/content.js", {
        window: win, chrome, Element: FakeElement,
        setTimeout: clock.setTimeout, clearTimeout: clock.clearTimeout,
        console: { warn: (...a) => warns.push(a), log() {}, error() {} },
    });
    const byType = new Map(win.listeners.map((l) => [l.type, l.fn]));
    return {
        clock, sent, warns, listeners: win.listeners,
        // 登録されていない種類のイベントは素通り (誰も見ない)
        dispatch(type, opts) {
            const e = makeEvent(type, opts);
            const fn = byType.get(type);
            if (fn) fn(e);
            return e;
        },
    };
}

// link-to-new-tab/background.js
export function loadLinkBackground() {
    const calls = [];
    let listener = null;
    const chrome = {
        runtime: { onMessage: { addListener(fn) { listener = fn; } } },
        tabs: {
            create(opts) { calls.push(["create", structuredClone(opts)]); return Promise.resolve({ id: 999 }); },
            update(id, opts) { calls.push(["update", id, structuredClone(opts)]); return Promise.resolve({ id }); },
        },
    };
    load("link-to-new-tab/background.js", { chrome });
    return { calls, send: (msg, sender) => listener(msg, sender) };
}

// split-tabs/background.js。query は (問い合わせ) => タブの配列 or Promise
export function loadSplit({ query, unsplit, createSplit } = {}) {
    const calls = [];
    let listener = null;
    const chrome = {
        commands: { onCommand: { addListener(fn) { listener = fn; } } },
        tabs: {
            async query(q) { calls.push(["query", structuredClone(q)]); return query ? query(q) : []; },
            async unsplit(id) { calls.push(["unsplit", id]); return unsplit ? unsplit(id) : undefined; },
            async createSplit(ids) { calls.push(["createSplit", structuredClone(ids)]); return createSplit ? createSplit(ids) : undefined; },
        },
    };
    load("split-tabs/background.js", { chrome });
    return { calls, command: (name) => listener(name) };
}

// 種付きの乱数 (mulberry32)
export function rng(seed) {
    let a = seed >>> 0;
    return () => {
        a = (a + 0x6D2B79F5) >>> 0;
        let t = a;
        t = Math.imul(t ^ (t >>> 15), t | 1);
        t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
        return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
    };
}
