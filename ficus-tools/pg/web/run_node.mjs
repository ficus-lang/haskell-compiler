// run_node.mjs (PG-MEASURE): the WASM compiler under node with the in-memory file system of pg_wasi.mjs, as a browser would run it.
//   node run_node.mjs --wasm ficus.wasm --home home.tar --project DIR [--out DIR] [--runs 3] [--warm] [--file src/Main.elm]
// --home: a tar of an ELM_HOME (pg_bundle.py), unpacked at /elm-home. The project's files go to the root "/".
// Each run: a fresh file system (cold) unless --warm, then the same file system for a first run (not timed) and the timed runs.
// Printed as JSON: compile (WebAssembly.compile, ms), and per run instantiate and make (ms), exit code, peak linear memory (MB),
// stdout+stderr; main.js of the last run is written to --out.
import fs from "node:fs";
import path from "node:path";
import { MemFS, Wasi } from "./pg_wasi.mjs";

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const wasmPath = opt("--wasm"), home = opt("--home"), project = opt("--project"), outDir = opt("--out");
const runs = +opt("--runs", 3), warm = a.includes("--warm"), file = opt("--file", "src/Main.elm");

function load(fsys, dir, at) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) { if (e.name !== "elm-stuff") load(fsys, p, at + e.name + "/"); }
    else fsys.writeFile(at + e.name, new Uint8Array(fs.readFileSync(p)));
  }
}
function fresh() {
  const m = new MemFS();
  if (home) m.untar(new Uint8Array(fs.readFileSync(home)), "/elm-home");
  load(m, project, "/");
  return m;
}

const t0 = performance.now();
const mod = await WebAssembly.compile(fs.readFileSync(wasmPath));
const compileMs = performance.now() - t0;

async function once(m) {
  const wasi = new Wasi({ fs: m, args: ["ficus", "make", file, "--output=main.js"], env: { ELM_HOME: "/elm-home", HOME: "/", PATH: "/" } });
  const t1 = performance.now();
  const inst = await WebAssembly.instantiate(mod, { wasi_snapshot_preview1: wasi.imports });
  const t2 = performance.now();
  const code = wasi.start(inst);
  const t3 = performance.now();
  return { instantiate_ms: +(t2 - t1).toFixed(1), make_ms: +(t3 - t2).toFixed(1), exit: code,
           peak_mb: +(inst.exports.memory.buffer.byteLength / 1048576).toFixed(1), calls: wasi.calls, missing: wasi.missing,
           said: (wasi.stdout + wasi.stderr).slice(0, 4000), js: m.readFile("/main.js") };
}

const results = [];
let shared = warm ? fresh() : null;
if (warm) await once(shared);
for (let i = 0; i < runs; i++) {
  const m = shared || fresh();
  if (warm) m.walk("/main.js") && m.walk("/main.js")[0].dir.delete("main.js");
  results.push(await once(m));
}
const last = results[results.length - 1];
if (outDir && last.js) { fs.mkdirSync(outDir, { recursive: true }); fs.writeFileSync(path.join(outDir, "main.js"), last.js); }
for (const r of results) delete r.js;
const med = (k) => results.map((r) => r[k]).sort((x, y) => x - y)[Math.floor(results.length / 2)];
console.log(JSON.stringify({ compile_ms: +compileMs.toFixed(1), median_make_ms: med("make_ms"), median_instantiate_ms: med("instantiate_ms"),
                             rss_mb: +(process.memoryUsage().rss / 1048576).toFixed(1), runs: results }, null, 1));
