// run_node.mjs (PG-MEASURE): the WASM compiler under node with the in-memory file system of pg_wasi.mjs, as a browser runs it.
//   node run_node.mjs --wasm ficus.wasm --bundle DIR [--home home-src.tar] [--out DIR] [--runs 3]
// DIR has the tars of pg_bundle.py (the home, app.tar, apperr.tar). Prints JSON: compile_ms (WebAssembly.compile of the bytes
// read), the medians of pg_bench.mjs per mode, node's RSS; --out gets cold.js, warm.js, the texts of the errors and all runs.
import fs from "node:fs";
import path from "node:path";
import { bench, summary } from "./pg_bench.mjs";

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const dir = opt("--bundle"), read = (n) => new Uint8Array(fs.readFileSync(path.join(dir, n)));
const outDir = opt("--out");

const t0 = performance.now();
const mod = await WebAssembly.compile(fs.readFileSync(opt("--wasm")));
const compileMs = +(performance.now() - t0).toFixed(1);
const out = await bench(mod, { home: read(opt("--home", "home-src.tar")), app: read("app.tar"), apperr: read("apperr.tar"), runs: +opt("--runs", 3) });
const report = { compile_ms: compileMs, modes: summary(out), rss_mb: +(process.memoryUsage().rss / 1048576).toFixed(1) };
if (outDir) {
  fs.mkdirSync(outDir, { recursive: true });
  if (out.cold[0].js) fs.writeFileSync(path.join(outDir, "cold.js"), out.cold[0].js);
  if (out.warm[0].js) fs.writeFileSync(path.join(outDir, "warm.js"), out.warm[0].js);
  fs.writeFileSync(path.join(outDir, "error.txt"), out.error[0].said);
  fs.writeFileSync(path.join(outDir, "edit_error.txt"), out.edit_error[0].said);
  for (const rs of Object.values(out)) for (const r of rs) delete r.js;
  fs.writeFileSync(path.join(outDir, "runs.json"), JSON.stringify({ report, runs: out }, null, 1));
}
console.log(JSON.stringify(report, null, 1));
