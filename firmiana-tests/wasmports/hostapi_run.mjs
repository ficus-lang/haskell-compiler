// GUI-R3a: the mock GUI host of firmiana-tests/wasmports/hostapi/src/HostApi.fmn: globalThis.firmianaHosts, as the host defines it in a page.
// Usage: node hostapi_run.mjs <HostApi.mjs | HostApi.js> <scenario> [<other .wasm>]
// HostApi.js is the JavaScript output, which reads globalThis.firmianaHosts itself; HostApi.mjs the WASM reactor's shim, which gets it as
// the pages pass it (init({ hosts: globalThis.firmianaHosts })). stdout: the program's Debug.log lines and the host's, in order.
// Services: "echo" ("ms|text": answers after ms, also after a cancel), "json" (answers a value that is not a string), "fail" (rejects
// with its request; "throw": throws at once). Scenario nohosts: no firmianaHosts; proxy: a Proxy as in gui-host's TASKS_JS.
import { createRequire } from "node:module";
import path from "node:path";
import { pathToFileURL } from "node:url";

const [file, scenario, wasm] = process.argv.slice(2);
const log = (t) => console.log(t);

const services = {
  echo: (req, { signal }) => new Promise((resolve) => {
    const i = req.indexOf("|"), text = req.slice(i + 1);
    log(`host: start ${text}`);
    signal.addEventListener("abort", () => log(`host: cancel seen for ${text}`));
    setTimeout(() => {
      if (signal.aborted) log(`host: late answer for ${text}`);
      resolve(text);
    }, Number(req.slice(0, i)));
  }),
  json: () => ({ n: 1 }),
  // GUI-R3b: the services of Firmiana.Host.Dialog and Firmiana.Host.File. Each logs its request as the wrapper sent it (the wire form of
  // gui-host docs/GUI-E-DESIGN.md section 1) and answers as the GUI host does: plain text, "" for a cancelled dialog.
  "dialog.open": (req, { signal }) => dialog("dialog.open", req, signal, (r) => "/picked/" + r.title),
  "dialog.save": (req, { signal }) => dialog("dialog.save", req, signal, (r) => (r.name === "cancel" ? "" : "/saved/" + r.name)),
  "file.read": (req) => {
    log(`host: file.read ${JSON.stringify(req)}`);
    if (req === "missing") return Promise.reject(new Error("failed: No such file: missing"));
    if (req === "denied") return Promise.reject(new Error("not-allowed: file.read"));
    if (req === "bad") return Promise.reject(new Error("bad-request: not a file that was picked"));
    if (req === "binary") return Promise.reject(new Error("failed: not valid UTF-8: binary"));
    return Promise.resolve(req === "empty" ? "" : "text of " + req + ": ü😀 \"q\"\n");
  },
  "file.write": (req) => {
    log(`host: file.write ${req}`);
    const r = JSON.parse(req);
    if (r.path === "ro") return Promise.reject(new Error("failed: read-only: ro"));
    if (r.path === "denied") return Promise.reject(new Error("not-allowed: file.write"));
    return Promise.resolve("");
  },
  fail: (req) => { if (req === "throw") throw new Error("failed: thrown"); return Promise.reject(new Error(req)); },
};
function dialog(name, req, signal, choose) {
  log(`host: ${name} ${req}`);
  const r = JSON.parse(req);
  const text = r.title.startsWith("err:") ? null : r.title === "cancel" ? "" : choose(r);
  if (text === null) return Promise.reject(new Error(r.title.slice(4)));
  if (r.title === "slow") {
    signal.addEventListener("abort", () => log("host: cancel seen for the dialog"));
    return new Promise((resolve) => setTimeout(() => { if (signal.aborted) log("host: late answer for the dialog"); resolve(text); }, 20));
  }
  return Promise.resolve(text);
}
if (scenario === "proxy") {
  const of = (name) => (typeof name !== "string" ? undefined
    : services[name] || (() => Promise.reject(new Error("bad-request: unknown service " + name))));
  globalThis.firmianaHosts = new Proxy({}, {
    get: (_, name) => of(name),
    getOwnPropertyDescriptor: (_, name) => ({ value: of(name), writable: true, enumerable: true, configurable: true }),
  });
} else if (scenario !== "nohosts" && scenario !== "nohosts-wrappers") globalThis.firmianaHosts = services;

let app;
if (file.endsWith(".mjs")) {
  const shim = await import(pathToFileURL(path.resolve(file)).href);
  app = await shim.init({ flags: scenario, env: process.env, hosts: globalThis.firmianaHosts, wasm: wasm ? path.resolve(wasm) : undefined });
} else {
  console.warn = () => {};                                        // Elm's DEV mode line
  app = createRequire(import.meta.url)(path.resolve(file)).Elm.HostApi.init({ flags: scenario });
}
app.ports.done.subscribe((s) => {
  log(`done: ${s}`);
  if (app.stop) setTimeout(() => { const rc = app.stop(); if (rc !== 0) log(`stop: ${rc}`); }, 60);     // after the late answers
});
