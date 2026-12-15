// GUI-R3a: the mock GUI host of ficus-tests/wasmports/hostapi/src/HostApi.fic: globalThis.ficusHosts, as the host defines it in a page.
// Usage: node hostapi_run.mjs <HostApi.mjs | HostApi.js> <scenario> [<other .wasm>]
// HostApi.js is the JavaScript output, which reads globalThis.ficusHosts itself; HostApi.mjs the WASM reactor's shim, which gets it as
// the pages pass it (init({ hosts: globalThis.ficusHosts })). stdout: the program's Debug.log lines and the host's, in order.
// Services: "echo" ("ms|text": answers after ms, also after a cancel), "json" (answers a value that is not a string), "fail" (rejects
// with its request; "throw": throws at once). Scenario nohosts: no ficusHosts; proxy: a Proxy as in gui-host's TASKS_JS.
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
  fail: (req) => { if (req === "throw") throw new Error("failed: thrown"); return Promise.reject(new Error(req)); },
};
if (scenario === "proxy") {
  const of = (name) => (typeof name !== "string" ? undefined
    : services[name] || (() => Promise.reject(new Error("bad-request: unknown service " + name))));
  globalThis.ficusHosts = new Proxy({}, {
    get: (_, name) => of(name),
    getOwnPropertyDescriptor: (_, name) => ({ value: of(name), writable: true, enumerable: true, configurable: true }),
  });
} else if (scenario !== "nohosts") globalThis.ficusHosts = services;

let app;
if (file.endsWith(".mjs")) {
  const shim = await import(pathToFileURL(path.resolve(file)).href);
  app = await shim.init({ flags: scenario, env: process.env, hosts: globalThis.ficusHosts, wasm: wasm ? path.resolve(wasm) : undefined });
} else {
  console.warn = () => {};                                        // Elm's DEV mode line
  app = createRequire(import.meta.url)(path.resolve(file)).Elm.HostApi.init({ flags: scenario });
}
app.ports.done.subscribe((s) => {
  log(`done: ${s}`);
  if (app.stop) setTimeout(() => { const rc = app.stop(); if (rc !== 0) log(`stop: ${rc}`); }, 60);     // after the late answers
});
