// Chrome 拡張の検査の検出力を測る (変異の検査)。node tests/chrome/mutate.mjs
//
// chrome-extension/ を一時フォルダへ写し、その写しの JS に 1 か所だけ変異を入れて
// tests/chrome/*.test.mjs を CHROME_EXT_DIR=写し で回す。本物のファイルは書き換えない。
// 変異前から落ちる検査 (不具合の検査) は除いて、新しく落ちる検査があれば「検出」。
//
// 変異の種類: === ↔ !==、&& ↔ ||、true ↔ false、< ↔ <= など、+ ↔ -、! の除去、?. → .、
// 文の削除 (preventDefault / stopImmediatePropagation / clearTimeout / armed = true / disarm())、
// 数値 (500 / ボタン番号)、URL の scheme の並び (要素の除去・^ や : の除去・余計な scheme の追加)。
//
// 回数を減らすため FUZZ_N=300 で回す。並列数は MUTATE_JOBS (既定 6)。

import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(HERE, "..", "..");
const SRC_DIR = path.join(ROOT, "chrome-extension");
const TESTS = fs.readdirSync(HERE).filter((f) => f.endsWith(".test.mjs")).map((f) => path.join(HERE, f));
const FILES = ["link-to-new-tab/content.js", "link-to-new-tab/background.js", "split-tabs/background.js"];
const JOBS = Number(process.env.MUTATE_JOBS || 6);

// コメントと文字列の中を 1、コードを 0 にした印 (正規表現リテラルはコード扱い。scheme の変異は別に扱う)
function codeMask(src) {
    const mask = new Uint8Array(src.length);
    let i = 0;
    while (i < src.length) {
        const c = src[i], d = src[i + 1];
        if (c === "/" && d === "/") {
            while (i < src.length && src[i] !== "\n") mask[i++] = 1;
        } else if (c === "/" && d === "*") {
            const end = src.indexOf("*/", i + 2) + 2;
            while (i < end) mask[i++] = 1;
        } else if (c === '"' || c === "'" || c === "`") {
            mask[i++] = 1;
            while (i < src.length && src[i] !== c) {
                if (src[i] === "\\") mask[i++] = 1;
                mask[i++] = 1;
            }
            mask[i++] = 1;
        } else {
            i++;
        }
    }
    return mask;
}

function sites(src, re, replacement, label) {
    const mask = codeMask(src);
    const out = [];
    for (const m of src.matchAll(re)) {
        if (mask[m.index]) continue;
        const rep = typeof replacement === "function" ? replacement(m) : replacement;
        out.push({ at: m.index, len: m[0].length, rep, label: `${label}: ${JSON.stringify(m[0])} → ${JSON.stringify(rep)}` });
    }
    return out;
}

