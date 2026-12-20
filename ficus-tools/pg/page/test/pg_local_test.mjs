// pg_local_test.mjs (PG-3): the page of `ficus playground` in headless Chrome and Firefox (PG-7: and WebKit, browsers.mjs), against the real server and folder.
//   node pg_local_test.mjs --ficus BIN --work DIR [--browsers chrome,firefox] [--shots DIR]
// Starts `BIN playground DIR/pg-BROWSER --no-browser` per browser (FICUS_HOME and the network as the caller's environment says) and
// checks: the folder's Main.elm is in the editor and compiles on this computer; an edit reaches the disk about 1 s later (and a
// snapshot); a module added in the page is a file, a module deleted is gone; a file changed by another program brings the banner,
// and its text is not overwritten by the next edit; Load from disk puts the disk's text in the editor; Keep the page's writes the
// page's text after it; a reload shows the folder; the bad token gives 403; PG-3b: text typed less than 1 s before the tab is
// closed is on disk (the closing save, fetch keepalive), and in the editor when the page is opened again. Prints one JSON line per
// browser; exit 1 on a failure.
import fs from "node:fs";
import path from "node:path";
import { spawn } from "node:child_process";
import puppeteer from "puppeteer-core";

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const ficus = opt("--ficus"), work = opt("--work"), shots = opt("--shots", null);
const browsers = opt("--browsers", "chrome,firefox").split(",");
const exe = { chrome: "/usr/bin/google-chrome", firefox: "/usr/bin/firefox" };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
if (shots) fs.mkdirSync(shots, { recursive: true });

async function until(page, fn, arg, ms = 60000) {
  const t = Date.now();
  for (;;) {
    const v = await page.evaluate(fn, arg).catch(() => null);
    if (v) return v;
    if (Date.now() - t > ms) throw new Error("timeout: " + fn.toString().slice(0, 120));
    await sleep(50);
  }
}
async function untilNode(fn, ms = 15000) {
  const t = Date.now();
  for (;;) {
    const v = fn();
    if (v) return v;
    if (Date.now() - t > ms) return v;
    await sleep(100);
  }
}
const read = (f) => { try { return fs.readFileSync(f, "utf8"); } catch (e) { return null; } };

function startServer(folder) {
  return new Promise((resolve, reject) => {
    const p = spawn(ficus, ["playground", folder, "--no-browser"], { stdio: ["ignore", "pipe", "pipe"] });
    let text = "";
    p.stdout.on("data", (d) => {
      text += d;
      const m = /http:\/\/127\.0\.0\.1:(\d+)\/([0-9a-f]+)\//.exec(text);
      if (m) resolve({ p, url: m[0], port: +m[1], token: m[2] });
    });
    p.on("exit", (c) => reject(new Error("the server ended (" + c + "): " + text)));
    setTimeout(() => reject(new Error("no URL: " + text)), 60000);
  });
}

const editorText = (page) => page.evaluate(() => document.querySelector("fic-editor").text);
const setEditor = (page, text) => page.evaluate((t) => {
  const v = document.querySelector("fic-editor").view;
  v.dispatch({ changes: { from: 0, to: v.state.doc.length, insert: t } });
}, text);

