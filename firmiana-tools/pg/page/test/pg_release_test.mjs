// pg_release_test.mjs (PG-6): the release page in headless Chrome and Firefox (PG-7: and WebKit, browsers.mjs).
//   node pg_release_test.mjs --dist DIR [--shots DIR] [--browsers chrome,firefox,webkit] [--bundled-decoder]     DIR: page/dist or pg_dist.sh's folder
// PG-7: --bundled-decoder opens the page with ?pgtest-decoder=bundled, so the bundled decoder runs where the browser has brotli.
// Serves DIR itself (no HTTP caching). Checks: the compiler arrives as fmn.wasm.br and is decompressed by the browser or by
// the bundled decoder (loaded only then), also when the server sends it with Content-Encoding; a Vector program compiles and
// runs in a fresh page, after an Add, after project switches; an elm.json with another minor or patch version of a curated
// package gets an offer that switches and compiles, another major version only the refusal. Prints one JSON line per browser.
import fs from "node:fs";
import path from "node:path";
import http from "node:http";
import { startBrowser } from "./browsers.mjs";   // PG-7: chrome, firefox, webkit

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const dist = path.resolve(opt("--dist")), shots = opt("--shots", null), forced = a.includes("--bundled-decoder");
const browsers = opt("--browsers", "chrome,firefox").split(",");
const exe = { chrome: "/usr/bin/google-chrome", firefox: "/usr/bin/firefox" };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
if (shots) fs.mkdirSync(shots, { recursive: true });

const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".mjs": "text/javascript", ".json": "application/json",
  ".css": "text/css" };
