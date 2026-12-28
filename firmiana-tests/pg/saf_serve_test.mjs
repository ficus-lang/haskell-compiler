// saf_serve_test.mjs (TOOL-POSTRENAME): the steps of the Safari kit's CHECKLIST.md in Playwright's WebKit, on Linux, against the
// kit's own serve.rb (as SAF-1 did by hand). Start `ruby KIT/serve/serve.rb KIT/dist PORT > SERVELOG` first.
//   node saf_serve_test.mjs --kit KIT --url http://127.0.0.1:PORT/ --log SERVELOG
// Prints one JSON line (as the page tests do) and exits 1 when a step failed.
import fs from "node:fs";
import { startBrowser } from "../../firmiana-tools/pg/page/test/browsers.mjs";

const opt = (n) => process.argv[process.argv.indexOf(n) + 1];
const kit = opt("--kit"), url = opt("--url"), serveLog = opt("--log");
const prog = (n) => fs.readFileSync(`${kit}/programs/${n}`, "utf8");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const res = { browser: "webkit", checks: {}, info: {} };
const check = (k, ok, info) => { res.checks[k] = ok ? "ok" : "FAIL" + (info !== undefined ? ": " + JSON.stringify(info).slice(0, 600) : ""); };

const b = await startBrowser("webkit", {});
const ev = (p, f, a) => p.evaluate(f, a);
async function until(p, f, a, ms = 60000) {
  for (const t = Date.now(); ;) {
    const v = await ev(p, f, a).catch(() => null);
    if (v) return v;
    if (Date.now() - t > ms) return null;
    await sleep(100);
  }
}
async function open(u) {
  const p = await b.newPage();
  await p.setViewport({ width: 1280, height: 760 });
  await p.goto(u, { waitUntil: "load" });
  await until(p, () => window.pg && pg.results.length);
  return p;
}
const set = (p, t) => ev(p, (t) => { const v = document.querySelector("fmn-editor").view; v.dispatch({ changes: { from: 0, to: v.state.doc.length, insert: t } }); }, t);
async function compile(p, want) {
  await sleep(300);
  const n = await ev(p, () => pg.results.length);
  await p.click("#compile");
  await until(p, (n) => pg.results.length > n, n);
  const r = await ev(p, () => pg.results.at(-1));
  if (want) await until(p, (w) => pg.output.includes(w), want, 8000);
  return [r.ok, r.ok ? await ev(p, () => pg.output) : r.text];
}
const shows = (r, want) => r[0] === true && String(r[1]).includes(want);
async function add(p, name) {
  await p.click("#packages");
  await p.waitForSelector("#pkg-count, #pkg-results");
  await p.$eval("#pkg-search", (e) => { e.value = ""; e.dispatchEvent(new Event("input", { bubbles: true })); });
  await p.type("#pkg-search", name.split("/")[1]);
  await sleep(300);
  await p.click(`#pkg-results li[data-name="${name}"] .pkg-add`);
  await sleep(200);
  await until(p, () => !document.getElementById("pkg-busy") && document.getElementById("pkg-message"));
  const s = await ev(p, () => document.getElementById("pkg-message").innerText);
  await p.click("#packages-close");
  return s;
}

