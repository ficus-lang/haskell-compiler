// pg_theme_test.mjs (PG-4): the theme setting and the two-tab guard in headless Chrome and Firefox (PG-7: and WebKit, browsers.mjs), for the online page or
// (--local) `ficus playground`.
//   node pg_theme_test.mjs --url URL [--local --folder DIR] --shots DIR [--browsers chrome,firefox,webkit]
// Theme: System follows prefers-color-scheme, also while the page is open (Chrome: CDP emulation; Firefox, which has none over
// WebDriver BiDi: the page in an iframe whose color-scheme changes, online only; the local page refuses frames, so there a
// browser started dark); Light and Dark win over it and are kept after a reload; the first paint has the right theme (the
// scripts after the head's are held back, the screenshot's background is measured); the rendered text is WCAG AA in both.
// Guard: the second tab is read-only; "Edit here" moves the project over with the last typing, both ways; a closed tab's lock
// is free; a new project in the read-only tab is writable. Prints one JSON line per browser; exit 1 on a failure.
import fs from "node:fs";
import path from "node:path";
import zlib from "node:zlib";
import { startBrowser } from "./browsers.mjs";   // PG-7: chrome, firefox, webkit

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const base = opt("--url"), shots = opt("--shots"), local = a.includes("--local"), folder = opt("--folder");
const browsers = opt("--browsers", "chrome,firefox").split(",");
const exe = { chrome: "/usr/bin/google-chrome", firefox: "/usr/bin/firefox" };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
fs.mkdirSync(shots, { recursive: true });
const BG = { light: [246, 246, 244], dark: [23, 25, 27] };   // --page

async function until(page, fn, arg, ms = 30000) {
  const t = Date.now();
  for (;;) {
    const v = await page.evaluate(fn, arg).catch(() => null);
    if (v) return v;
    if (Date.now() - t > ms) throw new Error("timeout: " + fn.toString().slice(0, 120));
    await sleep(50);
  }
}
const theme = (p) => p.evaluate(() => [document.documentElement.dataset.theme, document.querySelector("#theme").value,
  getComputedStyle(document.querySelector(".cm-editor")).backgroundColor, localStorage.getItem("ficus-playground-theme")].join("|"));
const LIGHT = "rgb(255, 255, 255)", DARK = "rgb(30, 33, 36)";
const ready = (p) => until(p, () => !!(window.pg && pg.times.ready && document.querySelector(".cm-editor")), null, 120000);
// a result on show, so the screenshot has the program's output
const compiled = (p) => until(p, () => pg.results.length && (!pg.results[0].ok || pg.outputs > 0), null, 120000).catch(() => null);

// one pixel (the bottom right corner) of an 8 bit RGB or RGBA PNG: every filter needs the rows above, so the image is undone
function corner(png) {
  let at = 8, w = 0, h = 0, type = 0;
  const data = [];
  while (at < png.length) {
    const n = png.readUInt32BE(at), kind = png.toString("latin1", at + 4, at + 8), body = png.subarray(at + 8, at + 8 + n);
    if (kind === "IHDR") { w = body.readUInt32BE(0); h = body.readUInt32BE(4); type = body[9]; }
    if (kind === "IDAT") data.push(body);
    at += n + 12;
  }
  const bpp = type === 6 ? 4 : 3, raw = zlib.inflateSync(Buffer.concat(data)), stride = w * bpp;
  let prev = Buffer.alloc(stride), row;
  for (let y = 0; y < h; y++) {
    const f = raw[y * (stride + 1)];
    row = Buffer.from(raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1)));
    for (let i = 0; i < stride; i++) {
      const l = i >= bpp ? row[i - bpp] : 0, u = prev[i], ul = i >= bpp ? prev[i - bpp] : 0;
      const p = l + u - ul, pa = Math.abs(p - l), pb = Math.abs(p - u), pc = Math.abs(p - ul);
      row[i] += [0, l, u, (l + u) >> 1, pa <= pb && pa <= pc ? l : pb <= pc ? u : ul][f];
    }
    prev = row;
  }
  return [...row.subarray(stride - bpp, stride - bpp + 3)];
}

