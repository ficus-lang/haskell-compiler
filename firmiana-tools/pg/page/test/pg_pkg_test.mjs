// pg_pkg_test.mjs (PG-5): the package picker and the project-file tab in headless Chrome and Firefox (PG-7: and WebKit, browsers.mjs).
//   node pg_pkg_test.mjs --url http://127.0.0.1:PORT/ [--shots DIR] [--browsers chrome,firefox,webkit]     the online page (pg_serve.py DIST)
//   node pg_pkg_test.mjs --local --firmiana BIN --work DIR --home PKGHOME [--shots DIR] [--browsers ...]
// Local: starts `BIN playground` itself, with the package list from a web server of this script (FIRMIANA_PLAYGROUND_INDEX_URL) and a
// copy of PKGHOME per browser; the network otherwise as the caller says (none). Checks search, Add, Remove, the errors, both
// directions between the picker and elm.json, the list offline from the cache, the theme after a restart, and the refusal while a
// compile runs. Online: search, the note, Add, compile with the added package, Remove, editing elm.json, reload.
// Prints one JSON line per browser; exit 1 on a failure.
import fs from "node:fs";
import path from "node:path";
import http from "node:http";
import { spawn } from "node:child_process";
import { startBrowser } from "./browsers.mjs";   // PG-7: chrome, firefox, webkit

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const local = a.includes("--local"), firmiana = opt("--firmiana"), work = opt("--work"), pkgHome = opt("--home"), shots = opt("--shots", null);
const base = opt("--url", null);
const browsers = opt("--browsers", "chrome,firefox").split(",");
const exe = { chrome: "/usr/bin/google-chrome", firefox: "/usr/bin/firefox" };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
if (shots) fs.mkdirSync(shots, { recursive: true });

async function until(page, fn, arg, ms = 60000) {
  const t = Date.now();
  for (;;) {
    const v = await page.evaluate(fn, arg).catch(() => null);
    if (v) return v;
    if (Date.now() - t > ms) throw new Error("timeout: " + fn.toString().slice(0, 140) + " " + JSON.stringify(arg));
    await sleep(50);
  }
}
async function untilNode(fn, ms = 15000) {
  const t = Date.now();
  for (;;) {
    const v = fn();
    if (v || Date.now() - t > ms) return v;
    await sleep(100);
  }
}
const read = (f) => { try { return fs.readFileSync(f, "utf8"); } catch (e) { return null; } };
const deps = (text) => JSON.parse(text).dependencies;

const LIST = [
  ["elm/random", "Generate random numbers and values", "1.0.0"], ["elm/regex", "Work with regular expressions", "1.0.0"],
  ["elm/http", "Make HTTP requests", "2.0.0"], ["elm/json", "Encode and decode JSON values", "1.1.3"],
  ["elm/browser", "Run Elm in browsers", "1.0.2"], ["nobody/nothing", "A package that is not there", "1.0.0"],
].map(([name, summary, version]) => ({ name, summary, license: "BSD-3-Clause", version }));

function indexServer() {
  return new Promise((resolve) => {
    const s = http.createServer((q, r) => { r.writeHead(200, { "Content-Type": "application/json", Connection: "close" }); r.end(JSON.stringify(LIST)); });
    s.listen(0, "127.0.0.1", () => resolve({ s, url: "http://127.0.0.1:" + s.address().port + "/search.json" }));
  });
}

function startServer(folder, env) {
  return new Promise((resolve, reject) => {
    const p = spawn(firmiana, ["playground", folder, "--no-browser"], { stdio: ["ignore", "pipe", "pipe"], env: { ...process.env, ...env } });
    let text = "";
    p.stdout.on("data", (d) => {
      text += d;
      const m = /http:\/\/127\.0\.0\.1:(\d+)\/([0-9a-f]+)\//.exec(text);
      if (m) resolve({ p, url: m[0] });
    });
    p.on("exit", (c) => reject(new Error("the server ended (" + c + "): " + text)));
    setTimeout(() => reject(new Error("no URL: " + text)), 60000);
  });
}
const stopServer = (srv) => new Promise((r) => { if (srv.p.exitCode !== null) return r(); srv.p.on("exit", r); srv.p.kill(); });

