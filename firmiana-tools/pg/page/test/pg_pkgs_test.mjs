// pg_pkgs_test.mjs (PG-5b): the package bundles of the online page in headless Chrome and Firefox (PG-7: and WebKit, browsers.mjs).
//   node pg_pkgs_test.mjs --dist DIR [--shots DIR] [--browsers chrome,firefox,webkit]     DIR: page/dist built with a pg_pkgs.py bundle
// Serves DIR itself (no HTTP caching), so it can count the requests for package bundles and make them fail. Checks: none at
// page start; search, Add elm-geometry, compile and run a program that uses it; after a reload the project compiles and the
// packages are added again from the browser's cache with no request; a failed fetch is shown and leaves the project file as it
// was, and the next Add works. Prints one JSON line per browser; exit 1 on a failure.
import fs from "node:fs";
import path from "node:path";
import http from "node:http";
import { startBrowser } from "./browsers.mjs";   // PG-7: chrome, firefox, webkit

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const dist = path.resolve(opt("--dist")), shots = opt("--shots", null);
const browsers = opt("--browsers", "chrome,firefox").split(",");
const exe = { chrome: "/usr/bin/google-chrome", firefox: "/usr/bin/firefox" };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
if (shots) fs.mkdirSync(shots, { recursive: true });

const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".mjs": "text/javascript", ".json": "application/json",
  ".css": "text/css", ".wasm": "application/wasm" };
let asked = [], fail = false;   // the bundle requests; fail: answer them (not the index) with 500
function serve() {
  return new Promise((resolve) => {
    const s = http.createServer((q, r) => {
      const p = decodeURIComponent(new URL(q.url, "http://x").pathname);
      const file = path.join(dist, p === "/" ? "index.html" : p);
      if (p.startsWith("/bundle/pkg/")) {
        asked.push(p.slice("/bundle/pkg/".length));
        if (fail && p.endsWith(".tgz")) { r.writeHead(500); r.end(); return; }
      }
      if (!file.startsWith(dist + path.sep) || !fs.existsSync(file)) { r.writeHead(404); r.end(); return; }
      r.writeHead(200, { "Content-Type": TYPES[path.extname(file)] || "application/octet-stream", "Cache-Control": "no-store" });
      fs.createReadStream(file).pipe(r);
    });
    s.listen(0, "127.0.0.1", () => resolve({ s, url: "http://127.0.0.1:" + s.address().port + "/" }));
  });
}

async function until(page, fn, arg, ms = 120000) {
  const t = Date.now();
  for (;;) {
    const v = await page.evaluate(fn, arg).catch(() => null);
    if (v) return v;
    if (Date.now() - t > ms) throw new Error("timeout: " + fn.toString().slice(0, 140) + " " + JSON.stringify(arg));
    await sleep(50);
  }
}
const editorText = (page) => page.evaluate(() => document.querySelector("fmn-editor").text);
const setEditor = (page, text) => page.evaluate((t) => {
  const v = document.querySelector("fmn-editor").view;
  v.dispatch({ changes: { from: 0, to: v.state.doc.length, insert: t } });
}, text);
const textOf = (page, sel) => page.evaluate((s) => { const e = document.querySelector(s); return e ? e.innerText : null; }, sel);
async function tab(page, p) {
  await page.click(`.tab-name[data-path="${p}"]`);
  await until(page, (q) => document.querySelector("fmn-editor").dataset.path === q, p, 5000);
  await sleep(100);
}
async function openPackages(page) {
  if (!(await page.$("#packages-panel"))) await page.click("#packages");
  await page.waitForSelector("#pkg-count, #pkg-results", { timeout: 60000 });
}
async function search(page, q) {
  await openPackages(page);
  await page.$eval("#pkg-search", (e) => { e.value = ""; e.dispatchEvent(new Event("input", { bubbles: true })); });
  await page.type("#pkg-search", q);
  await sleep(200);
}
async function change(page, list, button, name) {
  await openPackages(page);
  await page.click(`${list} li[data-name="${name}"] ${button}`);
  await sleep(100);
  await until(page, () => !document.getElementById("pkg-busy") && !!document.getElementById("pkg-message"));
  return textOf(page, "#pkg-message");
}
async function add(page, name) { await search(page, name.split("/")[1]); return change(page, "#pkg-results", ".pkg-add", name); }
const remove = (page, name) => change(page, "#pkg-project", ".pkg-remove", name);
async function compile(page) {
  const n = await page.evaluate(() => pg.results.length);
  await page.click("#compile");
  await until(page, (k) => pg.results.length > k, n);
  return page.evaluate(() => pg.results[pg.results.length - 1]);
}
const ready = (page) => until(page, () => window.pg && pg.times.ready && pg.results.length && pg.results[pg.results.length - 1]);
const cacheKeys = (page) => page.evaluate(async () => (await (await caches.open("firmiana-playground-packages")).keys()).length);

const PROGRAM = `module Main exposing (main)

import Html exposing (text)
import Length
import Point2d


main =
    text ("distance " ++ String.fromFloat (Length.inMeters (Point2d.distanceFrom (Point2d.meters 0 0) (Point2d.meters 3 4))))
`;

