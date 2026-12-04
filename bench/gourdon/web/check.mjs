// Drive the counter page in headless Chrome and check its answers, progress and Cancel.
//
//     node --experimental-websocket web/check.mjs PATH/index.html [LIMIT=ANSWER ...]
//
// The page is the one `ficus make src/CountPage.fic` writes (WebAssembly inside, so it loads from a
// file). For each limit: the time the page reports, the number of progress texts seen, and the
// longest time the page's thread was busy, which must stay under 100 ms (GAPS=1 lists the long
// ones). Cancel, tried at several points of a count of 10^17, must answer within 200 ms.
// Needs Node 21 or later and Google Chrome (or CHROME).
// Copyright (c) 2026 W. Gordon Goodsman (GordonBGood). MIT licence, see bench/gourdon/LICENSE.

import { spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

const [page, ...cases] = process.argv.slice(2);
const profile = fs.mkdtempSync(path.join(os.tmpdir(), "gourdon-chrome-"));
const chrome = spawn(process.env.CHROME || "google-chrome",
  ["--headless=new", "--remote-debugging-port=0", "--user-data-dir=" + profile,
    "--no-first-run", "--window-size=900,600", "about:blank"],
  { stdio: ["ignore", "ignore", "pipe"] });

const endpoint = await new Promise((resolve, reject) => {
  let text = "";
  chrome.stderr.on("data", (chunk) => {
    text += chunk;
    const found = text.match(/DevTools listening on (ws:\S+)/);
    if (found) resolve(found[1]);
  });
  chrome.on("exit", () => reject(new Error("chrome ended: " + text)));
});

const socket = new WebSocket(endpoint);
await new Promise((resolve) => socket.addEventListener("open", resolve));
let lastId = 0;
const waiting = new Map();
const errors = [];
socket.addEventListener("message", (event) => {
  const message = JSON.parse(event.data);
  if (message.method === "Runtime.exceptionThrown") errors.push(JSON.stringify(message.params));
  if (message.method === "Runtime.consoleAPICalled" && message.params.type === "error")
    errors.push(JSON.stringify(message.params.args));
  waiting.get(message.id)?.(message);
});
const send = (method, params = {}, sessionId) => new Promise((resolve) => {
  const id = ++lastId;
  waiting.set(id, resolve);
  socket.send(JSON.stringify({ id, method, params, sessionId }));
});

const target = await send("Target.createTarget", { url: "about:blank" });
const attached = await send("Target.attachToTarget",
  { targetId: target.result.targetId, flatten: true });
const session = attached.result.sessionId;
await send("Runtime.enable", {}, session);
await send("Page.enable", {}, session);
await send("Page.navigate", { url: pathToFileURL(path.resolve(page)).href }, session);

const evaluate = async (expression) => {
  const reply = await send("Runtime.evaluate",
    { expression, awaitPromise: true, returnByValue: true }, session);
  if (reply.result.exceptionDetails) throw new Error(JSON.stringify(reply.result.exceptionDetails));
  return reply.result.result.value;
};
const pause = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));
const output = () => evaluate(`document.getElementById("output")?.textContent`);
// the first text that passes `test` among those the page has shown since the last `enter`
const until = async (test, seconds) => {
  for (const end = Date.now() + 1000 * seconds; Date.now() < end; await pause(20)) {
    const texts = await evaluate(
      `window.texts ?? [document.getElementById("output")?.textContent]`);
    const text = texts.find((one) => one && test(one));
    if (text) return text;
  }
  throw new Error("timed out at: " + await output());
};

await until((text) => text.startsWith("Waiting"), 30);

// type a limit and submit the form, as Enter in the box does
const enter = (limit) => evaluate(`(async () => {
  const box = document.getElementById("limit");
  box.value = ${JSON.stringify(limit)};
  box.dispatchEvent(new Event("input", { bubbles: true }));
  await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
  const shown = document.getElementById("output");
  window.texts = [];
  window.observer?.disconnect();
  window.observer = new MutationObserver(() => window.texts.push(shown.textContent));
  window.observer.observe(shown, { subtree: true, childList: true, characterData: true });
  window.longest = 0;
  window.where = "";
  window.gaps = [];
  let previous = performance.now();
  clearInterval(window.watch);
  window.watch = setInterval(() => {
    const now = performance.now();
    const text = shown.textContent;
    if (now - previous > window.longest) {
      window.longest = now - previous;
      window.where = text;
    }
    if (now - previous > 90) window.gaps.push(Math.round(now - previous) + " " + text);
    previous = now;
  }, 10);
  box.form.requestSubmit();
})()`);

let failed = 0;
const check = (name, good, detail) => {
  if (!good) failed++;
  console.log((good ? "ok   " : "FAIL ") + name + ": " + detail);
};

for (const one of cases) {
  const [limit, answer] = one.split("=");
  await enter(limit);
  const text = await until((now) => now.startsWith("Found"), 600);
  const [seen, longest, where, gaps] = await evaluate(
    `[window.texts.length, Math.round(window.longest), window.where, window.gaps]`);
  check(limit, text.startsWith(`Found ${answer} primes`) && longest < 100,
    `${text} (${seen} texts, thread busy ${longest} ms at most, then showing "${where}")`);
  if (process.env.GAPS && gaps.length) console.log("     " + gaps.join("\n     "));
}

// Cancel at several points of a long count, the first while the tables are being built
for (const after of [0, 300, 1500, 6000, 12000]) {
  await enter("1e17");
  await until((text) => text.startsWith(after ? "Sieved" : "Preparing"), 60);
  await pause(after);
  const before = Date.now();
  await evaluate(`document.getElementById("go").click()`);
  await until((text) => text === "Cancelled.", 30);
  const answered = Date.now() - before;
  const shown = await output();
  await pause(300);
  check(`cancel after ${after} ms`, answered < 200 && await output() === "Cancelled.",
    `answered in ${answered} ms, from "${shown}", and stayed cancelled`);
}

await enter("99");
const again = await until((text) => text.startsWith("Found"), 30);
check("count after cancel", again.startsWith("Found 25 primes up to 99"), again);
for (const bad of ["18446744073709551616", "2e19", "-5", "1.5", ""]) {
  await enter(bad);
  // a second refusal changes nothing on the page, so read what it shows
  await pause(100);
  const text = await output();
  check(`refuse "${bad}"`, text.startsWith("The limit must"), text);
}

if (process.env.SHOT) {
  const shot = await send("Page.captureScreenshot", {}, session);
  fs.writeFileSync(process.env.SHOT, Buffer.from(shot.result.data, "base64"));
}
check("page errors", errors.length === 0, errors.join("\n") || "none");
console.log(`gourdon page: ${failed} failed`);
chrome.kill();
await new Promise((resolve) => chrome.on("exit", resolve));
fs.rmSync(profile, { recursive: true, force: true });
process.exit(failed ? 1 : 0);
