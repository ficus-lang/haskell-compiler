// WEB-http: run one test program (firmiana-tests/webhttp/project, a Platform.worker with the port `out`) under node, with jsdom's
// XMLHttpRequest, FormData and Blob as globals (Elm's kernel and the WASM shim both use the globals), the document at the test
// server's origin (no CORS), and the real clock. Prints each value of `out` on its own line, until 300 ms after "done" (a step's
// last line and "done" can go out in one batch, in Elm's order), then ends (WASM: app.stop() first, so a request still pending is
// cancelled and the teardown runs). FMN_WASM_YIELD_STEPS and FMN_WASM_YIELD_MS pass to the WASM program (a small budget: drains
// that stop with work queued, runtime/fmn_wasm_yield.h). Elm's console line
// "Compiled in DEV mode..." is not printed.
//   node drive.mjs elm  <elm.js> <Module> "<BASE> <REFUSED>"
//   node drive.mjs wasm <x.mjs>  <Module> "<BASE> <REFUSED>"
//   FMN_HTTP_NO_XHR=1: no XMLHttpRequest global (the shim's fetch fallback; Elm's kernel cannot run then)
// A run that has not printed "done" after 20 s prints "TIMEOUT" and ends with status 2.
import { createRequire } from "node:module";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const { JSDOM } = require(path.join(here, "..", "..", "firmiana-tools", "dom", "node_modules", "jsdom"));

const [mode, file, moduleName, flags] = process.argv.slice(2);
const base = flags.split(" ")[0];
const dom = new JSDOM("<!DOCTYPE html><html><body></body></html>", { url: base + "/" });
if (!process.env.FMN_HTTP_NO_XHR) globalThis.XMLHttpRequest = dom.window.XMLHttpRequest;
globalThis.FormData = dom.window.FormData;
globalThis.Blob = dom.window.Blob;
globalThis.location = dom.window.location;

const log = console.log;
console.log = (...a) => { if (!(typeof a[0] === "string" && a[0].startsWith("Compiled in DEV mode"))) log(...a); };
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
      try { stop(); } catch (e) { log("stop failed: " + e.message); }
      dom.window.close();
      setImmediate(() => process.exit(0));
    }, 300);
  }
};

if (mode === "elm") {
  const scope = {};
  new Function(fs.readFileSync(file, "utf8")).call(scope);
  const app = moduleName.split(".").reduce((o, k) => o[k], scope.Elm).init({ flags });
  app.ports.out.subscribe(onOut);
} else {
  const m = await import(pathToFileURL(path.resolve(file)).href);
  const env = ["FMN_WASM_YIELD_STEPS", "FMN_WASM_YIELD_MS"].filter((k) => process.env[k]).map((k) => k + "=" + process.env[k]);
  const app = await m.init({ flags, env });
  stop = () => { const rc = app.stop(); if (rc) log("stop: " + rc); };
  app.ports.out.subscribe(onOut);
}
