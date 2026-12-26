// pg_redeploy_test.mjs (PG-6b): two builds of the online page, served one after the other from the same address.
//   node pg_redeploy_test.mjs --a DIR --b DIR [--browsers chrome,firefox,webkit]     B: another build (redeploy_b.py)
// The server sends entry.js, index.html and bundle/pkg/index.json with no-cache and every other file as immutable, as the notes
// ask of a host; in the "careless" part it lets entry.js and index.html be cached for an hour. Checks: pages opened on A go on
// as A after B replaced it: they compile; an Add that needs a file of A that is gone is refused, says the page was updated and
// leaves elm.json as it was, whether the page had read the package list before or not; none of B's hashed files reaches them.
// A reload gives B. With an old entry.js in the browser's cache the page is A or B, never both, and reloads itself when A's
// files are gone. PG-7: the package list is bundle/pkg/index-BUILD.json; while the host serves both builds' files (B's first),
// pages opened on A go on fully: search, Add, compile, with A's files only. Prints one JSON line per browser; exit 1 on a failure.
import fs from "node:fs";
import path from "node:path";
import http from "node:http";
import { startBrowser } from "./browsers.mjs";   // PG-7: chrome, firefox, webkit

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const dirs = { A: path.resolve(opt("--a")), B: path.resolve(opt("--b")) };
const browsers = opt("--browsers", "chrome,firefox").split(",");
const exe = { chrome: "/usr/bin/google-chrome", firefox: "/usr/bin/firefox" };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const manifestOf = (d) => JSON.parse(/var manifest = (\{.*\});\n/.exec(fs.readFileSync(path.join(d, "entry.js"), "utf8"))[1]);
const filesOf = (d) => new Set(fs.readdirSync(d, { recursive: true }).map((f) => "/" + f.split(path.sep).join("/")));
const builds = { A: manifestOf(dirs.A).build, B: manifestOf(dirs.B).build };
const files = { A: filesOf(dirs.A), B: filesOf(dirs.B) };
const SHORT = new Set(["/entry.js", "/index.html"]);
const isIndex = (p) => /^\/bundle\/pkg\/index-[0-9a-f]+\.json$/.test(p);
const hashedName = (p) => /-[0-9a-f]{12}\.[A-Za-z.]+$/.test(p);

const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".mjs": "text/javascript", ".json": "application/json",
  ".css": "text/css", ".txt": "text/plain" };