async function run(name, check, b, url, info) {
  const page = await b.newPage();
  await page.setViewport({ width: 1280, height: 760 });
  asked = []; fail = false;
  await page.goto(url, { waitUntil: "load" });
  await ready(page);
  await sleep(500);
  check("nothing-at-start", asked.length === 0, asked);
  await tab(page, "elm.json");
  const starter = await editorText(page);

  await openPackages(page);
  check("list-count", (await textOf(page, "#pkg-count")) === "Type to search 107 packages.", await textOf(page, "#pkg-count"));
  await search(page, "geometry");
  check("search", !!(await page.$('#pkg-results li[data-name="ianmackenzie/elm-geometry"]')), await textOf(page, "#pkg-results"));
  let t = Date.now();
  let said = await add(page, "ianmackenzie/elm-geometry");
  info.addMs = Date.now() - t;
  check("add", said === "Added ianmackenzie/elm-geometry.", said);
  info.added = asked.slice();
  check("add-fetched", asked.some((p) => /^index(-[0-9a-f]+)?\.json$/.test(p)) && asked.some((p) => p.startsWith("ianmackenzie/elm-geometry-3.11.0")) && !asked.some((p) => p.startsWith("elm/http")), asked);
  check("cached", (await cacheKeys(page)) === asked.length, [await cacheKeys(page), asked.length]);
  if (shots) await page.screenshot({ path: path.join(shots, "pkgs-" + name + "-added.png") });
  let n = asked.length;
  said = await add(page, "ianmackenzie/elm-units");
  check("add-units", said === "Added ianmackenzie/elm-units." && asked.length === n, [said, asked.slice(n)]);
  await tab(page, "Main.elm");
  await setEditor(page, PROGRAM);
  let r = await compile(page);
  check("compile", r.ok, r.text);
  await until(page, () => pg.output.includes("distance 5"), null, 20000).catch(() => null);
  check("run", (await page.evaluate(() => pg.output)).includes("distance 5"), await page.evaluate(() => pg.output + " " + pg.errors.join()));
  if (shots) await page.screenshot({ path: path.join(shots, "pkgs-" + name + "-run.png") });

  // reload: the stored project names the packages; they come from the cache
  await sleep(1800);
  asked = [];
  await page.reload({ waitUntil: "load" });
  r = await ready(page).then(() => page.evaluate(() => pg.results[0]));
  check("reload-compiles", r.ok, r.text);
  await until(page, () => pg.output.includes("distance 5"), null, 20000).catch(() => null);
  check("reload-runs", (await page.evaluate(() => pg.output)).includes("distance 5"), await page.evaluate(() => pg.output));
  said = await remove(page, "ianmackenzie/elm-geometry");
  check("remove", said === "Removed ianmackenzie/elm-geometry.", said);
  said = await add(page, "ianmackenzie/elm-geometry");
  check("add-again", said === "Added ianmackenzie/elm-geometry.", said);
  r = await compile(page);
  check("compile-again", r.ok, r.text);
  check("reload-no-fetch", asked.length === 0, asked);

  // a failed fetch: shown, the project file as it was; then it works
  fail = true;
  await tab(page, "elm.json");
  const before = await editorText(page);
  said = await add(page, "elm/http");
  check("fail-shown", /I could not fetch .*: HTTP 500/.test(said || ""), said);
  await sleep(300);
  check("fail-unchanged", (await editorText(page)) === before, await editorText(page));
  r = await compile(page);
  check("fail-compiles", r.ok, r.text);
  if (shots) await page.screenshot({ path: path.join(shots, "pkgs-" + name + "-fail.png") });
  fail = false;
  asked = [];
  said = await add(page, "elm/http");
  check("retry", said === "Added elm/http.", said);
  info.http = asked.slice();

  // a project file that names a version the page does not have
  await tab(page, "elm.json");
  await setEditor(page, starter.replace('"elm/json": "1.1.4"', '"elm/json": "1.1.3"'));
  r = await compile(page);
  check("other-version", !r.ok && /elm\/json 1\.1\.4, the project file asks for 1\.1\.3/.test(r.text), r.text);
  await setEditor(page, starter);
  r = await compile(page);
  check("starter-again", !r.ok, r.text);   // Main still imports Point2d
  // recorded, not checked (PG-5b note, limits): a Vector program after an Add has its overlay type-checked again
  await page.select("#examples", "vector");
  await until(page, () => /Vector/.test(document.querySelector("fmn-editor").text), null, 20000);
  r = await compile(page);
  info.vector = r.ok ? "ok" : r.text.slice(0, 200);
  said = await add(page, "elm/random");
  r = await compile(page);
  info.vectorAfterAdd = said + " / " + (r.ok ? "ok" : r.text.slice(0, 200));
  await sleep(1300);
  await page.close();
}

async function one(name, url) {
  const res = { browser: name, checks: {}, info: {} };
  const check = (k, ok, info) => { res.checks[k] = ok ? "ok" : "FAIL" + (info !== undefined ? ": " + JSON.stringify(info).slice(0, 900) : ""); };
  const b = await startBrowser(name, { headless: true,
    args: name === "chrome" ? ["--no-first-run", "--no-default-browser-check"] : [] });
  try {
    res.version = await b.version();
    await run(name, check, b, url, res.info);
  } catch (e) {
    check("exception", false, String(e.stack || e));
  } finally {
    await b.close();
  }
  return res;
}

const { s, url } = await serve();
let failed = 0;
for (const n of browsers) {
  const r = await one(n, url);
  console.log(JSON.stringify(r));
  failed += Object.values(r.checks).filter((v) => v !== "ok").length;
}
s.close();
process.exit(failed ? 1 : 0);
