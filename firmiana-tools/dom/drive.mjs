// DOM-b (docs/DOM-DESIGN.md section 6): run a browser program (Browser.sandbox / Browser.element) in jsdom on a fake clock and
// print, as JSON, document.body.innerHTML after init and after every animation frame that changed it, and the values of the
// outgoing ports with their (virtual) times. The same driver runs Elm's build and the Firmiana WASM build, so the two outputs must be
// equal.
//   node drive.mjs elm  <elm.js> <Module.Name> <script.json>
//   node drive.mjs wasm <x.mjs> <x.wasm> <script.json> [stop]       (stop: app.stop() at the end; its stderr report goes to stderr)
//   node drive.mjs page <index.html> - <script.json>
//   node drive.mjs ipc  <ipc.mjs> <x.wasm> <script.json>    (GUI-R5: the shim with the IPC transport, the program x.wasm behind
//                                                         ipc_host.mjs's channel; the output must equal mode wasm's)
//   node drive.mjs ipcasync|ipcpost ...                    (R5b: the stand-in host asynchronous, with or without firmianaChannel.call)
// WEB-html: "page" loads a whole page (Elm's index.html, or Firmiana's WASM page, embedded or with its NAME.mjs and NAME.wasm beside
// it) and runs its scripts in order: a classic script in the window, a module script as a file beside the page imported by node
// (with document and window as globals, so the shim reads NAME.wasm with node's fs). The program's node is the page's own; the
// console of the page and the program's stdout and stderr become [ms, "console", line] outputs (Elm's Debug.log is console.log,
// a WASM program's goes to its stderr); ports are driven only through Elm's global `app`.
//   FMN_EVENT_TRACE=file: the WASM run writes its host calls there (time, kind, ...: listener calls with their snapshots, frames,
//   popstate, diverted links) for a native replay (FMN_DOM_EVENTS, runtime/fmn_vdom_event.h)
// script.json: { "flags": any (optional), "until": ms, "sends": [[ms, "port", value], ...], "outs": ["port", ...],
//                "events": [[ms, "type", "selector", { options }], ...] }
// R2 #3: an event with options {"call": "focus"} calls that method of the element instead (type is only a label); "blurOnRemove".
// GUI-R4g: "echo": [[out, in, prefix], ...] sends prefix + value on port in from inside a subscriber of port out.
// R2: "env": { NAME: value, ... } is the environment of a WASM run (the reactor's getenv; Elm ignores it).
// DOM-c events: at ms the first element matching selector gets the options' "set" properties (value, checked, ...), then the event
// of class options.class (default Event; MouseEvent, KeyboardEvent, InputEvent, FocusEvent, ...) with init {bubbles: true,
// cancelable: true, ...options.init} is dispatched on it; the output gets [ms, "event", type, selector, defaultPrevented, reached],
// reached: whether it bubbled to the document. A missing element is [ms, "event", type, selector, "missing"]. Every snapshot also
// lists the value (checked for a checkbox or a radio button) of each input, textarea and select, which innerHTML does not show.
// COMPAT-3: "mutate" changes the DOM outside the program (see mutate below).
// WEB-size2: "noDecompressionStream": true (mode page) runs the page's module without the global DecompressionStream.
// GUI-R2: "hosts": { SERVICE: PREFIX } (mode page): globalThis.firmianaHosts with services that answer PREFIX + request.
// DOM-d: "url" (the page's URL, default about:blank) for Browser.application; every snapshot starts with document.title and
// location.href; a selector "window" or "document" is that object (Browser.Events); options.define gives own properties (a getter
// such as document.hidden cannot be set); "history": [[ms, n], ...] calls history.go(n) at ms (back and forward buttons).
// The clock: setTimeout, setInterval, requestAnimationFrame (frames every 16 ms), Date.now and performance.now all read one
// virtual time; the earliest event runs next (ties: timers before a frame, then in the order they were set). Delays follow node's
// rule (outside [1, 2^31-1] ms is 1 ms, else truncated), as Elm under node and the C scheduler (runtime/fmn_sched.h) do.
import { createRequire } from "node:module";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL, fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
const { JSDOM, VirtualConsole } = require(path.join(path.dirname(fileURLToPath(import.meta.url)), "node_modules", "jsdom"));