// ---- the page
const editorText = (page) => page.evaluate(() => document.querySelector("fmn-editor").text);
const setEditor = (page, text) => page.evaluate((t) => {
  const v = document.querySelector("fmn-editor").view;
  v.dispatch({ changes: { from: 0, to: v.state.doc.length, insert: t } });
}, text);
const textOf = (page, sel) => page.evaluate((s) => { const e = document.querySelector(s); return e ? e.innerText : null; }, sel);
const names = (page, sel) => page.evaluate((s) => [...document.querySelectorAll(s + " li")].map((l) => l.dataset.name), sel);
const ready = (page) => until(page, () => window.pg && pg.times.ready && pg.results.length, null, 120000);
async function tab(page, p) {
  await page.click(`.tab-name[data-path="${p}"]`);
  await until(page, (q) => document.querySelector("fmn-editor").dataset.path === q, p, 5000);
  await sleep(100);
}
async function openPackages(page) {
  await page.click("#packages");
  await page.waitForSelector("#pkg-count, #pkg-results", { timeout: 60000 });
}
async function search(page, q) {
  await page.$eval("#pkg-search", (e) => { e.value = ""; e.dispatchEvent(new Event("input", { bubbles: true })); });
  if (q) await page.type("#pkg-search", q);
  await sleep(200);
}
// click Add or Remove of one package and give the message that follows
async function change(page, list, button, name) {
  await page.click(`${list} li[data-name="${name}"] ${button}`);
  await sleep(100);
  await until(page, () => !document.getElementById("pkg-busy") && !!document.getElementById("pkg-message"), null, 60000).catch(async (e) => {
    const state = await page.evaluate(() => JSON.stringify({ log: pg.log.slice(-8), panel: (document.getElementById("packages-panel") || {}).innerText, banner: (document.getElementById("disk-banner") || {}).innerText }));
    throw new Error(e.message + " " + state);
  });
  return textOf(page, "#pkg-message");
}
const add = (page, name) => change(page, "#pkg-results", ".pkg-add", name);
const remove = (page, name) => change(page, "#pkg-project", ".pkg-remove", name);
async function compile(page) {
  const n = await page.evaluate(() => pg.results.length);
  await page.click("#compile");
  await until(page, (k) => pg.results.length > k, n, 120000);
  return page.evaluate(() => pg.results[pg.results.length - 1]);
}
const theme = (page) => page.evaluate(() => document.documentElement.dataset.theme);

const USES = (mod) => `module Main exposing (main)\n\nimport Html exposing (text)\nimport ${mod}\n\n\nmain =\n    text "ok"\n`;

async function pictures(page, prefix, q) {
  if (!shots) return;
  await search(page, q);
  for (const t of ["light", "dark"]) {
    await page.select("#theme", t);
    await sleep(400);
    await page.screenshot({ path: path.join(shots, prefix + "-" + t + ".png") });
  }
}