function mutantsOf(src) {
    const list = [
        ...sites(src, /===/g, "!==", "比較"),
        ...sites(src, /!==/g, "===", "比較"),
        ...sites(src, /!=(?!=)/g, "==", "比較"),
        ...sites(src, /&&/g, "||", "論理"),
        ...sites(src, /\|\|/g, "&&", "論理"),
        ...sites(src, /\btrue\b/g, "false", "真偽"),
        ...sites(src, /\bfalse\b/g, "true", "真偽"),
        ...sites(src, /<=/g, "<", "大小"),
        ...sites(src, /<(?![=<])/g, "<=", "大小"),
        ...sites(src, />=/g, ">", "大小"),
        ...sites(src, /(?<![=>])>(?![=>])/g, ">=", "大小"),
        ...sites(src, /\+=/g, "-=", "算術"),
        ...sites(src, / \+ /g, " - ", "算術"),
        ...sites(src, /!(?=[\w(.])/g, "", "否定の除去"),
        ...sites(src, /\?\./g, ".", "?. の除去"),
        ...sites(src, /\b500\b/g, (m) => "499", "数値"),
        ...sites(src, /\b500\b/g, (m) => "501", "数値"),
        ...sites(src, /BUTTON_LEFT = 0/g, "BUTTON_LEFT = 2", "数値"),
        ...sites(src, /BUTTON_MIDDLE = 1/g, "BUTTON_MIDDLE = 2", "数値"),
        ...sites(src, /index \+ 1/g, "index", "数値"),
        ...sites(src, /e\.preventDefault\(\);/g, "", "文の削除"),
        ...sites(src, /e\.stopImmediatePropagation\(\);/g, "", "文の削除"),
        ...sites(src, /clearTimeout\(armTimer\);/g, "", "文の削除"),
        ...sites(src, /armed = true;/g, "", "文の削除"),
        ...sites(src, /\{ disarm\(\); return; \}/g, "{ return; }", "文の削除"),
        ...sites(src, /return url;/g, "return null;", "戻り値"),
    ];
    // URL の scheme の並び (正規表現リテラルの中)
    const SCHEME = "/^(https?|file|ftp):/";
    const at = src.indexOf(SCHEME);
    if (at >= 0) {
        for (const [rep, what] of [
            ["/^(http|file|ftp):/", "https を外す"], ["/^(https|file|ftp):/", "http を外す"],
            ["/^(https?|ftp):/", "file を外す"], ["/^(https?|file):/", "ftp を外す"],
            ["/(https?|file|ftp):/", "^ を外す"], ["/^(https?|file|ftp)/", ": を外す"],
            ["/^(https?|file|ftp|javascript):/", "javascript を足す"], ["/^(https?|file|ftp|data):/", "data を足す"],
            ["/^(https?|file|ftp):/i", "大文字小文字を無視"],
        ]) list.push({ at, len: SCHEME.length, rep, label: `scheme: ${what}` });
    }
    return list;
}

function runTests(extDir) {
    return new Promise((resolve) => {
        const p = spawn(process.execPath, ["--test", "--test-reporter=tap", ...TESTS], {
            env: { ...process.env, CHROME_EXT_DIR: extDir, FUZZ_N: process.env.FUZZ_N || "300" },
            stdio: ["ignore", "pipe", "pipe"],
        });
        let out = "";
        p.stdout.on("data", (d) => { out += d; });
        p.stderr.on("data", () => {});
        const timer = setTimeout(() => p.kill("SIGKILL"), 120000);
        p.on("close", (code) => {
            clearTimeout(timer);
            const failed = new Set();
            for (const m of out.matchAll(/^\s*not ok \d+ - (.*)$/gm)) failed.add(m[1].trim());
            resolve({ code, failed, timedOut: code === null });
        });
    });
}

function copyExt() {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "zr-mutant-"));
    fs.cpSync(SRC_DIR, dir, { recursive: true });
    return dir;
}

async function main() {
    const base = copyExt();
    const baseline = await runTests(base);
    fs.rmSync(base, { recursive: true, force: true });
    console.log(`変異前から落ちる検査 ${baseline.failed.size} 件 (不具合の検査と、それを含む describe)`);

    const jobs = [];
    for (const rel of FILES) {
        const src = fs.readFileSync(path.join(SRC_DIR, rel), "utf8");
        for (const m of mutantsOf(src)) {
            const line = src.slice(0, m.at).split("\n").length;
            // MUT_LINES="split-tabs/background.js:14,15" のように、そのファイルのその行だけに絞れる
            if (process.env.MUT_LINES) {
                const [f, ls] = process.env.MUT_LINES.split(":");
                if (rel !== f || !ls.split(",").map(Number).includes(line)) continue;
            }
            jobs.push({ rel, line, ...m, mutated: src.slice(0, m.at) + m.rep + src.slice(m.at + m.len) });
        }
    }
    const results = [];
    let next = 0;
    async function worker() {
        while (next < jobs.length) {
            const j = jobs[next++];
            const dir = copyExt();
            fs.writeFileSync(path.join(dir, j.rel), j.mutated);
            const r = await runTests(dir);
            fs.rmSync(dir, { recursive: true, force: true });
            const newly = [...r.failed].filter((t) => !baseline.failed.has(t));
            results.push({ ...j, killed: r.timedOut || newly.length > 0, by: r.timedOut ? ["(時間切れ)"] : newly });
        }
    }
    await Promise.all(Array.from({ length: JOBS }, worker));
    results.sort((a, b) => a.rel.localeCompare(b.rel) || a.line - b.line);
    const byFile = {};
    for (const r of results) {
        byFile[r.rel] ??= { killed: 0, total: 0 };
        byFile[r.rel].total++;
        if (r.killed) byFile[r.rel].killed++;
    }
    for (const [f, s] of Object.entries(byFile)) console.log(`${f}: 検出 ${s.killed}/${s.total}`);
    const alive = results.filter((r) => !r.killed);
    console.log(`合計: 検出 ${results.length - alive.length}/${results.length}`);
    for (const r of alive) console.log(`  生き残り ${r.rel}:${r.line} ${r.label}`);
    if (process.env.MUTATE_VERBOSE) {
        for (const r of results.filter((x) => x.killed)) console.log(`  検出 ${r.rel}:${r.line} ${r.label} ← ${r.by[0]}`);
    }
}

main();