let asked = [], encode = false;   // encode: the .br file is sent with Content-Encoding, as some hosts do
function serve() {
  return new Promise((resolve) => {
    const s = http.createServer((q, r) => {
      const p = decodeURIComponent(new URL(q.url, "http://x").pathname);
      const file = path.join(dist, p === "/" ? "index.html" : p);
      asked.push(p);
      if (!file.startsWith(dist + path.sep) || !fs.existsSync(file)) { r.writeHead(404); r.end(); return; }
      const head = { "Content-Type": TYPES[path.extname(file)] || "application/octet-stream", "Cache-Control": "no-store" };
      if (encode && p.endsWith(".br")) head["Content-Encoding"] = "br";
      r.writeHead(200, head);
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
async function add(page, name) {
  if (!(await page.$("#packages-panel"))) await page.click("#packages");
  await page.waitForSelector("#pkg-count, #pkg-results", { timeout: 60000 });
  await page.$eval("#pkg-search", (e) => { e.value = ""; e.dispatchEvent(new Event("input", { bubbles: true })); });
  await page.type("#pkg-search", name.split("/")[1]);
  await sleep(200);
  await page.click(`#pkg-results li[data-name="${name}"] .pkg-add`);
  await sleep(100);
  await until(page, () => !document.getElementById("pkg-busy") && !!document.getElementById("pkg-message"));
  const said = await textOf(page, "#pkg-message");
  await page.click("#packages-close");
  return said;
}
const results = (page) => page.evaluate(() => pg.results.length);
const nextResult = async (page, n) => {
  await until(page, (k) => pg.results.length > k, n);
  return page.evaluate(() => pg.results[pg.results.length - 1]);
};
async function compile(page) {
  const n = await results(page);
  await page.click("#compile");
  return nextResult(page, n);
}
const ready = (page) => until(page, () => window.pg && pg.times.ready && pg.results.length && pg.results[pg.results.length - 1]);
async function shows(page, text) {
  await until(page, (t) => pg.output.includes(t), text, 20000).catch(() => null);
  return page.evaluate((t) => pg.output.includes(t), text);
}
const VECTOR = "vector: 1, 2, 3, 250";
// compile the vector project and see its output (the frame's text is cleared by a compile of something else in between)
async function vector(page, check, name) {
  const r = await compile(page);
  check(name, r.ok && (await shows(page, VECTOR)), r.text || (await page.evaluate(() => pg.output + " " + pg.errors.join())));
  return Math.round(r.ms);
}

async function run(name, check, b, url, info) {
  const page = await b.newPage();
  await page.setViewport({ width: 1280, height: 760 });
  asked = []; encode = false;
  await page.goto(url, { waitUntil: "load" });
  let r = await ready(page);
  check("start-compiles", r.ok, r.text);
  info.compileMs = { counter: Math.round(r.ms) };
  const native = await page.evaluate(() => { try { new DecompressionStream("brotli"); return true; } catch (e) { return false; } });
  info.nativeBrotli = native;
  info.decoder = await page.evaluate(() => pg.ready.decoder);
  info.times = await page.evaluate(() => ({ readyMs: pg.times.readyMs, fetchMs: pg.ready.fetchMs, unpackMs: pg.ready.unpackMs }));
  info.forced = forced;
  check("decoder", info.decoder === (native && !forced ? "native" : "bundled"), [info.decoder, native, forced]);
  check("decoder-only-when-needed", asked.some((p) => /^\/vendor\/brotli-decode-[0-9a-f]+\.mjs$/.test(p)) === (!native || forced), asked);
  check("br-served", asked.some((p) => /^\/firmiana-[0-9a-f]+\.wasm\.br$/.test(p)) && !asked.some((p) => p.endsWith(".wasm")) && !asked.some((p) => p.startsWith("/bundle/project")), asked);

  // (b): Vector in a fresh page, after an Add, after project switches
  await page.select("#examples", "vector");
  await until(page, () => /Vector/.test(document.querySelector("fmn-editor").text), null, 20000);
  await sleep(300);
  info.compileMs.vectorFirst = await vector(page, check, "vector");
  info.compileMs.vectorWarm = await vector(page, check, "vector-warm");
  const first = await page.$eval("#project", (e) => e.value);
  let said = await add(page, "elm/random");
  check("add", said === "Added elm/random.", said);
  await vector(page, check, "vector-after-add");
  if (shots) await page.screenshot({ path: path.join(shots, "release-" + name + "-vector.png") });
  let n = await results(page);
  await page.click("#new-project");
  await sleep(300);
  r = await compile(page);
  check("new-project-compiles", r.ok, r.text);
  await page.select("#project", first);
  await until(page, () => /Vector/.test(document.querySelector("fmn-editor").text), null, 20000);
  await sleep(300);
  await vector(page, check, "vector-after-switch");
  await page.select("#examples", "vector");   // another new project, with the start elm.json again
  await sleep(500);
  await vector(page, check, "vector-new-example");

  // versions: another patch of two curated packages, one in the start project and one that needs a bundle
  await page.click("#new-project");
  await sleep(500);
  await tab(page, "elm.json");
  const starter = await editorText(page);
  const older = starter.replace('"elm/json": "1.1.4"', '"elm/json": "1.1.3"')
    .replace('"elm/html": "1.0.1"', '"elm/html": "1.0.1",\n            "mdgriffith/elm-ui": "1.1.0"');
  await setEditor(page, older);
  asked = [];
  r = await compile(page);
  check("minor-refused", !r.ok && /the project file asks for 1\.1\.3/.test(r.text) && !asked.some((p) => p.startsWith("/bundle/")), [r.text, asked]);
  await page.waitForSelector("#version-offer", { timeout: 5000 }).catch(() => null);
  const offer = (await textOf(page, "#version-offer")) || "";
  check("offer", offer.includes("elm/json 1.1.3 → 1.1.4") && offer.includes("mdgriffith/elm-ui 1.1.0 → 1.1.8"), offer);
  if (shots) await page.screenshot({ path: path.join(shots, "release-" + name + "-offer.png") });
  if (await page.$("#version-switch")) {
    n = await results(page);
    await page.click("#version-switch");
    r = await nextResult(page, n);
    check("switched-compiles", r.ok, r.text);
    check("switched-fetched", asked.some((p) => p.startsWith("/bundle/pkg/mdgriffith/elm-ui-1.1.8")), asked);
    await tab(page, "elm.json");
    const now = await editorText(page);
    check("switched-file", now.includes('"elm/json": "1.1.4"') && now.includes('"mdgriffith/elm-ui": "1.1.8"'), now);
    check("offer-gone", !(await page.$("#version-offer")));
  }
  await tab(page, "elm.json");
  await setEditor(page, starter.replace('"elm/json": "1.1.4"', '"elm/json": "2.0.0"'));
  r = await compile(page);
  await sleep(200);
  check("major-refused", !r.ok && /the project file asks for 2\.0\.0/.test(r.text) && !(await page.$("#version-offer")), r.text);
  await setEditor(page, starter.replace('"elm/json": "1.1.4"', '"elm/json": "1.1.3"').replace('"elm/html": "1.0.1"', '"elm/html": "2.0.0"'));
  r = await compile(page);
  await sleep(200);
  check("mixed-refused", !r.ok && !(await page.$("#version-offer")), r.text);
  if (shots) await page.screenshot({ path: path.join(shots, "release-" + name + "-major.png") });
  await sleep(1300);
  await page.close();

  // a host that sends the .br file with Content-Encoding: the browser has undone it already
  const fresh = await b.createBrowserContext();   // nothing stored: the start project
  const p2 = await fresh.newPage();
  encode = true;
  await p2.goto(url, { waitUntil: "load" });
  r = await ready(p2);
  const how = await p2.evaluate(() => pg.ready.decoder);
  check("content-encoding", r.ok && how === "none", [how, r.text]);
  await fresh.close();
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

const served = await serve(), s = served.s, url = served.url + (forced ? "?pgtest-decoder=bundled" : "");
let failed = 0;
for (const n of browsers) {
  const r = await one(n, url);
  console.log(JSON.stringify(r));
  failed += Object.values(r.checks).filter((v) => v !== "ok").length;
}
s.close();
process.exit(failed ? 1 : 0);