try {
  let p = await open(url);
  const first0 = await ev(p, () => [pg.results[0].ok, pg.ready.decoder, pg.output]);
  res.info.decoder = first0[1];
  check("1-2 counter", first0[0] === true && ["native", "bundled"].includes(first0[1]) && String(first0[2]).includes("0"), first0);
  await set(p, prog("hello.elm"));
  let r = await compile(p, "Safari"); check("3 hello", shows(r, "Hello, Safari"), r);
  await p.close(); p = await open(url + "?pgtest-decoder=bundled");
  r = await ev(p, () => pg.ready.decoder); check("4 bundled decoder", r === "bundled", r);
  await set(p, prog("hello.elm"));
  r = await compile(p, "Safari"); check("5 hello, bundled", shows(r, "Hello, Safari"), r);
  await p.close(); p = await open(url);
  r = await add(p, "elm/http"); check("6 add elm/http", r.includes("Added elm/http"), r);
  await set(p, prog("http.elm"));
  r = await compile(p, "http-works"); check("7 http", r[0] === true, r); res.info.http = String(r[1]).slice(0, 60);
  for (const n of ["ianmackenzie/elm-geometry", "ianmackenzie/elm-units"]) { r = await add(p, n); check("8 add " + n, r.includes("Added " + n), r); }
  await set(p, prog("geometry.elm"));
  r = await compile(p, "distance 5"); check("9 geometry", shows(r, "distance 5"), r);
  const first = await p.$eval("#project", (e) => e.value);
  await p.select("#examples", "vector"); await sleep(800);
  r = await compile(p, "vector:"); check("10 vector.fmn", shows(r, "vector: 1, 2, 3, 250"), r);
  r = await add(p, "elm/random"); check("11 add elm/random", r.includes("Added elm/random"), r);
  r = await compile(p, "vector:"); check("11 vector again", shows(r, "vector: 1, 2, 3, 250"), r);
  const colours = {};
  for (const t of ["light", "dark", "system"]) { await p.select("#theme", t); await sleep(300); colours[t] = await ev(p, () => getComputedStyle(document.body).backgroundColor); }
  check("12 themes", colours.light !== colours.dark, colours);
  await p.select("#project", first); await sleep(5000);
  const mark = fs.statSync(serveLog).size;
  await p.reload({ waitUntil: "load" });
  await until(p, () => window.pg && pg.results.length);
  await until(p, () => pg.output.includes("distance 5"), null, 8000);
  r = await ev(p, () => [pg.results[0].ok, pg.output]); check("15 reload", shows(r, "distance 5"), r);
  const after = fs.readFileSync(serveLog).subarray(mark).toString();
  check("15 no package fetch", !after.includes("bundle/pkg/"), after.slice(0, 300));
  await p.click("#new-project"); await sleep(1000);
  await set(p, prog("hello.elm")); await sleep(40000);
  await set(p, prog("hello.elm").replace("Safari", "again")); await sleep(5000);
  await p.click("#history"); await p.waitForSelector(".snap");
  const ats = await ev(p, () => [...document.querySelectorAll(".snap")].map((e) => e.dataset.at));
  check("16 snapshots", ats.length >= 2, ats.length);
  let found = false;
  for (const at of ats) {
    await p.click(`.snap[data-at="${at}"]`); await sleep(400);
    if (await ev(p, () => (document.querySelector(".snap-preview")?.innerText || "").includes("Hello, Safari"))) { found = true; break; }
  }
  if (found) await p.click("#snap-restore");
  await sleep(1500);
  if (!(await p.$("#history-panel"))) await p.click("#history");
  await sleep(500);
  r = await ev(p, () => [document.querySelector("fmn-editor").text.includes("Hello, Safari"), document.querySelector(".snaps")?.innerText.includes("before restore")]);
  check("17 restore", found && r[0] && r[1], [found, r]);
  await p.reload({ waitUntil: "load" }); await until(p, () => window.pg && pg.results.length);
  r = await ev(p, () => document.querySelector("fmn-editor").text.includes("Hello, Safari")); check("18 reload keeps text", r, r);
  const q = await open(url); await sleep(1000);
  const banner = (x) => ev(x, () => !!document.getElementById("edit-here"));
  r = [await banner(p), await banner(q)]; check("19 second tab read-only", !r[0] && r[1], r);
  await q.click("#edit-here"); await sleep(1000);
  r = [await banner(p), await banner(q)]; check("20 edit here", r[0] && !r[1], r);
  await q.close(); await sleep(1500);
  res.info.bannerAfterClose = await banner(p);
} catch (e) {
  check("no exception", false, String(e && e.message || e));
}
await b.close();
console.log(JSON.stringify(res));
process.exit(Object.values(res.checks).every((v) => v === "ok") ? 0 : 1);