async function one(name) {
  const res = { browser: name, checks: {} };
  const check = (k, ok, info) => { res.checks[k] = ok ? "ok" : "FAIL" + (info !== undefined ? ": " + String(info).slice(0, 300) : ""); };
  const folder = path.join(work, "pg-" + name), src = path.join(folder, "src");
  const srv = await startServer(folder);
  const b = await puppeteer.launch({ browser: name, executablePath: exe[name], headless: true,
    args: name === "chrome" ? ["--no-first-run", "--no-default-browser-check"] : [] });
  try {
    res.version = await b.version();
    const page = await b.newPage();
    await page.setViewport({ width: 1280, height: 760 });
    const bad = await page.goto("http://127.0.0.1:" + srv.port + "/" + "0".repeat(32) + "/", { waitUntil: "load" });
    check("wrong-token-403", bad.status() === 403, bad.status());
    await page.goto(srv.url, { waitUntil: "load" });
    await until(page, () => window.pg && pg.times.ready, null, 120000);
    const main0 = read(path.join(src, "Main.elm"));
    check("folder-in-editor", (await editorText(page)) === main0);
    const backends = await page.evaluate(() => [...document.querySelectorAll("#backend option")].map((o) => o.value).join(","));
    check("backend-local-only", backends === "local", backends);
    const first = await until(page, () => window.pg && pg.results.length && pg.results[0], null, 120000);
    await until(page, () => window.pg && pg.output.includes("0"), null, 20000).catch(() => null);
    check("compile-on-this-computer", first.ok && (await page.evaluate(() => pg.output)).includes("0"), first.text);

    // an edit reaches the disk about 1 s later
    const edited = main0.replace('text "+"', 'text "add one"');
    await setEditor(page, edited);
    const t0 = Date.now();
    const onDisk = await untilNode(() => read(path.join(src, "Main.elm")) === edited, 10000);
    res.save_ms = Date.now() - t0;
    check("edit-saved-to-disk", onDisk && res.save_ms < 5000, res.save_ms);
    check("edit-snapshot", fs.existsSync(path.join(folder, ".playground-history", "Main.elm")));

    // a module added in the page, then deleted
    await page.click("#add-module");
    await page.waitForSelector("#new-module");
    await page.type("#new-module", "Util.elm");
    await page.click("#add-module-ok");
    const added = await untilNode(() => fs.existsSync(path.join(src, "Util.elm")), 10000);
    check("new-module-on-disk", added, fs.readdirSync(src));
    await page.waitForSelector('.tab-x[data-path="Util.elm"]', { timeout: 10000 });
    await page.click('.tab-x[data-path="Util.elm"]');
    await page.waitForSelector("#confirm-yes");
    await page.click("#confirm-yes");
    const gone = await untilNode(() => !fs.existsSync(path.join(src, "Util.elm")), 10000);
    check("deleted-module-off-disk", gone, fs.readdirSync(src));

    // a change by another program: the banner, and no overwrite
    await sleep(300);
    const outside = edited + "\n-- changed by another program\n";
    fs.writeFileSync(path.join(src, "Main.elm"), outside);
    const banner = await until(page, () => { const e = document.getElementById("disk-banner"); return e && e.innerText; }, null, 10000).catch((x) => String(x));
    check("outside-change-banner", /Main\.elm/.test(banner), banner);
    await setEditor(page, edited + "\n-- typed in the page\n");
    await sleep(2500);
    check("outside-change-kept", read(path.join(src, "Main.elm")) === outside, read(path.join(src, "Main.elm")));
    if (shots) await page.screenshot({ path: path.join(shots, name + "-banner.png") });
    await page.click("#disk-reload");
    await until(page, (t) => document.querySelector("fic-editor").text === t, outside, 10000).catch(() => null);
    check("load-from-disk", (await editorText(page)) === outside && !(await page.$("#disk-banner")));

    // another outside change, and Keep the page's
    await sleep(300);
    fs.writeFileSync(path.join(src, "Main.elm"), outside + "-- second outside change\n");
    await until(page, () => document.getElementById("disk-banner"), null, 10000).catch(() => null);
    await page.click("#disk-keep");
    const kept = await untilNode(() => read(path.join(src, "Main.elm")) === outside, 10000);
    check("keep-the-page", kept && !(await page.$("#disk-banner")), read(path.join(src, "Main.elm")));

    // a file made by another program, then a reload of the page
    fs.writeFileSync(path.join(src, "Extra.elm"), "module Extra exposing (x)\n\nx = 1\n");
    await until(page, () => document.getElementById("disk-banner"), null, 10000).catch(() => null);
    await page.reload({ waitUntil: "load" });
    await until(page, () => window.pg && pg.times.ready, null, 120000);
    const tabs = await page.evaluate(() => [...document.querySelectorAll(".tab:not(.tab-file) .tab-name")].map((t) => t.dataset.path).join(","));
    check("reload-shows-folder", tabs === "Extra.elm,Main.elm" && (await editorText(page)) === outside, tabs);
    check("extra-file-kept", read(path.join(src, "Extra.elm")) !== null);
    res.disk_log = await page.evaluate(() => pg.disk.log.slice(-6));

    // PG-3b: type, close the tab within 1 s (before the autosave), open the page again: the text is there
    // (the tab is in front: headless Firefox closing a background tab over WebDriver BiDi delivers no pagehide to the page)
    const last = outside + "-- typed just before closing\n";
    await page.bringToFront();
    await setEditor(page, last);
    const t1 = Date.now();
    await sleep(250);
    await page.close({ runBeforeUnload: true });
    res.close_ms = Date.now() - t1;
    const closed = await untilNode(() => read(path.join(src, "Main.elm")) === last, 5000);
    check("closing-tab-saved", closed && res.close_ms < 1000, res.close_ms + " ms; " + read(path.join(src, "Main.elm")));
    const again = await b.newPage();
    await again.setViewport({ width: 1280, height: 760 });
    await again.goto(srv.url, { waitUntil: "load" });
    await until(again, () => window.pg && pg.times.ready, null, 120000);
    await until(again, (t) => document.querySelector("fic-editor").text === t, last, 10000).catch(() => null);
    check("closing-tab-reopened", (await editorText(again)) === last && !(await again.$("#disk-banner")));
  } catch (x) {
    check("run", false, x && x.stack);
  } finally {
    await b.close();
    srv.p.kill();
  }
  res.ok = Object.values(res.checks).every((v) => v === "ok");
  return res;
}

const all = [];
for (const name of browsers) { const r = await one(name); console.log(JSON.stringify(r)); all.push(r); }
process.exit(all.every((r) => r.ok) ? 0 : 1);
