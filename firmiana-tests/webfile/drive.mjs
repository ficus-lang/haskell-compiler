// WEB-file: run one test program (firmiana-tests/webfile/project, a Browser.element with the port `out`) under node with jsdom: the
// document's globals that Elm's kernel and the WASM shim use (document, File, FileReader, Blob, FormData, XMLHttpRequest,
// MouseEvent, location), the document at the test server's origin. Prints each value of `out` on its own line; after "done" the
// line "--- host" and the host's lines (kept apart: Elm's port manager sleeps 0 ms after each dispatch, so how port values and the
// kernel's clicks interleave depends on timers, in Elm too; each of the two orders is fixed):
//   SELECT accept=... multiple=...   File.Select's input was clicked (as Elm's _File_click); 10 ms later the driver gives it the
//                                    next file set (input.files) and fires "change", which Elm's kernel reads (event.target.files)
//   DOWNLOAD name=... target=... ... a click of File.Download's link: a Blob URL (URL.createObjectURL is the driver's, it keeps the
//                                    Blob) with the Blob's type and bytes, else the link's href
// The view's inputs #pick1 and #pick2 (if any) get their files and "change" at 100 and 250 ms. Ends 300 ms after "done"; WASM: then
// prints "HANDLES n" on stderr (the File handles the shim still keeps: 0 when every File value was freed) and calls app.stop().
// The real clock. A run that has not printed "done" after 20 s prints "TIMEOUT" and ends with status 2.
//   node drive.mjs elm  <elm.js> <Module> <flags>
//   node drive.mjs wasm <x.mjs>  <Module> <flags>
//   node drive.mjs ipc|ipcasync|ipcpost <ipc.mjs> <Module> <flags>   GUI-R5c: the IPC page, the WASM program (env IPC_WASM) behind
//                                    firmiana-tools/dom/ipc_host.mjs (modes as firmiana-tools/dom/drive.mjs; IPC_NO_SETTLED=1: no settled())
import { createRequire } from "node:module";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const { JSDOM } = require(path.join(here, "..", "..", "firmiana-tools", "dom", "node_modules", "jsdom"));

const [mode, file, moduleName, flags] = process.argv.slice(2);
const base = flags.startsWith("http") ? flags : "http://127.0.0.1:9";
const dom = new JSDOM('<!DOCTYPE html><html><body><div id="app"></div></body></html>', { url: base + "/" });
const w = dom.window;
for (const k of ["document", "File", "FileReader", "Blob", "FormData", "XMLHttpRequest", "MouseEvent", "location"]) globalThis[k] = w[k];

const log = console.log, hostLines = [];
const host = (line) => hostLines.push(line);
console.log = (...a) => { if (!(typeof a[0] === "string" && a[0].startsWith("Compiled in DEV mode"))) log(...a); };

// the file sets, in the order of the selections and of the view's inputs
const T = (s) => new TextEncoder().encode(s);
const SETS = [
  () => [new w.File([T("hello ü\nline 2")], "notes.txt", { type: "text/plain", lastModified: 1536872423000 })],
  () => [new w.File([new Uint8Array([137, 80, 78, 71])], "p.png", { type: "image/png", lastModified: 860581394000 }),
         new w.File([new Uint8Array([1, 2, 3])], "q.png", { type: "image/png", lastModified: 1340375405000 }),
         new w.File([new Uint8Array([137, 80, 78, 71])], "p.png", { type: "image/png", lastModified: 860581394000 })],
];
const VIEW = [
  ["pick1", 100, () => [new w.File([T("alpha\n")], "a.txt", { type: "text/plain", lastModified: 1000 }),
                        new w.File([T("# b\n")], "b.md", { type: "text/markdown", lastModified: 2000 })]],
  ["pick2", 250, () => [new w.File([T("gamma")], "c", { type: "", lastModified: 3000 })]],
];
const give = (input, files) => {
  Object.defineProperty(input, "files", { value: files, configurable: true });
  input.dispatchEvent(new w.Event("change"));
};