let now = "A", careless = false, log = [];
function serve() {
  return new Promise((resolve) => {
    const s = http.createServer((q, r) => {
      let p = decodeURIComponent(new URL(q.url, "http://x").pathname);
      if (p === "/") p = "/index.html";
      // now "AB": the host has both builds' files, B's where both have one (entry.js, index.html)
      const inside = (d) => { const f = path.join(dirs[d], p); return f.startsWith(dirs[d] + path.sep) && fs.existsSync(f) && fs.statSync(f).isFile() ? f : null; };
      const file = now === "AB" ? inside("B") || inside("A") : inside(now);
      const there = !!file;
      log.push({ p, status: there ? 200 : 404 });
      if (!there) { r.writeHead(404, { "Cache-Control": "no-store" }); r.end(); return; }
      const keep = !SHORT.has(p) ? "max-age=31536000, immutable" : careless ? "max-age=3600" : "no-cache";
      r.writeHead(200, { "Content-Type": TYPES[path.extname(file)] || "application/octet-stream", "Cache-Control": keep });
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
const ready = (page) => until(page, () => window.pg && pg.times.ready && pg.results.length && pg.results[pg.results.length - 1]);
const buildOf = (page) => page.evaluate(() => window.fmnEntry.manifest.build);
async function compile(page) {
  const n = await page.evaluate(() => pg.results.length);
  await page.click("#compile");
  await until(page, (k) => pg.results.length > k, n);
  return page.evaluate(() => pg.results[pg.results.length - 1]);
}
async function add(page, name) {
  await page.bringToFront();
  if (!(await page.$("#packages-panel"))) await page.click("#packages");
  await page.waitForSelector("#pkg-count, #pkg-results", { timeout: 60000 });
  await page.$eval("#pkg-search", (e) => { e.value = ""; e.dispatchEvent(new Event("input", { bubbles: true })); });
  await page.type("#pkg-search", name.split("/")[1]);
  await sleep(200);
  await page.click(`#pkg-results li[data-name="${name}"] .pkg-add`);
  await sleep(100);
  await until(page, () => !document.getElementById("pkg-busy") && !!document.getElementById("pkg-message"));
  const said = await page.$eval("#pkg-message", (e) => e.innerText);
  await page.click("#packages-close");
  await until(page, () => !document.getElementById("packages-panel"), null, 10000);   // drawn on the next frame
  return said;
}
async function elmJson(page) {
  await page.click('.tab-name[data-path="elm.json"]');
  await until(page, () => document.querySelector("fmn-editor").dataset.path === "elm.json", null, 5000);
  await sleep(100);
  return page.evaluate(() => document.querySelector("fmn-editor").text);
}
// what the server answered since `from`: every hashed file it served is one of that build's
const served = (from) => log.slice(from).filter((x) => x.status === 200);
const strays = (from, build) => served(from).filter((x) => hashedName(x.p) && !files[build].has(x.p)).map((x) => x.p);
const UPDATED = /playground was updated after this page was opened/;

async function open(b, url) {
  const context = await b.createBrowserContext(), page = await context.newPage();
  await page.setViewport({ width: 1280, height: 760 });
  await page.goto(url, { waitUntil: "load" });
  return { context, page };
}

async function run(check, b, url, info) {
  now = "A"; careless = false; log = [];
  // "read": it has added a package before the redeploy, so it has the package list and the bundle index; "listed": it has
  // added one that needs no bundle (the list and the module that edits elm.json, but no bundle index); "fresh": neither
  const one = await open(b, url), two = await open(b, url), fresh = await open(b, url);
  for (const [name, o] of [["read", one], ["listed", two], ["fresh", fresh]]) {
    const r = await ready(o.page);
    check(name + "-starts-A", r.ok && (await buildOf(o.page)) === builds.A, r.text);
  }
  let said = await add(one.page, "mdgriffith/elm-ui");
  check("add-before", said === "Added mdgriffith/elm-ui.", said);
  // elm/json is in the start project already (indirect), so this Add fetches no bundle and no index
  said = await add(two.page, "elm/json");
  check("listed-add-before", said === "Added elm/json.", said);
  check("listed-no-index", log.filter((x) => isIndex(x.p)).length === 1, log.map((x) => x.p));
  check("A-only", strays(0, "A").length === 0, strays(0, "A"));

  // PG-7: the host keeps A's files beside B's. Pages opened on A go on as A: search, Add (A's list and bundles), compile
  const kept = await open(b, url), keptFresh = await open(b, url);
  for (const [name, o] of [["kept", kept], ["kept-fresh", keptFresh]]) check(name + "-starts-A", (await ready(o.page)).ok);
  said = await add(kept.page, "elm/random");
  check("kept-add-before", said === "Added elm/random.", said);
  now = "AB";
  let from = log.length;
  for (const [name, o] of [["kept", kept], ["kept-fresh", keptFresh]]) {
    said = await add(o.page, "ianmackenzie/elm-units");
    check(name + "-adds-after", said === "Added ianmackenzie/elm-units.", said);
    const r = await compile(o.page);
    check(name + "-compiles-after", r.ok, r.text);
    check(name + "-is-A", (await buildOf(o.page)) === builds.A);
  }
  check("kept-index-A", served(from).some((x) => isIndex(x.p) && files.A.has(x.p)) && !served(from).some((x) => isIndex(x.p) && !files.A.has(x.p)), served(from).map((x) => x.p));
  check("kept-no-B-file", strays(from, "A").length === 0, strays(from, "A"));
  info.keptRequests = log.slice(from).map((x) => x.status + " " + x.p);
  await kept.context.close();
  await keptFresh.context.close();

  now = "B";
  from = log.length;
  for (const [name, o] of [["read", one], ["listed", two]]) {
    await o.page.bringToFront();
    const before = await elmJson(o.page);
    let r = await compile(o.page);
    check(name + "-compiles-after", r.ok, r.text);
    said = await add(o.page, "ianmackenzie/elm-units");
    info[name + "Said"] = said.slice(0, 400);
    check(name + "-add-refused", UPDATED.test(said), said);
    check(name + "-elm-json-kept", (await elmJson(o.page)) === before);
    r = await compile(o.page);
    check(name + "-still-compiles", r.ok, r.text);
  }
  // the picker's list is gone: it says why, and the page still compiles
  await fresh.page.bringToFront();
  await fresh.page.click("#packages");
  await fresh.page.waitForSelector("#pkg-list-error", { timeout: 60000 }).catch(() => null);
  const why = await fresh.page.evaluate(() => (document.getElementById("pkg-list-error") || {}).innerText || "");
  check("fresh-list-refused", UPDATED.test(why), why);
  await fresh.page.click("#packages-close");
  let c = await compile(fresh.page);
  check("fresh-compiles-after", c.ok, c.text);

  // the list it had and A's module are enough to go as far as the index, which is gone (PG-7: it has A's build in its name)
  check("listed-index-missing", log.slice(from).some((x) => isIndex(x.p) && x.status === 404 && files.A.has(x.p)), info.listedSaid);

  check("no-B-file-to-A", strays(from, "A").length === 0, strays(from, "A"));
  info.oldPageRequests = log.slice(from).map((x) => x.status + " " + x.p);

  // reload: B, whole
  from = log.length;
  await one.page.bringToFront();
  await one.page.reload({ waitUntil: "load" });
  let r = await ready(one.page);
  check("reload-is-B", (await buildOf(one.page)) === builds.B, await buildOf(one.page));
  r = await compile(one.page);
  check("reload-compiles", r.ok, r.text);
  said = await add(one.page, "ianmackenzie/elm-units");
  check("reload-adds", said === "Added ianmackenzie/elm-units.", said);
  check("B-only", strays(from, "B").length === 0, strays(from, "B"));
  await one.context.close();
  await two.context.close();
  await fresh.context.close();

  // a careless host: the browser may keep entry.js and index.html of A
  now = "A"; careless = true;
  const three = await open(b, url);
  await ready(three.page);
  now = "B";
  from = log.length;
  await three.page.goto(url + "vendor/VERSIONS.txt");
  await three.page.goto(url, { waitUntil: "load" });
  r = await ready(three.page);
  let build = await buildOf(three.page);
  info.visitedAgain = build === builds.A ? "A (from the cache)" : "B";
  check("again-whole", r.ok && (build === builds.A ? strays(from, "A") : served(from).filter((x) => x.p.startsWith("/firmiana-") && !files.B.has(x.p))).length === 0, [build, strays(from, build === builds.A ? "A" : "B")]);
  await three.context.close();

  // the browser has A's entry.js and nothing else of A
  now = "A";
  const context = await b.createBrowserContext(), p = await context.newPage();
  await p.goto(url + "vendor/VERSIONS.txt");
  await p.evaluate(async () => { await (await fetch("/entry.js")).text(); });
  now = "B";
  from = log.length;
  await p.goto(url, { waitUntil: "load" }).catch(() => {});
  r = await ready(p);
  check("old-entry-heals", r.ok && (await buildOf(p)) === builds.B, [await buildOf(p), r.text]);
  info.oldEntryMissed = log.slice(from).filter((x) => x.status === 404).map((x) => x.p);
  await context.close();
}

async function one(name, url) {
  const res = { browser: name, checks: {}, info: {} };
  const check = (k, ok, info) => { res.checks[k] = ok ? "ok" : "FAIL" + (info !== undefined ? ": " + JSON.stringify(info).slice(0, 900) : ""); };
  const b = await startBrowser(name, { headless: true,
    args: name === "chrome" ? ["--no-first-run", "--no-default-browser-check"] : [] });
  try {
    res.version = await b.version();
    await run(check, b, url, res.info);
  } catch (e) {
    check("exception", false, String(e.stack || e));
  } finally {
    await b.close();
  }
  return res;
}

if (builds.A === builds.B) { console.error("the two folders are the same build"); process.exit(1); }
const { s, url } = await serve();
let failed = 0;
for (const n of browsers) {
  const r = await one(n, url);
  console.log(JSON.stringify(r));
  failed += Object.values(r.checks).filter((v) => v !== "ok").length;
}
s.close();
process.exit(failed ? 1 : 0);
