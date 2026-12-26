// Drives one headless Chrome over its debugging pipe (no packages needed); adapted from the website's wasm-trial/browser.js
// (at the pinned commit), without the screenshots. node browser.js OUTDIR BASE  -> OUTDIR/run.json
"use strict";
const fs = require("fs");
const { spawn } = require("child_process");
const [out, base] = process.argv.slice(2);
const routes = ["/", "/why/compatible", "/why/pure", "/why/fast", "/tutorial", "/install", "/examples",
  "/examples/bounce", "/docs", "/faq", "/history", "/community", "/developer",
  "/faq#why-the-name-firmiana", "/examples/bounce.html", "/guide", "/guide/00-compatibility", "/guide/01-quickstart",
  "/guide/02-attached-functions", "/guide/03-vector", "/guide/04-differences-from-elm",
  "/guide/05-running-and-performance", "/guide/06-command-line-programs", "/guide/07-calling-c"];
// The ball moves with the clock, so its own page gets a clock that moves only when stepped.
const manualClock = `{ let queue = [], t = 1000; performance.now = Date.now = () => t;
  window.requestAnimationFrame = (f) => queue.push(f);
  window.step = () => { t += 16; const q = queue; queue = []; q.forEach((f) => f(t)); }; }`;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

const profile = fs.mkdtempSync(`${out}/profile-`);
const chrome = spawn("google-chrome", ["--headless=new", "--remote-debugging-pipe", "--no-first-run",
  "--hide-scrollbars", "--force-device-scale-factor=1", `--user-data-dir=${profile}`, "about:blank"],
  { stdio: ["ignore", "ignore", "ignore", "pipe", "pipe"] });
let nextId = 0, buffer = "", errors = [];
const waiting = new Map();
chrome.stdio[4].setEncoding("utf8");
chrome.stdio[4].on("data", (chunk) => {
  const parts = (buffer + chunk).split("\0");
  buffer = parts.pop();
  for (const part of parts) {
    const m = JSON.parse(part);
    if (m.id) {
      const w = waiting.get(m.id);
      waiting.delete(m.id);
      m.error ? w.reject(new Error(m.error.message)) : w.resolve(m.result);
    } else if (m.method === "Runtime.exceptionThrown") {
      const d = m.params.exceptionDetails;
      errors.push((d.exception && d.exception.description) || d.text);
    } else if (m.method === "Runtime.consoleAPICalled" && m.params.type === "error") {
      errors.push(m.params.args.map((a) => a.value ?? a.description).join(" "));
    } else if (m.method === "Log.entryAdded" && m.params.entry.level === "error") {
      errors.push(m.params.entry.text + " " + (m.params.entry.url || ""));
    }
  }
});
const send = (method, params = {}, sessionId) => new Promise((resolve, reject) => {
  waiting.set(++nextId, { resolve, reject });
  chrome.stdio[3].write(JSON.stringify({ id: nextId, method, params, sessionId }) + "\0");
});

async function open(url, frames = 0) {
  const { targetId } = await send("Target.createTarget", { url: "about:blank" });
  const { sessionId } = await send("Target.attachToTarget", { targetId, flatten: true });
  const cdp = (m, p) => send(m, p, sessionId);
  const js = async (expression) => {
    const r = await cdp("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true });
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception.description);
    return r.result.value;
  };
  await cdp("Runtime.enable");
  await cdp("Log.enable");
  await cdp("Page.enable");
  await cdp("Emulation.setDeviceMetricsOverride", { width: 1200, height: 900, deviceScaleFactor: 1, mobile: false });
  if (frames) await cdp("Page.addScriptToEvaluateOnNewDocument", { source: manualClock });
  await cdp("Page.navigate", { url });
  // Settled: the program has drawn and the images are loaded (at most 20 s), then a pause.
  for (let i = 0; i < 200; i++) {
    await sleep(100);
    if (await js(`document.readyState === "complete" && document.body.querySelector("main, svg") !== null
        && [...document.images].every((i) => i.complete)`)) break;
  }
  await sleep(1500);
  for (let i = 0; i < frames; i++) { await js(`step()`); await sleep(20); }
  const clickOn = async (expression) => {
    const [x, y] = await js(`(() => { const e = ${expression}; e.scrollIntoView({ block: "center" });
        const r = e.getBoundingClientRect(); return [r.x + r.width / 2, r.y + r.height / 2]; })()`);
    await sleep(300);
    for (const type of ["mousePressed", "mouseReleased"])
      await cdp("Input.dispatchMouseEvent", { type, x, y, button: "left", clickCount: 1 });
    await sleep(500);
  };
  return { js, clickOn, close: () => send("Target.closeTarget", { targetId }) };
}

// The three checks by real mouse events.
async function interactions() {
  const result = {};
  let page = await open(base + "/");
  await page.js(`window.marker = 1`);
  await page.clickOn(`[...document.querySelectorAll("nav a")].find((a) => a.textContent === "FAQ")`);
  result.menu = await page.js(`[location.pathname, document.title, document.querySelector("nav a.current")?.textContent,
      window.marker === 1 ? "no reload" : "reloaded"].join(" | ")`);
  await page.close();

  page = await open(base + "/why/compatible");
  result.counter = await page.js(`document.querySelectorAll("main button").length`) + " buttons on the page";
  if (!result.counter.startsWith("0")) {
    const counter = `document.querySelector("main button").parentElement.innerText.replace(/\\s+/g, " ")`;
    const named = (t) => `[...document.querySelectorAll("main button")].find((b) => b.textContent === "${t}")`;
    const seen = [await page.js(counter)];
    for (const t of ["+", "+", "-"]) { await page.clickOn(named(t)); seen.push(await page.js(counter)); }
    result.counter = seen.join(" -> ");
  }
  await page.close();

  page = await open(base + "/examples/bounce");
  const fill = `[...document.querySelector("iframe").contentDocument.querySelectorAll("[fill]")]
      .map((e) => e.getAttribute("fill")).filter((f) => f !== "none").join(" ")`;
  await page.js(`document.querySelector("iframe").scrollIntoView({ block: "center" })`);
  await sleep(1500);
  const before = await page.js(fill);
  await page.clickOn(`document.querySelector("iframe")`);
  result.bounce = before + " -> " + await page.js(fill);
  await page.close();
  return result;
}

(async () => {
  const run = { routes: [] };
  for (const route of routes) {
    errors = [];
    const page = await open(base + route, route === "/examples/bounce.html" ? 60 : 0);
    const text = await page.js(`document.title + "\\n" + document.body.innerText`) + "\n";
    run.routes.push({ route, text, errors });
    await page.close();
  }
  errors = [];
  run.interactions = await interactions();
  run.interactionErrors = errors;
  fs.writeFileSync(`${out}/run.json`, JSON.stringify(run, null, 1));
  chrome.kill();
  process.exit(0);
})().catch((e) => { console.log("FAIL browser: " + e.message); chrome.kill(); process.exit(1); });
