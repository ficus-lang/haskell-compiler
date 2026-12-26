// KEYED-1 (docs/notes/KEYED-1.md): runs a program of src/ (flags { seed, keys }, a "next" event at #next per update) for many
// seeds in one jsdom process and prints one JSON line per seed.
//   node fuzz.mjs elm  <e.js> - <Module> <first seed> <count> <steps>
//   node fuzz.mjs wasm <x.mjs> <x.wasm> <Module> <first seed> <count> <steps> [trace directory]
// A line: { seed, keys, steps: [{ n, live, fresh, ids, log, freshLog }], error? }. n is the text of #next (the number of updates drawn); live and
// fresh are the two halves' innerHTML; ids the stamps
// of live's nodes in document order (a node gets the next number when it is first seen: equal stamps mean that the same nodes were
// kept and moved); kids their child counts and text (innerHTML hides an empty or a split text node); log and freshLog what the
// handlers of each half's elements sent.
import { createRequire } from "node:module";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const { JSDOM } = require(path.join(here, "..", "..", "..", "firmiana-tools", "dom", "node_modules", "jsdom"));
const [mode, file, wasmFile, moduleName, firstArg, countArg, stepsArg, traceDir] = process.argv.slice(2);
const first = +firstArg, count = +countArg, steps = +stepsArg;

let queue = [];                                                  // frames and timers in the order they were asked for
let ids = 0, now = 0;
const post = (fn) => { queue.push({ id: ++ids, fn }); return ids; };
const cancel = (id) => { queue = queue.filter((q) => q.id !== id); };
const realImmediate = globalThis.setImmediate;
const errors = [];
const install = (g) => {
  g.requestAnimationFrame = post; g.cancelAnimationFrame = cancel;
  g.setTimeout = (fn) => post(fn); g.clearTimeout = cancel;
  g.Date.now = () => 1700000000000 + now;
  if (g.performance) g.performance.now = () => now;
};
const settle = async () => {
  for (let i = 0; i < 200; i++) {
    await new Promise((r) => realImmediate(r));
    if (queue.length === 0) return;
    const run = queue; queue = []; now += 16;
    for (const q of run) { try { q.fn(now); } catch (e) { errors.push(String(e && e.message)); } }
    if (run.length && i > 20) return;
  }
};

const dom = new JSDOM("<!DOCTYPE html><html><body></body></html>", { runScripts: "outside-only" });
const w = dom.window, doc = w.document;
install(w);
let start;
if (mode === "elm") {
  w.eval(fs.readFileSync(file, "utf8"));
  start = async (node, flags) => { w.Elm[moduleName].init({ node, flags }); return () => 0; };
} else {
  install(globalThis);
  const { init } = await import(pathToFileURL(path.resolve(file)).href);
  const wasm = fs.readFileSync(wasmFile);
  start = async (node, flags) => {
    const opts = { node, flags, wasm };
    if (traceDir) {
      const t = path.join(traceDir, flags.seed + ".events");
      fs.writeFileSync(t, "");
      opts.onTrace = (line) => fs.appendFileSync(t, line + "\n");
    }
    const app = await init(opts);
    return () => app.stop();
  };
}

for (let seed = first; seed < first + count; seed++) {
  errors.length = 0; queue = [];
  const keys = seed % 5 === 0 ? -12 : 1 + (seed % 9);            // -12: unique keys; 1: every key the same ... 9: few duplicates
  const holder = doc.createElement("div"), root = doc.createElement("div");
  holder.appendChild(root);
  doc.body.replaceChildren(holder);
  const stamps = new WeakMap();
  let next = 0;
  const out = { seed, keys, steps: [] };
  let stop = null;
  const look = async () => {
    const live = doc.getElementById("live"), fresh = doc.getElementById("fresh");
    const st = { n: +doc.getElementById("next").textContent, live: live.innerHTML, fresh: fresh.innerHTML, ids: [], kids: [], freshKids: [] };
    const walk = (n, f) => { f(n); for (const c of n.childNodes) walk(c, f); };
    walk(live, (n) => { if (!stamps.has(n)) stamps.set(n, ++next); st.ids.push(stamps.get(n)); st.kids.push(n.nodeType === 3 ? n.data : n.childNodes.length); });
    walk(fresh, (n) => st.freshKids.push(n.nodeType === 3 ? n.data : n.childNodes.length));
    for (const half of [["live", "log"], ["fresh", "freshLog"]]) {     // what the handlers send, half by half
      const before = doc.getElementById("log").textContent.length;
      for (const el of doc.querySelectorAll("#" + half[0] + " *")) el.dispatchEvent(new w.Event("hit", { bubbles: false }));
      await settle();
      const all = doc.getElementById("log").textContent;           // newest first
      st[half[1]] = all.slice(0, all.length - before).replace(/,$/, "");
    }
    out.steps.push(st);
  };
  try {
    stop = await start(root, { seed, keys });
    await settle();
    await look();
    for (let i = 0; i < steps && errors.length === 0; i++) {
      doc.getElementById("next").dispatchEvent(new w.Event("next", { bubbles: false }));
      await settle();
      if (errors.length) break;
      await look();
    }
  } catch (e) { errors.push(String(e && e.message)); }
  if (errors.length) out.error = errors[0];
  if (stop) { try { const c = stop(); if (c) out.stopCode = c; } catch (e) { out.stopError = String(e.message); } }
  process.stdout.write(JSON.stringify(out) + "\n");
}
process.exit(0);
