// backend.mjs (PG-2): the one compile interface of the playground and its two backends.
//   const b = makeBackend(id, options); await b.init(onProgress) -> {ms}; await b.compile(request) -> result
//   await b.packages(elmJsonText) -> {ok, text}   PG-5b, the worker only: load the package bundles that elm.json needs
//   request {main: "src/Main.elm", files: {"src/Main.elm": text}}
//   result  {ok, ms, totalMs, js, report, text}: js the compiled program when ok; report the --report=json object or null;
//           text what the compiler said otherwise; ms the compiler's own time, totalMs with the round trip.
// "worker": the WASM compiler in compile_worker.mjs (this slice). "local": a compiler server on this machine (PG-3 builds it):
// POST {url}/compile with the request as JSON and the header Authorization: Bearer {token}, answer = the result as JSON;
// GET {url}/health answers 200 when it is up. url and token come from the page's query (?local=URL&token=T), or under
// `ficus playground` from the page's own address (glue.mjs).

export const BACKENDS = [
  { id: "worker", title: "in this browser (WASM)" },
  { id: "local", title: "local server (PG-3)" },
];

export function makeBackend(id, opts) {
  return id === "local" ? new LocalBackend(opts) : new WorkerBackend(opts);
}

class WorkerBackend {
  constructor({ manifest }) { this.manifest = manifest; this.waiting = new Map(); this.next = 1; }

  init(onProgress) {
    const m = this.manifest;
    this.worker = new Worker(new URL("./compile_worker.mjs", import.meta.url), { type: "module" });
    return new Promise((resolve, reject) => {
      this.worker.onmessage = (e) => {
        const d = e.data;
        if (d.type === "progress") onProgress(d.loaded, d.total);
        else if (d.type === "ready") resolve(d);
        else if (d.type === "failed") reject(new Error(d.message));
        else if (d.type === "result") { const f = this.waiting.get(d.id); this.waiting.delete(d.id); if (f) f(d); }
      };
      this.worker.onerror = (e) => reject(new Error(e.message || "the worker did not start"));
      const abs = (u) => new URL(u, location.href).href;   // the worker resolves against its own URL (js/)
      this.worker.postMessage({ type: "init", wasm: abs(m.wasm), wasmBytes: m.wasmBytes, home: abs(m.home), project: abs(m.project),
                                base: m.base, index: m.packages ? abs(m.packages) : null, indexBuild: m.packagesBuild,
                                // PG-7, tests only: ?pgtest-decoder=bundled acts as if the browser had no DecompressionStream("brotli")
                                bundledDecoder: new URLSearchParams(location.search).get("pgtest-decoder") === "bundled" });
    });
  }

  compile(req) {
    const t = performance.now();
    return this.ask({ type: "compile", main: req.main, files: req.files }).then((d) => ({ ...d, totalMs: performance.now() - t }));
  }

  packages(config) { return this.ask({ type: "packages", config }); }

  ask(message) {
    const id = this.next++;
    return new Promise((resolve) => {
      this.waiting.set(id, resolve);
      this.worker.postMessage({ ...message, id });
    });
  }

  stop() {
    if (this.worker) this.worker.terminate();
    for (const f of this.waiting.values()) f({ ok: false, ms: 0, js: null, report: null, text: "the compiler was stopped" });
    this.waiting.clear();
  }
}

class LocalBackend {
  constructor({ local, token }) { this.url = (local || "http://127.0.0.1:8017").replace(/\/$/, ""); this.token = token || ""; }

  async init(onProgress) {
    const t = performance.now();
    onProgress(0, 0);
    let r;
    try { r = await fetch(this.url + "/health", { headers: { Authorization: "Bearer " + this.token } }); }
    catch (e) { throw new Error("no local compiler server at " + this.url + " (PG-3)"); }
    if (!r.ok) throw new Error("the local server at " + this.url + " answered " + r.status);
    return { ms: performance.now() - t };
  }

  async compile(req) {
    const t = performance.now();
    try {
      // PG-3's server takes the modules as a list of paths below src/
      const modules = Object.entries(req.files).map(([path, source]) => ({ path: path.replace(/^src\//, ""), source }));
      const r = await fetch(this.url + "/compile", {
        method: "POST", headers: { "Content-Type": "application/json", Authorization: "Bearer " + this.token },
        body: JSON.stringify({ main: req.main, modules }),
      });
      if (r.status !== 200) throw new Error("the server answered " + r.status);
      const d = await r.json();
      return { ...d, totalMs: performance.now() - t };
    } catch (e) {
      return { ok: false, ms: 0, totalMs: performance.now() - t, js: null, report: null, text: "local server: " + (e && e.message || e) };
    }
  }

  stop() {}
}