async function localRun(name, check, b) {
  const folder = path.join(work, "pkg-" + name), home = path.join(work, "home-" + name);
  fs.cpSync(pkgHome, home, { recursive: true });
  const index = await indexServer();
  const env = { FIRMIANA_HOME: home, FIRMIANA_PLAYGROUND_INDEX_URL: index.url, no_proxy: "127.0.0.1,localhost" };
  const elm = path.join(folder, "elm.json"), main = path.join(folder, "src", "Main.elm");
  let srv = await startServer(folder, env);
  try {
    let page = await b.newPage();
    await page.setViewport({ width: 1280, height: 760 });
    await page.goto(srv.url, { waitUntil: "load" });
    await ready(page);
    const starter = read(elm);

    await openPackages(page);
    check("list-count", (await textOf(page, "#pkg-count")) === "Type to search 6 packages.", await textOf(page, "#packages-panel"));
    check("age-shown", /fetched/.test(await textOf(page, "#pkg-age")), await textOf(page, "#pkg-age"));
    check("in-project", (await names(page, "#pkg-project")).join() === "elm/browser,elm/core,elm/html", await names(page, "#pkg-project"));
    check("core-has-no-remove", !(await page.$('#pkg-project li[data-name="elm/core"] button')));
    await search(page, "random");
    check("search-name", (await names(page, "#pkg-results")).join() === "elm/random", await names(page, "#pkg-results"));
    check("search-version", (await textOf(page, "#pkg-results .pkg-version")) === "1.0.0");
    await search(page, "regular EXPRESSIONS");
    check("search-summary", (await names(page, "#pkg-results")).join() === "elm/regex", await names(page, "#pkg-results"));
    await pictures(page, "local-" + name, "s");
    await page.select("#theme", "system");

    await search(page, "random");
    check("add-message", (await add(page, "elm/random")) === "Added elm/random.", await textOf(page, "#pkg-message"));
    check("add-on-disk", deps(read(elm)).direct["elm/random"] === "1.0.0", read(elm));
    check("add-listed", (await names(page, "#pkg-project")).includes("elm/random"));
    check("add-shows-present", !!(await page.$('#pkg-results li[data-name="elm/random"] .pkg-present')));
    await tab(page, "elm.json");
    check("add-in-editor", (await editorText(page)) === read(elm), await editorText(page));
    await tab(page, "Main.elm");
    await setEditor(page, USES("Random"));
    let r = await compile(page);
    check("compile-with-added", r.ok, r.text);
    await openPackagesIfShut(page);
    check("remove-message", (await remove(page, "elm/random")) === "Removed elm/random.", await textOf(page, "#pkg-message"));
    check("remove-on-disk", !deps(read(elm)).direct["elm/random"] && !deps(read(elm)).indirect["elm/random"], read(elm));
    check("remove-unlisted", !(await names(page, "#pkg-project")).includes("elm/random"));
    r = await compile(page);
    check("compile-without-removed", !r.ok, r.text);

    // errors: shown in the page, elm.json as it was
    const before = read(elm);
    await search(page, "nobody");
    const bad = await add(page, "nobody/nothing");
    check("error-shown", /UNKNOWN PACKAGE/.test(bad) && !!(await page.$("pre#pkg-message.pkg-error")), bad);
    check("error-keeps-file", read(elm) === before);

    // elm.json typed by hand -> the picker
    await tab(page, "elm.json");
    await setEditor(page, before.replace(/,\s*"elm\/html": "1\.0\.0"/, "").replace('"indirect": {', '"indirect": {\n            "elm/html": "1.0.0",'));
    await until(page, () => !document.querySelector('#pkg-project li[data-name="elm/html"]'), null, 5000).catch(() => null);
    check("file-to-picker", !(await names(page, "#pkg-project")).includes("elm/html"), await names(page, "#pkg-project"));
    check("file-saved", await untilNode(() => !deps(read(elm)).direct["elm/html"], 8000), read(elm));
    await setEditor(page, "{ not json");
    await page.waitForSelector("#pkg-file-error", { timeout: 5000 });
    await search(page, "regex");
    check("broken-file-disables", await page.$eval("#pkg-results .pkg-add", (e) => e.disabled));
    await setEditor(page, starter);
    check("file-restored", await untilNode(() => read(elm) === starter, 8000), read(elm));

    // changed by another program -> the banner -> Load -> the picker
    const outside = starter.replace('"elm/html": "1.0.0"', '"elm/html": "1.0.0",\n            "elm/regex": "1.0.0"');
    fs.writeFileSync(elm, outside);
    await page.waitForSelector("#disk-banner", { timeout: 10000 });
    check("outside-banner", /elm\.json/.test(await textOf(page, "#disk-banner")));
    await page.click("#disk-reload");
    await until(page, () => !document.getElementById("disk-banner"), null, 10000);
    await sleep(300);
    check("outside-loaded", (await editorText(page)) === outside && (await names(page, "#pkg-project")).includes("elm/regex"),
      await names(page, "#pkg-project"));
    check("outside-kept-on-disk", read(elm) === outside);

    // the theme and the list after a restart without the network's list
    await page.select("#theme", "dark");
    await sleep(600);
    await page.close();
    await stopServer(srv);
    index.s.close();
    srv = await startServer(folder, env);
    page = await b.newPage();
    await page.setViewport({ width: 1280, height: 760 });
    await page.goto(srv.url, { waitUntil: "load" });
    check("theme-after-restart", (await theme(page)) === "dark", await theme(page));
    await ready(page);
    check("theme-choice-after-restart", (await page.$eval("#theme", (e) => e.value)) === "dark");
    await openPackages(page);
    await search(page, "regex");
    check("offline-search", (await names(page, "#pkg-results")).join() === "elm/regex", await names(page, "#pkg-results"));
    await page.click("#pkg-refresh");
    await page.waitForSelector("#pkg-list-error", { timeout: 60000 });
    check("offline-refresh-error", /could not fetch/.test(await textOf(page, "#pkg-list-error")), await textOf(page, "#pkg-list-error"));
    check("offline-list-kept", (await names(page, "#pkg-results")).join() === "elm/regex");
    await page.select("#theme", "system");
    await page.close();
    await stopServer(srv);

    // a folder of the user's without a project file: the page makes none
    const bare = path.join(work, "bare-" + name);
    fs.mkdirSync(path.join(bare, "src"), { recursive: true });
    fs.writeFileSync(path.join(bare, "src", "Main.elm"), USES("Html.Attributes"));
    srv = await startServer(bare, env);
    page = await b.newPage();
    await page.setViewport({ width: 1280, height: 760 });
    await page.goto(srv.url, { waitUntil: "load" });
    await ready(page);
    const none = await compile(page);
    await openPackages(page);
    await sleep(1500);
    check("no-project-file-made", !none.ok && !fs.existsSync(path.join(bare, "elm.json")) && !!(await page.$("#pkg-file-error")),
      fs.readdirSync(bare).join() + " " + none.text);
    await page.close();
    await stopServer(srv);

    // while a compile runs (the child waits until the 30 s limit)
    srv = await startServer(folder, { ...env, FIRMIANA_PLAYGROUND_CHILD_WAIT: "1", FIRMIANA_PLAYGROUND_TIMEOUT_MS: "30000" });
    page = await b.newPage();
    await page.setViewport({ width: 1280, height: 760 });
    await page.goto(srv.url, { waitUntil: "load" });
    await until(page, () => window.pg && pg.times.ready, null, 60000);
    await until(page, () => /Compiling/.test(document.getElementById("status").innerText), null, 10000);
    await openPackages(page);
    const held = read(elm);
    await search(page, "random");
    const refused = await add(page, "elm/random");
    check("refused-add-while-compiling", /compile .*is running/.test(refused), refused);
    const refused2 = await remove(page, "elm/html");
    check("refused-remove-while-compiling", /compile .*is running/.test(refused2), refused2);
    check("refused-keeps-file", read(elm) === held);
    await page.close();
  } finally {
    await stopServer(srv).catch(() => {});
    try { index.s.close(); } catch (e) {}
  }
}

