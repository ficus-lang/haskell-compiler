// WASM-yield: runs WyWork (Elm's build or the Firmiana reactor) in jsdom on the real clock and prints JSON:
//   log: Debug.log lines; outs: the values of the port `done`; final: the root's innerHTML at the end;
//   frames: the animation frame callbacks that ran before `done` (a frame clock: requestAnimationFrame = a 16 ms timer);
//   views: the distinct texts of #status that those frames saw (the program's own frame draws between the driver's);
//   inputs: the listener calls of an input element outside the program, dispatched every 4 ms by a timer, before `done`;
//   pokedDuring: whether the port send `poke` (at 30 ms) happened before `done`;
//   initMs, doneMs: when init returned and when `done` arrived (from just before init); maxGap: the longest time between two input
//   events (or the start and the first one) before `done`: how long the page was frozen.
//   node run.mjs elm  <elm.js>
//   node run.mjs wasm <x.mjs> <x.wasm> [K=V ...]     (the program's environment, e.g. FMN_WASM_YIELD_MS=0)
import { createRequire } from "node:module";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL, fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const { JSDOM, VirtualConsole } = require(path.join(here, "..", "..", "firmiana-tools", "dom", "node_modules", "jsdom"));

const [mode, file, wasmFile, ...envArgs] = process.argv.slice(2);
const log = [], outs = [];
let finished = false, frames = 0, inputs = 0, pokedDuring = null;
const views = new Set();

const vc = new VirtualConsole();
vc.on("log", (...a) => log.push(a.join(" ")));
vc.on("error", (...a) => log.push("error: " + a.join(" ")));
const dom = new JSDOM('<!DOCTYPE html><html><body><div id="root"></div><input id="other"></body></html>', { runScripts: "outside-only", virtualConsole: vc });
const w = dom.window;
const raf = (cb) => setTimeout(() => { if (!finished) frames++; const s = w.document.getElementById("status"); if (!finished && s) views.add(s.textContent); cb(performance.now()); }, 16);
w.requestAnimationFrame = raf; globalThis.requestAnimationFrame = raf;
const other = w.document.getElementById("other");
let last = performance.now(), maxGap = 0;
const t0 = last;
other.addEventListener("input", () => { if (finished) return; inputs++; const t = performance.now(); maxGap = Math.max(maxGap, t - last); last = t; });
const typing = setInterval(() => other.dispatchEvent(new w.Event("input", { bubbles: true })), 4);

let app;
if (mode === "elm") {
  w.eval(fs.readFileSync(file, "utf8"));
  app = w.Elm.WyWork.init({ node: w.document.getElementById("root") });
} else {
  const { init } = await import(pathToFileURL(path.resolve(file)).href);
  let line = "";
  const stdout = (t) => { line += t; let i; while ((i = line.indexOf("\n")) >= 0) { log.push(line.slice(0, i)); line = line.slice(i + 1); } };
  const env = Object.fromEntries(envArgs.map((a) => [a.slice(0, a.indexOf("=")), a.slice(a.indexOf("=") + 1)]));
  app = await init({ node: w.document.getElementById("root"), wasm: fs.readFileSync(wasmFile), stdout, env });
}
const initMs = performance.now() - t0;
let doneMs = null;
const ended = new Promise((resolve) => app.ports.done.subscribe((v) => {
  outs.push(v); doneMs = performance.now() - t0; maxGap = Math.max(maxGap, performance.now() - last); finished = true; resolve();
}));
setTimeout(() => { pokedDuring = !finished; app.ports.poke.send(1); }, 30);
const guard = setTimeout(() => { log.push("timeout"); finished = true; }, 60000);
await Promise.race([ended, new Promise((r) => { const t = setInterval(() => { if (finished) { clearInterval(t); r(); } }, 50); })]);
clearTimeout(guard);
await new Promise((r) => setTimeout(r, 100));                          // the last frame and the poke
clearInterval(typing);
const final = w.document.body.innerHTML;
process.stdout.write(JSON.stringify({ log, outs, final, frames, views: [...views], inputs, pokedDuring, initMs, doneMs, maxGap }) + "\n");
process.exit(0);