const [mode, file, third, scriptFile, stopArg] = process.argv.slice(2);
const realStdoutWrite = process.stdout.write.bind(process.stdout);
const script = JSON.parse(fs.readFileSync(scriptFile, "utf8"));
const EPOCH = 1700000000000, FRAME = 16;
let now = 0, seq = 0;
const timers = new Map();                                  // id -> { at, seq, fn, every }
let frames = [];                                           // the requestAnimationFrame callbacks of the next frame
let nextFrame = FRAME;

const delay = (ms) => { ms = +ms; return ms >= 1 && ms <= 2147483647 ? Math.trunc(ms) : 1; };     // node's rule (as the C scheduler's)
const clock = {
  setTimeout(fn, ms) { const id = ++seq; timers.set(id, { at: now + delay(ms), seq: id, fn, every: 0 }); return id; },
  setInterval(fn, ms) { const id = ++seq; const p = delay(ms); timers.set(id, { at: now + p, seq: id, fn, every: p }); return id; },
  clearTimeout(id) { timers.delete(id); },
  clearInterval(id) { timers.delete(id); },
  requestAnimationFrame(fn) { const id = ++seq; frames.push({ id, fn }); return id; },
  cancelAnimationFrame(id) { frames = frames.filter((f) => f.id !== id); },
};
const install = (g) => {
  for (const k of Object.keys(clock)) g[k] = clock[k];
  g.Date.now = () => EPOCH + now;
  if (g.performance) g.performance.now = () => now;
};

// DOM-d: a link that an application does not divert (a modifier key, target, download) makes jsdom report that it cannot navigate;
// Browser.Dom.setViewport that it cannot scroll the window
const virtualConsole = new VirtualConsole();
const pageLines = [];
if (mode !== "page") virtualConsole.sendTo(console, { omitJSDOMErrors: true });
else for (const k of ["log", "info", "warn", "error"]) virtualConsole.on(k, (...a) => pageLines.push(a.join(" ")));
virtualConsole.on("jsdomError", (e) => { if (!/^Not implemented: (navigation|window\.scroll)/.test(e.message)) console.error(e.stack, e.detail); });
const dom = new JSDOM(mode === "page" ? fs.readFileSync(file, "utf8") : '<!DOCTYPE html><html><head></head><body><div id="root"></div></body></html>',
                      { runScripts: "outside-only", virtualConsole, ...(script.url ? { url: script.url } : {}) });