async function openPackagesIfShut(page) {
  if (!(await page.$("#packages-panel"))) await openPackages(page);
}

async function onlineRun(name, check, b) {
  const page = await b.newPage();
  await page.setViewport({ width: 1280, height: 760 });
  await page.goto(base, { waitUntil: "load" });
  await ready(page);
  await tab(page, "elm.json");
  const starter = await editorText(page);
  check("file-tab", deps(starter).direct["elm/html"] === "1.0.1", starter);
  await openPackages(page);
  check("list-count", (await textOf(page, "#pkg-count")) === "Type to search 107 packages.", await textOf(page, "#pkg-count"));
  check("note-local", /fmn playground/.test(await textOf(page, "#pkg-online-note")));
  await search(page, "zzz");
  check("not-in-list", !!(await page.$("#pkg-none")) && /local playground/.test(await textOf(page, "#pkg-online-note")));
  await search(page, "decode json");
  check("search-summary", (await names(page, "#pkg-results")).includes("elm/json"), await names(page, "#pkg-results"));
  check("add-message", (await add(page, "elm/json")) === "Added elm/json.", await textOf(page, "#pkg-message"));
  let d = deps(await editorText(page));
  check("add-in-editor", d.direct["elm/json"] === "1.1.4" && !d.indirect["elm/json"], JSON.stringify(d));
  check("add-listed", (await names(page, "#pkg-project")).includes("elm/json"));
  await pictures(page, "online-" + name, "e");
  await page.select("#theme", "system");
  await tab(page, "Main.elm");
  await setEditor(page, "module Main exposing (main)\n\nimport Html exposing (text)\nimport Json.Encode as E\n\n\nmain =\n    text (E.encode 0 (E.int 42))\n");
  let r = await compile(page);
  check("compile-with-added", r.ok, r.text);
  await openPackagesIfShut(page);
  check("remove-message", (await remove(page, "elm/json")) === "Removed elm/json.", await textOf(page, "#pkg-message"));
  await tab(page, "elm.json");
  d = deps(await editorText(page));
  check("remove-to-indirect", !d.direct["elm/json"] && d.indirect["elm/json"] === "1.1.4", JSON.stringify(d));
  r = await compile(page);
  check("compile-without-direct", !r.ok, r.text);
  await openPackagesIfShut(page);
  check("remove-browser", (await remove(page, "elm/browser")) === "Removed elm/browser.");
  d = deps(await editorText(page));
  check("remove-prunes", !d.indirect["elm/url"] && !d.indirect["elm/time"] && !d.indirect["elm/browser"] && !!d.indirect["elm/json"], JSON.stringify(d));
  await search(page, "time");
  await add(page, "elm/time");
  // typed by hand -> the picker, and kept over a reload
  await setEditor(page, starter.replace(/,\s*"elm\/html": "1\.0\.1"/, ""));
  await until(page, () => !document.querySelector('#pkg-project li[data-name="elm/html"]'), null, 5000).catch(() => null);
  check("file-to-picker", !(await names(page, "#pkg-project")).includes("elm/html"), await names(page, "#pkg-project"));
  const typed = await editorText(page);
  await sleep(1800);
  await page.reload({ waitUntil: "load" });
  await until(page, () => window.pg && pg.times.ready, null, 120000);
  await sleep(300);
  check("file-after-reload", (await editorText(page)) === typed, await editorText(page));
  await setEditor(page, starter);
  await sleep(1300);
  await page.close();
}

async function one(name) {
  const res = { browser: name, checks: {} };
  const check = (k, ok, info) => { res.checks[k] = ok ? "ok" : "FAIL" + (info !== undefined ? ": " + String(info).slice(0, 900) : ""); };
  const b = await startBrowser(name, { headless: true,
    args: name === "chrome" ? ["--no-first-run", "--no-default-browser-check"] : [] });
  try {
    res.version = await b.version();
    await (local ? localRun : onlineRun)(name, check, b);
  } catch (e) {
    check("exception", false, e.stack || e);
  } finally {
    await b.close();
  }
  return res;
}

let failed = 0, total = 0;
for (const n of browsers) {
  const r = await one(n);
  console.log(JSON.stringify(r));
  total += Object.values(r.checks).length;
  failed += Object.values(r.checks).filter((v) => v !== "ok").length;
}
console.log("picker: " + total + " checks, " + failed + " failed");
if (!local && base) await fetch(new URL("result", base), { method: "POST", body: "[]" }).catch(() => {});
process.exit(failed ? 1 : 0);
