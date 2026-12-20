// pg_page_test.mjs (PG-2): the playground in headless Chrome and Firefox (PG-7: and WebKit, browsers.mjs) (the system browsers, driven by puppeteer-core:
// CDP for Chrome, WebDriver BiDi for Firefox). Needs the page served (../../web/pg_serve.py DIST RESULT PORT); at the end it
// POSTs the summary to /result, which stops that server.
//   node pg_page_test.mjs --url http://127.0.0.1:PORT/ --shots DIR [--browsers chrome,firefox,webkit] [--warm 5]
// Per browser: load (first load = navigation start to compiler ready), the first compile (counter); each example picked from
// the menu (output text in the frame, or the error report); a click on the error (the editor selects line 22); an edit and
// Ctrl+Enter in the editor (output changes); --warm compiles by Ctrl+Enter (median); a click on the program's button inside the
// frame; a share link opened in a new tab (same source, same extension, same output); the local backend (a stub: the page says
// there is no server) and back to the worker. Screenshots to DIR/BROWSER-NAME.png.
// PG-3: --local, against `ficus playground` (URL its address): the compiler is that server, so the WASM times and the switch of
// backends are left out (the only backend is checked instead).
// Prints one JSON line per browser and exits 1 when a check failed.
import fs from "node:fs";
import path from "node:path";
import { startBrowser } from "./browsers.mjs";   // PG-7: chrome, firefox, webkit

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const base = opt("--url"), shots = opt("--shots"), warmN = +opt("--warm", 5);
const browsers = opt("--browsers", "chrome,firefox").split(",");
const local = a.includes("--local");
const exe = { chrome: "/usr/bin/google-chrome", firefox: "/usr/bin/firefox" };
const examples = JSON.parse(fs.readFileSync(new URL("../examples/index.json", import.meta.url)));
const sourceOf = (e) => fs.readFileSync(new URL("../examples/" + e.file, import.meta.url), "utf8");
fs.mkdirSync(shots, { recursive: true });

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
async function until(page, fn, arg, ms = 120000) {
  const t = Date.now();
  for (;;) {
    const v = await page.evaluate(fn, arg).catch(() => null);
    if (v) return v;
    if (Date.now() - t > ms) throw new Error("timeout: " + fn.toString().slice(0, 120));
    await sleep(50);
  }
}
const nResults = (page) => page.evaluate(() => (window.pg ? pg.results.length : 0));
// waits for result number n+1 and, when it compiled, for the frame's text to contain `expect`
async function waitResult(page, n, expect) {
  const r = await until(page, (k) => window.pg && pg.results.length > k && pg.results[k], n);
  if (r.ok && expect !== undefined) await until(page, (s) => window.pg && pg.output.includes(s), expect, 20000).catch(() => null);
  return { ...r, output: await page.evaluate(() => pg.output) };
}
const editorText = (page) => page.evaluate(() => document.querySelector("fic-editor").text);