// the lowest WCAG contrast of the text on show (disabled controls, which WCAG leaves out, and the program's frame aside)
const audit = (p) => p.evaluate(() => {
  const rgb = (s) => (s.match(/[\d.]+/g) || []).map(Number);
  const lum = (c) => { const [r, g, b] = c.slice(0, 3).map((x) => x / 255).map((x) => (x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4)); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
  const bgOf = (e) => { for (; e; e = e.parentElement) { const c = rgb(getComputedStyle(e).backgroundColor); if (c.length === 3 || c[3] > 0.9) return c; } return [255, 255, 255]; };
  let worst = { r: 99 }, n = 0;
  for (const e of document.querySelectorAll("body *")) {
    if (e.closest("option, script, :disabled, .cm-announced")) continue;
    const own = [...e.childNodes].some((c) => c.nodeType === 3 && c.textContent.trim()) || e.matches("select, input[type=text], input:not([type])");
    const box = e.getBoundingClientRect(), s = getComputedStyle(e);
    if (!own || !box.width || !box.height || s.visibility === "hidden" || s.opacity === "0") continue;
    const x = lum(rgb(s.color)), y = lum(bgOf(e)), r = (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
    n++;
    if (r < worst.r) worst = { r, what: (e.id || e.className || e.tagName) + " " + e.textContent.trim().slice(0, 30), color: s.color, bg: String(bgOf(e)) };
  }
  return { n, ...worst };
});

async function one(name) {
  const res = { browser: name, checks: {}, contrast: {} };
  const check = (k, ok, info) => { res.checks[k] = ok ? "ok" : "FAIL" + (info !== undefined ? ": " + String(info).slice(0, 300) : ""); };
  const launch = (dark) => startBrowser(name, { headless: true,
    args: name === "chrome" ? ["--no-first-run", "--no-default-browser-check"] : [],
    ...(name === "firefox" ? { extraPrefsFirefox: { "ui.systemUsesDarkTheme": dark ? 1 : 0 } } : {}),
    ...(name === "webkit" ? { colorScheme: dark ? "dark" : "light" } : {}) });
  const system = async (p, v) => { await p.emulateMediaFeatures([{ name: "prefers-color-scheme", value: v }]); await sleep(300); };
  const open = async (b, scheme) => {
    const p = await b.newPage();
    await p.setViewport({ width: 1280, height: 760 });
    if (name === "chrome") await system(p, scheme);
    const log = [];
    p.on("pageerror", (e) => log.push(String(e).slice(0, 300)));
    await p.goto(base, { waitUntil: "load" });
    await ready(p).catch(async (x) => { throw new Error(x.message + " | " + log.join(" | ") + " | " + (await p.evaluate(() => location.href + " " + document.body.innerText.slice(0, 200)))); });
    return p;
  };
  let b = await launch(false);
  try {
    res.version = await b.version();
    let page = await open(b, "light");
    // PG-5: under `ficus playground` the choice is in the server's settings file, not in localStorage (the last field), and both
    // browsers' runs share that file: start from System
    const is = async (k, want, p = page) => { await sleep(150); const got = await theme(p), w = local ? want.replace(/\|(dark|light)$/, "|") : want; check(k, got === w, got); };
    if (local && (await page.evaluate(() => window.ficTheme.choice())) !== "system") {
      await page.select("#theme", "system"); await sleep(400);
      await page.reload({ waitUntil: "load" }); await ready(page);
    }
    await compiled(page);
    await is("default-system-light", `light|system|${LIGHT}|`);
    await page.screenshot({ path: path.join(shots, name + "-light.png") });

    // System follows the system, live
    if (name === "chrome") {
      await system(page, "dark"); await is("system-follows-dark", `dark|system|${DARK}|`);
      await system(page, "light"); await is("system-follows-light", `light|system|${LIGHT}|`);
    } else if (!local) {
      const h = await b.newPage();
      await h.setViewport({ width: 1280, height: 760 });
      await h.goto(new URL("entry.js", base).href);
      await h.evaluate((u) => { document.documentElement.innerHTML = `<body style="margin:0"><iframe src="${u}" style="border:0;width:1280px;height:760px;color-scheme:light"></iframe></body>`; }, base);
      let f = null;
      for (let i = 0; i < 100 && !f; i++) { await sleep(100); f = h.frames().find((x) => x !== h.mainFrame() && x.url().startsWith(base)); }
      await ready(f);
      const scheme = (v) => h.evaluate((s) => { document.querySelector("iframe").style.colorScheme = s; }, v);
      await is("system-light-in-frame", `light|system|${LIGHT}|`, f);
      await scheme("dark"); await is("system-follows-dark", `dark|system|${DARK}|`, f);
      await scheme("light"); await is("system-follows-light", `light|system|${LIGHT}|`, f);
      await h.close();
    } else {
      const d = await launch(true);
      const p = await open(d, "dark");
      await is("system-dark-at-start", `dark|system|${DARK}|`, p);
      await d.close();
    }

    // Light and Dark win over the system and stay after a reload
    await page.bringToFront();
    await page.select("#theme", "dark");
    await is("choose-dark", `dark|dark|${DARK}|dark`);
    await page.reload({ waitUntil: "load" }); await ready(page); await compiled(page);
    await is("dark-after-reload", `dark|dark|${DARK}|dark`);
    await page.screenshot({ path: path.join(shots, name + "-dark.png") });
    await page.select("#theme", "light");
    if (name === "chrome") await system(page, "dark");
    await page.reload({ waitUntil: "load" }); await ready(page);
    await is("light-after-reload-under-dark", `light|light|${LIGHT}|light`);
    await page.select("#theme", "system");
    await is("choose-system", name === "chrome" ? `dark|system|${DARK}|` : `light|system|${LIGHT}|`);
    if (name === "chrome") await system(page, "light");

    // first paint: the app's scripts held back, what is on the screen is the head's theme and the stylesheet
    const firstPaint = async (k, choice, scheme, want) => {
      if (local) { await page.bringToFront(); await page.select("#theme", choice); await sleep(500); }
      else await page.evaluate((c) => window.ficTheme.set(c), choice);
      const p = await b.newPage();
      await p.setViewport({ width: 1280, height: 760 });
      if (name === "chrome") await system(p, scheme);
      await p.setRequestInterception(true);
      const held = [];
      p.on("request", (r) => (/(codemirror|page)(-[0-9a-f]+)?\.js|glue(-[0-9a-f]+)?\.mjs/.test(r.url()) ? held.push(r) : r.continue()));
      const going = p.goto(base, { waitUntil: "load" }).catch(() => null);
      await until(p, () => !!document.querySelector(".boot") && document.styleSheets.length > 0, null);
      await sleep(500);
      const png = Buffer.from(await p.screenshot({ path: path.join(shots, name + "-" + k + ".png") }));
      const px = corner(png), got = await p.evaluate(() => [document.documentElement.dataset.theme, !!window.pg]);
      check(k, got[0] === want && got[1] === false && px.every((v, i) => Math.abs(v - BG[want][i]) <= 2), got + " " + px);
      for (const r of held) await r.continue().catch(() => {});
      await going;
      await p.close();
    };
    await firstPaint("first-paint-stored-dark", "dark", "light", "dark");
    if (name === "chrome") {
      await firstPaint("first-paint-stored-light", "light", "dark", "light");
      await firstPaint("first-paint-system-dark", "system", "dark", "dark");
    }

    // contrast of the rendered text, in both themes: output, then the error report, a dialog and the history
    await page.bringToFront();
    for (const t of ["light", "dark"]) {
      await page.select("#theme", t);
      const measure = async (what) => {
        await sleep(200);
        const w = await audit(page);
        res.contrast[t + "-" + what] = +w.r.toFixed(2);
        check("contrast-" + t + "-" + what, w.n > 10 && w.r >= 4.5, JSON.stringify(w));
      };
      if (!local) {
        await page.select("#examples", "type-error");
        await until(page, () => !!document.getElementById("problems"), null, 60000);
        await measure("errors");
        await page.screenshot({ path: path.join(shots, name + "-" + t + "-errors.png") });
      } else {
        const good = await page.evaluate(() => document.querySelector("fic-editor").text);
        await page.evaluate(() => { const v = document.querySelector("fic-editor").view; v.dispatch({ changes: { from: v.state.doc.length, insert: "\nbad : Int\nbad = \"no\" -- not an Int\n" } }); });
        await page.click("#compile");
        await until(page, () => !!document.getElementById("problems"), null, 60000);
        await measure("errors");
        await page.screenshot({ path: path.join(shots, name + "-" + t + "-errors.png") });
        await page.evaluate((s) => { const v = document.querySelector("fic-editor").view; v.dispatch({ changes: { from: 0, to: v.state.doc.length, insert: s } }); }, good);
      }
      await page.click("#history");
      await page.waitForSelector(".snap");
      await page.click(".snap");
      await page.waitForSelector("#snap-restore");
      await page.click("#add-module");
      await measure("history-dialog");
      await page.click("#history");
      await page.click(".dialog button:last-of-type");
    }
    await page.select("#theme", "system");

    // the two-tab guard. `page` holds the project; `two` is the newer tab
    await page.reload({ waitUntil: "load" }); await ready(page);
    await sleep(800);
    check("first-tab-writable", !(await page.$("#tab-banner")));
    const two = await open(b, "light");
    const banner = async (p) => (await p.bringToFront(), until(p, () => { const e = document.getElementById("tab-banner"); return e && e.innerText; }, null, 10000).catch(() => ""));
    const noBanner = (p) => until(p, () => !document.getElementById("tab-banner"), null, 10000).then(() => true, () => false);
    const text = (p) => p.evaluate(() => document.querySelector("fic-editor").text);
    const type = async (p, s) => {   // by the keyboard: a read-only editor takes nothing
      await p.bringToFront();
      await p.click(".cm-content");
      await p.keyboard.down("Control"); await p.keyboard.press("End"); await p.keyboard.up("Control");
      await p.keyboard.type(s);
    };
    const stored = (p) => p.evaluate(async () => {
      const id = document.querySelector("fic-editor").dataset.project, all = await pg.store.loadAll();
      return all.projects.find((q) => q.id === id).modules.map((m) => m.source).join("");
    });
    const onDisk = (s) => !local || fs.readFileSync(path.join(folder, "src", "Main.elm"), "utf8").includes(s);

    check("newer-tab-banner", /open in another tab/.test(await banner(two)));
    await two.screenshot({ path: path.join(shots, name + "-two-tab.png") });
    const before = await text(two);
    await type(two, "-- no");
    check("newer-tab-read-only", (await text(two)) === before && (await two.evaluate(() =>
      ["rename-project", "delete-project", "add-module", "ext"].every((i) => document.getElementById(i).disabled))));
    res.contrast.banner = +(await audit(two)).r.toFixed(2);

    // typed in the first tab, and "Edit here" at once, before the autosave
    await type(page, "-- one");
    await two.bringToFront();
    await two.click("#edit-here");
    check("edit-here-takes-over", (await noBanner(two)) && /-- one/.test(await text(two)), await text(two));
    check("older-tab-read-only", /open in another tab/.test(await banner(page)));
    const was = await text(page);
    await type(page, "-- no");
    check("older-tab-takes-nothing", (await text(page)) === was);
    await type(two, "-- two");
    await sleep(2000);
    check("new-owner-saves", /-- one-- two/.test(await stored(two)) && onDisk("-- one-- two"), await stored(two));

    // and back
    await page.bringToFront();
    await page.click("#edit-here");
    check("back-to-first", (await noBanner(page)) && /-- one-- two/.test(await text(page)), await text(page));
    check("second-read-only-again", /open in another tab/.test(await banner(two)));
    await type(page, "-- three");
    await sleep(2000);
    check("first-saves-again", /-- two-- three/.test(await stored(page)) && onDisk("-- two-- three"), await stored(page));
    check("read-only-no-disk-banner", !(await two.$("#disk-banner")));

    // a new project in the read-only tab is its own; a closed owner leaves the lock free
    if (!local) {
      await two.bringToFront();
      await two.click("#new-project");
      check("new-project-writable", await noBanner(two));
      await sleep(300);
      const id = await page.evaluate(() => document.querySelector("fic-editor").dataset.project);
      await two.select("#project", id);
      check("back-to-held-project", /open in another tab/.test(await banner(two)));
    }
    await page.close();
    await two.bringToFront();
    await two.click("#edit-here");
    check("closed-owner", (await noBanner(two)) && /-- three/.test(await text(two)), await text(two));
    await two.reload({ waitUntil: "load" }); await ready(two);
    await sleep(800);
    check("reload-keeps-the-lock", !(await two.$("#tab-banner")));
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
process.exit(all.every((r) => r.ok) ? 0 : 1);