let selections = 0;
const inputDispatch = w.HTMLInputElement.prototype.dispatchEvent;
w.HTMLInputElement.prototype.dispatchEvent = function (event) {
  if (event.type === "click" && this.type === "file") {
    const k = selections++;
    host("SELECT accept=" + this.accept + " multiple=" + this.multiple);
    setTimeout(() => give(this, SETS[k % SETS.length]()), 10);
  }
  return inputDispatch.call(this, event);
};

const blobs = new Map();
let nblob = 0;
URL.createObjectURL = (blob) => { const u = "blob:" + base + "/" + (++nblob); blobs.set(u, blob); return u; };
URL.revokeObjectURL = (u) => { blobs.delete(u); };
const implOf = (o) => { const s = Object.getOwnPropertySymbols(o).find((x) => x.description === "impl"); return s ? o[s] : null; };
const anchorDispatch = w.HTMLAnchorElement.prototype.dispatchEvent;
w.HTMLAnchorElement.prototype.dispatchEvent = function (event) {
  if (event.type === "click") {
    const href = this.getAttribute("href"), blob = blobs.get(href);
    let what;
    if (blob) {
      const impl = implOf(blob), buf = impl && impl._buffer;
      what = "blob type=" + blob.type + " bytes=[" + (buf ? Array.from(buf).join(" ") : "?") + "]";
    } else what = "href=" + this.href;
    host("DOWNLOAD name=" + JSON.stringify(this.download) + " target=" + JSON.stringify(this.target) + " " + what);
    return true;                                                  // no navigation in jsdom
  }
  return anchorDispatch.call(this, event);
};

let finished = false, ending = false;
let stop = () => {};
const guard = setTimeout(() => { log("TIMEOUT"); process.exit(2); }, 20000);
const onOut = (v) => {
  if (finished) return;
  log(typeof v === "string" ? v : JSON.stringify(v));
  if (v === "done" && !ending) {
    ending = true;
    clearTimeout(guard);
    setTimeout(() => {
      finished = true;
      log("--- host");
      for (const l of hostLines) log(l);
      try { stop(); } catch (e) { log("stop failed: " + e.message); }
      w.close();
      setImmediate(() => process.exit(0));
    }, 300);
  }
};
for (const [id, at, files] of VIEW) setTimeout(() => { const el = w.document.getElementById(id); if (el) give(el, files()); }, at);

const node = w.document.getElementById("app");
if (mode === "elm") {
  const scope = {};
  new Function(fs.readFileSync(file, "utf8")).call(scope);
  const app = moduleName.split(".").reduce((o, k) => o[k], scope.Elm).init({ node, flags });
  app.ports.out.subscribe(onOut);
} else {
  const m = await import(pathToFileURL(path.resolve(file)).href);
  const env = ["FMN_WASM_YIELD_STEPS", "FMN_WASM_YIELD_MS"].filter((k) => process.env[k]).map((k) => k + "=" + process.env[k]);
  const opts = { node, flags, env };
  if (mode.startsWith("ipc")) {                                   // GUI-R5c (firmiana-tests/guir5): the IPC page behind firmiana-tools/dom/ipc_host.mjs
    const { ipcChannel } = await import(pathToFileURL(path.join(here, "..", "..", "firmiana-tools", "dom", "ipc_host.mjs")).href);
    opts.channel = await ipcChannel(fs.readFileSync(process.env.IPC_WASM), { async: mode !== "ipc", call: mode === "ipcasync",
                                                                            settled: process.env.IPC_NO_SETTLED !== "1" });
  }
  const app = await m.init(opts);
  stop = () => {
    process.stderr.write("HANDLES " + app.debug.files() + "\n");
    const rc = app.stop();
    if (rc) log("stop: " + rc);
  };
  app.ports.out.subscribe(onOut);
}