const w = dom.window;
install(w);
// COMPAT-sort: "blobUrls": true gives the window the URL.createObjectURL that jsdom lacks (File.Download)
if (script.blobUrls) { w.URL.createObjectURL = () => "blob:drive"; w.URL.revokeObjectURL = () => {}; }
// R2 #3: "blurOnRemove": true emulates Chrome, which blurs the focused element synchronously when a DOM change removes it (jsdom does
// not): removeChild and replaceChild first call blur() on the focused element inside the node that goes (blur and focusout run there)
if (script.blurOnRemove) {
  for (const m of ["removeChild", "replaceChild"]) {
    const orig = w.Node.prototype[m];
    w.Node.prototype[m] = function (...args) {
      const gone = m === "removeChild" ? args[0] : args[1], f = w.document.activeElement;
      if (f && f !== w.document.body && gone && gone.contains && gone.contains(f)) { outs.push([now, "blur on remove", f.id || f.tagName]); f.blur(); }
      return orig.apply(this, args);
    };
  }
}
const snaps = [], outs = [];
const consoleOut = () => {                                 // WEB-html: the page's console lines so far, at the current time
  for (const t of pageLines.splice(0))
    for (const line of String(t).replace(/\n$/, "").split("\n"))
      if (!/^Compiled in DEV mode\. Follow the advice at https:\/\/elm-lang\.org\//.test(line)) outs.push([now, "console", line]);     // Elm's notice, not the program's
};
const controls = () => [...w.document.querySelectorAll("input, textarea, select")].map((e) => (e.type === "checkbox" || e.type === "radio" ? e.checked : e.value));
const bodyHtml = () => {                                   // WEB-html: a page's script elements are not the program's output
  if (mode !== "page") return w.document.body.innerHTML;
  const b = w.document.body.cloneNode(true);
  for (const e of b.querySelectorAll("script")) e.remove();
  return b.innerHTML;
};
const snap = () => {
  const h = JSON.stringify([w.document.title, w.location.href]) + " " + bodyHtml() + " " + JSON.stringify(controls());
  if (snaps.length === 0 || snaps[snaps.length - 1][1] !== h) snaps.push([now, h]);
};
let reached = 0;
const fire = (type, selector, opts) => {
  const el = selector === "window" ? w : selector === "document" ? w.document : w.document.querySelector(selector);
  if (el === null) { outs.push([now, "event", type, selector, "missing"]); return; }
  if (opts.call) { el[opts.call](); outs.push([now, "call", opts.call, selector]); snap(); return; }     // R2 #3: e.g. focus()
  for (const [k, v] of Object.entries(opts.set || {})) el[k] = v;
  for (const [k, v] of Object.entries(opts.define || {})) Object.defineProperty(el, k, { value: v, configurable: true });
  const Cls = w[opts.class || "Event"];
  const ev = new Cls(type, { bubbles: true, cancelable: true, ...(opts.init || {}) });
  reached = 0;
  const onDoc = () => { reached++; };
  w.document.addEventListener(type, onDoc);
  el.dispatchEvent(ev);
  w.document.removeEventListener(type, onDoc);
  outs.push([now, "event", type, selector, ev.defaultPrevented, reached > 0]);
  snap();
};
// R2: a WASM-yield continuation (the shim's setImmediate under node) runs before the virtual clock moves on, as many as are posted,
// so a run with a small budget (script env FMN_WASM_YIELD_STEPS) still ends its work at the instant Elm's synchronous drain does
const realSetImmediate = globalThis.setImmediate;
let immediates = 0;
globalThis.setImmediate = (fn, ...args) => { immediates++; return realSetImmediate(() => { immediates--; fn(...args); }); };
const flush = async () => { do await new Promise((r) => realSetImmediate(r)); while (immediates > 0); };

let app;
if (mode === "page") {
  install(globalThis);
  globalThis.document = w.document;
  globalThis.window = w;
  let partial = "";                                        // the program's stdout and stderr, by whole lines
  for (const stream of [process.stdout, process.stderr]) stream.write = (chunk) => {
    const parts = (partial + String(chunk)).split("\n");
    partial = parts.pop();
    for (const line of parts) pageLines.push(line);
    return true;
  };
  if (script.noDecompressionStream) delete globalThis.DecompressionStream;     // WEB-size2: the page's own inflater
  // GUI-R2: the GUI host's firmianaHosts, as it defines it before the page's scripts
  if (script.hosts) w.firmianaHosts = globalThis.firmianaHosts =
    Object.fromEntries(Object.entries(script.hosts).map(([name, pre]) => [name, (req) => Promise.resolve(pre + req)]));
  const dir = path.dirname(path.resolve(file));
  let k = 0;
  for (const s of [...w.document.querySelectorAll("script")]) {
    if (s.type === "module") {
      const tmp = path.join(dir, `.page-script-${process.pid}-${k++}.mjs`);
      fs.writeFileSync(tmp, s.textContent);
      try { await import(pathToFileURL(tmp).href); } finally { fs.unlinkSync(tmp); }
    } else w.eval(s.textContent);
  }
  app = w.app ?? globalThis.app;                           // Elm's classic script sets the window's, a module script node's global
} else if (mode === "elm") {
  w.eval(fs.readFileSync(file, "utf8"));
  const mod = third.split(".").reduce((o, k) => o[k], w.Elm);
  const args = { node: w.document.getElementById("root") };
  if ("flags" in script) args.flags = script.flags;
  app = mod.init(args);
} else {
  install(globalThis);
  const { init } = await import(pathToFileURL(path.resolve(file)).href);
  const opts = { node: w.document.getElementById("root") };
  if (mode.startsWith("ipc")) {                             // GUI-R5: the native page's shim over ipc_host.mjs's stand-in host
    const { ipcChannel } = await import("./ipc_host.mjs");     // R5b: ipcasync, an asynchronous host with call(); ipcpost, without
    opts.channel = await ipcChannel(fs.readFileSync(third), { env: script.env, async: mode !== "ipc", call: mode === "ipcasync", outYield: process.env.IPC_NO_OUTYIELD !== "1" });
  } else opts.wasm = fs.readFileSync(third);
  if (process.env.FMN_EVENT_TRACE) {                         // DOM-c: the listener calls, for the native replay (FMN_DOM_EVENTS)
    fs.writeFileSync(process.env.FMN_EVENT_TRACE, "");
    opts.onTrace = (line) => fs.appendFileSync(process.env.FMN_EVENT_TRACE, line + "\n");     // DOM-d: "ms kind ..." lines
  }
  if ("flags" in script) opts.flags = script.flags;
  if ("env" in script) opts.env = script.env;                // R2: the WASM program's environment (FMN_WASM_YIELD_STEPS ...)
  app = await init(opts);
}
if (app) for (const name of script.outs || []) app.ports[name].subscribe((v) => outs.push([now, name, v]));
// GUI-R4g: "echo": [[out, in, prefix], ...]: a subscriber of out that sends prefix + value on in at once, inside the subscriber (as
// gui-host's player; registered after the "outs" subscribers, so a value is recorded before its echo runs)
if (app) for (const [o, i, pre] of script.echo || []) app.ports[o].subscribe((v) => app.ports[i].send(pre + v));
snap();
if (mode === "page") { await flush(); consoleOut(); }
if (app) for (const [at, port, value] of script.sends || []) clock.setTimeout(() => app.ports[port].send(value), at);
for (const [at, type, selector, opts] of script.events || []) clock.setTimeout(() => fire(type, selector, opts || {}), at);
// R2-fable F1: "burst": [[at, [[type, selector, opts], ...]]] fires several events in one task (no flush in between)
for (const [at, list] of script.burst || []) clock.setTimeout(() => { for (const [type, selector, opts] of list) fire(type, selector, opts || {}); }, at);
for (const [at, n] of script.history || []) clock.setTimeout(() => { w.history.go(n); outs.push([now, "history", n]); }, at);
// COMPAT-3: "mutate": [[ms, op, selector, ...args], ...] changes the DOM as a browser extension would, outside the program:
//   translate: every text node under the element becomes <font><font>[text]</font></font> (Google Translate's shape)
//   remove: the element goes; insert html position: insertAdjacentHTML(position, html) on the element
//   wrap html: the element is put inside the first element of html, which takes its place; move target: appended to target
// The output gets [ms, "mutate", op, selector] (or "missing" when no element matches).
const mutate = (op, selector, args) => {
  const el = w.document.querySelector(selector);
  if (el === null) { outs.push([now, "mutate", op, selector, "missing"]); return; }
  const doc = w.document;
  if (op === "translate") {
    const walker = doc.createTreeWalker(el, w.NodeFilter.SHOW_TEXT), texts = [];
    for (let t = walker.nextNode(); t; t = walker.nextNode()) texts.push(t);
    for (const t of texts) {
      const f = doc.createElement("font"), g = doc.createElement("font");
      g.appendChild(doc.createTextNode("[" + t.data + "]"));
      f.appendChild(g);
      t.parentNode.replaceChild(f, t);
    }
  } else if (op === "remove") el.remove();
  else if (op === "insert") el.insertAdjacentHTML(args[1] || "beforeend", args[0]);
  else if (op === "wrap") {
    const holder = doc.createElement("div");
    holder.innerHTML = args[0];
    const wrapper = holder.firstElementChild;
    el.parentNode.replaceChild(wrapper, el);
    wrapper.appendChild(el);
  } else if (op === "move") doc.querySelector(args[0]).appendChild(el);
  else throw new Error("drive: unknown mutation " + op);
  outs.push([now, "mutate", op, selector]);
  snap();
};
for (const [at, op, selector, ...args] of script.mutate || []) clock.setTimeout(() => mutate(op, selector, args), at);

const until = script.until ?? 2000;
for (;;) {
  await flush();
  let t = null;
  for (const x of timers.values()) if (t === null || x.at < t.at || (x.at === t.at && x.seq < t.seq)) t = x;
  const frameAt = frames.length ? Math.max(nextFrame, now) : Infinity;
  const at = Math.min(t ? t.at : Infinity, frameAt);
  if (at === Infinity || at > until) break;
  now = at;
  consoleOut();
  if (t && t.at === at) {
    if (t.every) t.at += t.every; else timers.delete(t.seq);
    t.fn();
  } else {
    const run = frames;
    frames = [];
    nextFrame = now + FRAME;
    for (const f of run) f.fn(now);
    snap();
  }
  consoleOut();
}
await flush();
consoleOut();
let stopCode = null;
if (mode === "wasm" && stopArg === "stop") stopCode = app.stop();
(mode === "page" ? realStdoutWrite : (t) => process.stdout.write(t))(JSON.stringify({ snaps, outs }) + "\n");
if (stopCode !== null && stopCode !== 0) process.exitCode = 3;
