// compile_worker.mjs (PG-2): the WASM compiler in a module Web Worker. One in-memory file system (pg_wasi.mjs MemFS) lives as
// long as the worker: the package home (home-prebuilt.tar at /elm-home) and the project (app.tar at /: elm.json, src/) are
// unpacked once, and elm-stuff stays between compiles, so the second and later compiles are warm. Each compile is a fresh
// instance of the one compiled module (the compiler is a WASI command: _start runs once per instance).
//   in  {type:"init", wasm, wasmBytes, home, project, base, index, indexBuild, bundledDecoder}   (PG-7: bundledDecoder, tests only)
//         out {type:"progress", loaded, total} ..., then {type:"ready", ms, fetchMs, unpackMs, decoder} or {type:"failed", message}
//         (PG-6: wasm is a .br file, unbrotli.mjs; loaded and total count its bytes)
//   in  {type:"packages", id, config}   PG-5b: load the package bundles the elm.json `config` needs (pkgstore.mjs)
//         out {type:"result", id, ok, text}
//   in  {type:"compile", id, main, files: {path: text}}   (loads the bundles of files["elm.json"] first)
//         out {type:"result", id, ok, ms, js, report, text}   (report: the parsed --report=json object, or null)
import { MemFS, Wasi } from "./pg_wasi.mjs";
import { PackageStore } from "./pkgstore.mjs";
import { unbrotli } from "./unbrotli.mjs";

let mod = null, fs = null, written = [], packages = null, index = null;
const enc = new TextEncoder(), dec = new TextDecoder();

async function fetchBytes(url) {
  const r = await fetch(url);
  if (!r.ok) throw new Error(url + ": HTTP " + r.status);
  return new Uint8Array(await r.arrayBuffer());
}

async function compileWasm(url, total, bundledDecoder) {
  const r = await fetch(url);
  if (!r.ok) throw new Error(url + ": HTTP " + r.status);
  total = total || +r.headers.get("content-length") || 0;
  let loaded = 0, last = 0;
  const counted = r.body.pipeThrough(new TransformStream({
    transform(chunk, c) {
      loaded = total ? Math.min(total, loaded + chunk.length) : loaded + chunk.length;   // a server may decompress
      const now = performance.now();
      if (now - last > 100) { last = now; postMessage({ type: "progress", loaded, total }); }
      c.enqueue(chunk);
    },
  }));
  const { body, decoder } = await unbrotli(counted, bundledDecoder ? { native: false } : {});
  const resp = new Response(body, { headers: { "Content-Type": "application/wasm" } });
  const m = WebAssembly.compileStreaming ? await WebAssembly.compileStreaming(resp) : await WebAssembly.compile(await resp.arrayBuffer());
  postMessage({ type: "progress", loaded: total || loaded, total: total || loaded });
  return { m, decoder };
}

async function init({ wasm, wasmBytes, home, project, base, index: indexUrl, indexBuild, bundledDecoder }) {
  index = indexUrl;
  const t0 = performance.now();
  const [{ m, decoder }, homeTar, projTar] = await Promise.all([compileWasm(wasm, wasmBytes, bundledDecoder), fetchBytes(home), fetchBytes(project)]);
  const t1 = performance.now();
  fs = new MemFS();
  fs.untar(homeTar, "/elm-home");
  fs.untar(projTar, "/");
  for (const f of ["/src/Main.elm", "/src/Main.fic"]) remove(f);   // the page writes its own Main
  packages = new PackageStore({ fs, base, indexUrl, indexBuild, caches: self.caches });
  mod = m;
  postMessage({ type: "ready", ms: performance.now() - t0, fetchMs: t1 - t0, unpackMs: performance.now() - t1, decoder });
}

function remove(path) {
  const w = fs.walk(path);
  if (w && w[0] && w[2]) w[0].dir.delete(w[1]);
}

async function ensure(config) {
  if (!packages) return { ok: false, text: "the compiler is not loaded" };
  return index ? packages.ensure(config) : { ok: true };
}

async function compile({ id, main, files }) {
  if (files["elm.json"] !== undefined) {
    const p = await ensure(files["elm.json"]);
    if (!p.ok) { postMessage({ type: "result", id, ok: false, ms: 0, js: null, report: null, text: p.text }); return; }
  }
  for (const p of written) remove("/" + p);
  remove("/main.js");
  written = Object.keys(files).filter((p) => p !== "elm.json");
  for (const [p, text] of Object.entries(files)) {
    // PG-5: elm.json is written only when it changed (its time says whether elm-stuff is still good), and never removed
    if (p === "elm.json") { const old = fs.readFile("/elm.json"); if (old && dec.decode(old) === text) continue; }
    fs.writeFile("/" + p, enc.encode(text));
  }
  const w = new Wasi({ fs, args: ["ficus", "make", main, "--output=main.js", "--report=json"], env: { ELM_HOME: "/elm-home", HOME: "/", PATH: "/" } });
  const inst = await WebAssembly.instantiate(mod, { wasi_snapshot_preview1: w.imports });
  const t = performance.now();
  let code, trap = null;
  try { code = w.start(inst); } catch (e) { trap = String(e && e.message || e); }
  const ms = performance.now() - t;
  const out = (w.stderr + w.stdout).trim();
  let report = null;
  if (out.startsWith("{")) try { report = JSON.parse(out); } catch (e) {}
  const js = code === 0 ? fs.readFile("/main.js") : null;
  if (trap) remove("/elm-stuff");   // a trapped compile may leave elm-stuff half written: the next compile starts the project afresh
  postMessage({ type: "result", id, ok: code === 0 && !!js, ms, js: js ? dec.decode(js) : null, report,
                text: trap ? "The compiler trapped: " + trap + (out ? "\n" + out : "") : out });
}

let queue = Promise.resolve();
onmessage = (e) => {
  const msg = e.data;
  queue = queue.then(async () => {
    try {
      if (msg.type === "init") await init(msg);
      else if (msg.type === "compile") await compile(msg);
      else if (msg.type === "packages") { const p = await ensure(msg.config); postMessage({ type: "result", id: msg.id, ok: p.ok, text: p.text || "" }); }
    } catch (err) {
      postMessage(msg.type === "init" ? { type: "failed", message: String(err && err.message || err) }
                                      : { type: "result", id: msg.id, ok: false, ms: 0, js: null, report: null, text: String(err && err.stack || err) });
    }
  });
};
