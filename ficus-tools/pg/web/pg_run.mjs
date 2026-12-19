// pg_run.mjs (PG-1): one program compiled by the WASM compiler under node, on the in-memory file system of pg_wasi.mjs, as the
// playground runs it. Used by ../pg_check.py and ../build.sh.
//   node pg_run.mjs --wasm ficus.wasm --home DIR --proj DIR --main src/Main.elm --out DIR [--stack BYTES] [--modes cold,prebuilt]
//                   [--save-home DIR]
// DIR of --home is an ELM_HOME on disk (put at /elm-home), DIR of --proj a project (put at /). Modes, each a fresh instance:
//   cold      the project and the home as given (packages without artifacts are built)
//   prebuilt  a fresh copy of the project with the home that `cold` left (the packages are prebuilt)
// --out gets MODE.js (main.js, when written) and MODE.txt (stdout + stderr). --save-home writes the home that `cold` left to disk
// (build.sh: the prebuilt package bundle). --stack BYTES: the linker stack size of the build (--stack-first: the stack is the
// bytes [0, BYTES) of linear memory and starts zeroed), to report how much of it a run used (the lowest byte written, a lower bound).
// Prints one JSON object: per mode exit, ms, linear_mb (linear memory at the end: it never shrinks), stack_used (bytes), said.
import fs from "node:fs";
import path from "node:path";
import { MemFS, Wasi } from "./pg_wasi.mjs";

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const stack = +opt("--stack", 0), outDir = opt("--out"), main = opt("--main", "src/Main.elm");

function load(m, dir, at) {
  const walk = (d, rel) => {
    for (const e of fs.readdirSync(d, { withFileTypes: true })) {
      const p = path.join(d, e.name), r = rel + "/" + e.name;
      if (e.isDirectory()) { m.mkdirp(r.split("/").filter(Boolean)); walk(p, r); }
      else if (e.isFile()) m.writeFile(r, new Uint8Array(fs.readFileSync(p)));
    }
  };
  walk(dir, at === "/" ? "" : at);
}

function stackUsed(mem) {
  if (!stack) return null;
  const b = new Uint8Array(mem.buffer, 0, stack);
  let i = 0;
  while (i < stack && b[i] === 0) i++;
  return stack - i;
}

const mod = await WebAssembly.compile(fs.readFileSync(opt("--wasm")));

async function once(m) {
  const w = new Wasi({ fs: m, args: ["ficus", "make", main, "--output=main.js"], env: { ELM_HOME: "/elm-home", HOME: "/", PATH: "/" } });
  const inst = await WebAssembly.instantiate(mod, { wasi_snapshot_preview1: w.imports });
  const t = performance.now();
  let code;
  try { code = w.start(inst); } catch (e) { code = "trap: " + (e && e.message); }
  const ms = +(performance.now() - t).toFixed(1);
  const js = m.readFile("/main.js");
  return { exit: code, ms, linear_mb: +(inst.exports.memory.buffer.byteLength / 1048576).toFixed(1), stack_used: stackUsed(inst.exports.memory),
           said: w.stdout + w.stderr, missing: w.missing, js };
}

const fresh = (homeFrom) => {
  const m = new MemFS();
  if (homeFrom) for (const [p, bytes] of homeFrom.files("/elm-home")) m.writeFile(p, bytes.slice());
  else load(m, opt("--home"), "/elm-home");
  load(m, opt("--proj"), "/");
  return m;
};

const report = {};
let afterCold = null;
for (const mode of opt("--modes", "cold,prebuilt").split(",")) {
  const m = mode === "cold" ? fresh(null) : fresh(afterCold);
  const r = await once(m);
  if (mode === "cold") afterCold = m;
  if (outDir) {
    fs.mkdirSync(outDir, { recursive: true });
    if (r.js) fs.writeFileSync(path.join(outDir, mode + ".js"), r.js);
    fs.writeFileSync(path.join(outDir, mode + ".txt"), r.said);
  }
  delete r.js;
  report[mode] = r;
}
const save = opt("--save-home");
if (save && afterCold)
  for (const [p, bytes] of afterCold.files("/elm-home")) {
    const f = path.join(save, p.slice("/elm-home".length));
    fs.mkdirSync(path.dirname(f), { recursive: true });
    fs.writeFileSync(f, bytes);
  }
report.rss_mb = +(process.memoryUsage().rss / 1048576).toFixed(1);
console.log(JSON.stringify(report));