async function one(name) {
  const res = { browser: name, checks: {}, times: {} };
  const check = (k, ok, info) => { res.checks[k] = ok ? "ok" : "FAIL" + (info ? ": " + String(info).slice(0, 300) : ""); };
  const b = await startBrowser(name, { headless: true,
    args: name === "chrome" ? ["--no-first-run", "--no-default-browser-check"] : [] });
  try {
    res.version = await b.version();
    const page = await b.newPage();
    await page.setViewport({ width: 1280, height: 760 });
    await page.goto(base, { waitUntil: "load" });
    await until(page, () => window.pg && pg.times.ready, null, 300000);
    const t = await page.evaluate(() => ({ ready: pg.times.ready, readyMs: pg.times.readyMs, fetchMs: pg.ready.fetchMs, unpackMs: pg.ready.unpackMs }));
    res.times.first_load_ms = Math.round(t.ready);
    res.times.wasm_fetch_compile_ms = Math.round(t.fetchMs);
    res.times.unpack_ms = Math.round(t.unpackMs);
    const first = await waitResult(page, 0, examples[0].expect);
    res.times.first_compile_ms = Math.round(first.ms);
    check("first-compile", first.ok && first.output.includes(examples[0].expect), first.output);
    await page.screenshot({ path: path.join(shots, name + "-counter.png") });

    // each example from the menu
    for (const e of examples) {
      const n = await nResults(page);
      await page.select("#examples", e.id);
      const r = await waitResult(page, n, e.expect);
      res.times["example_" + e.id + "_ms"] = Math.round(r.ms);
      if (e.id === "type-error") {
        const txt = await until(page, () => { const p = document.getElementById("problems"); return p && p.innerText; }, null, 10000);
        check("example-" + e.id, !r.ok && txt.includes(e.expect), txt);
        await page.click(".problem.goto");
        const sel = await until(page, () => {
          const v = document.querySelector("fic-editor").view, s = v.state.selection.main;
          return v.hasFocus && s.from !== s.to && { line: v.state.doc.lineAt(s.from).number, text: v.state.sliceDoc(s.from, s.to) };
        }, null, 5000).catch((x) => ({ error: String(x) }));
        check("error-click", sel.line === 22 && sel.text === "model", JSON.stringify(sel));
        await page.screenshot({ path: path.join(shots, name + "-error.png") });
      } else {
        check("example-" + e.id, r.ok && r.output.includes(e.expect), r.text || r.output);
        if (e.id === "vector") await page.screenshot({ path: path.join(shots, name + "-vector.png") });
      }
      check("example-" + e.id + "-source", (await editorText(page)) === sourceOf(e));
    }

    // an edit in the editor and Ctrl+Enter (focus in the editor: CodeMirror's keymap)
    {
      const n = await nResults(page);
      await page.select("#examples", "counter");
      await waitResult(page, n, "0");
      await page.click(".cm-content");
      await page.evaluate(() => {
        const v = document.querySelector("fic-editor").view, s = v.state.doc.toString(), i = s.indexOf('text "+"');
        v.dispatch({ changes: { from: i, to: i + 'text "+"'.length, insert: 'text "add one"' } });
      });
      const m = await nResults(page);
      await page.keyboard.down("Control"); await page.keyboard.press("Enter"); await page.keyboard.up("Control");
      const r = await waitResult(page, m, "add one");
      check("edit-ctrl-enter", r.ok && r.output.includes("add one"), r.output);
      const warm = [];
      for (let i = 0; i < warmN; i++) {
        const k = await nResults(page);
        await page.keyboard.down("Control"); await page.keyboard.press("Enter"); await page.keyboard.up("Control");
        warm.push((await waitResult(page, k, "add one")).ms);
      }
      warm.sort((x, y) => x - y);
      res.times.warm_compile_ms = warm.map(Math.round);
      res.times.warm_median_ms = Math.round(warm[Math.floor(warm.length / 2)]);
    }

    // a click on the program's "add one" button inside the sandboxed frame
    try {
      const f = page.frames().find((fr) => fr !== page.mainFrame());
      const btns = await f.$$("button");
      await btns[1].click();
      const out = await until(page, () => window.pg && /\b1\b/.test(pg.output) && pg.output, null, 5000);
      check("frame-click", true, out);
    } catch (x) { check("frame-click", false, x && x.message); }

    // share: the vector example, link opened in a new tab
    {
      const n = await nResults(page);
      await page.select("#examples", "vector");
      await waitResult(page, n, "vector:");
      await page.click("#share");
      const url = await until(page, () => { const i = document.getElementById("share-url"); return i && i.value; }, null, 5000);
      res.share_url_chars = url.length;
      const p2 = await b.newPage();
      await p2.setViewport({ width: 1280, height: 760 });
      await p2.goto(url, { waitUntil: "load" });
      await until(p2, () => window.pg && pg.times.ready, null, 300000);
      const r = await waitResult(p2, 0, "vector:");
      const same = (await editorText(p2)) === sourceOf(examples.find((e) => e.id === "vector"));
      const ext = await p2.evaluate(() => document.getElementById("ext").value);
      check("share-round-trip", same && ext === "fic" && r.ok && r.output.includes("vector: 1, 2, 3, 250"), JSON.stringify({ same, ext, ok: r.ok }));
      await p2.close();
    }
    if (local) {
      const bs = await page.evaluate(() => [...document.querySelectorAll("#backend option")].map((o) => o.value).join(","));
      check("local-backend-only", bs === "local", bs);
    } else
    // the second backend: the local server is a stub (PG-3), so the page says so; then back to the worker, which compiles again
    {
      await page.select("#backend", "local");
      const st = await until(page, () => /did not load/.test(document.getElementById("status").innerText) && document.getElementById("status").innerText, null, 10000)
        .catch((x) => String(x));
      check("local-backend-stub", /no local compiler server/.test(st), st);
      const n = await nResults(page);
      await page.select("#backend", "worker");
      const r = await waitResult(page, n, "vector:");
      check("back-to-worker", r.ok && r.output.includes("vector:"), r.text || r.output);
    }
  } catch (x) {
    check("run", false, x && x.stack);
  } finally {
    await b.close();
  }
  res.ok = Object.values(res.checks).every((v) => v === "ok");
  return res;
}

const all = [];
for (const name of browsers) { const r = await one(name); console.log(JSON.stringify(r)); all.push(r); }
await fetch(new URL("/result", base), { method: "POST", body: JSON.stringify(all) }).catch(() => {});
process.exit(all.every((r) => r.ok) ? 0 : 1);
