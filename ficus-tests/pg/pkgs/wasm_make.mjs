// wasm_make.mjs (PG-5b): the WASM compiler under node as the online page runs it, for run.py. Per case a fresh file system from
// the page's home-prebuilt.tar, the package bundles loaded by the page's own pkgstore.mjs (its `get` reads files instead of
// fetching), then `ficus make`.
//   node wasm_make.mjs --wasm ficus.wasm --bundle BUNDLE --cases cases.json --out DIR [--stack BYTES]
// cases.json: [{id, elmjson (text), main (text)}]. Writes DIR/<id>.js and prints one JSON line per case
// {id, exit, ms, stack, fetched, said}.
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL, fileURLToPath } from "node:url";
import { MemFS, Wasi } from "../../../ficus-tools/pg/web/pg_wasi.mjs";
import { PackageStore } from "../../../ficus-tools/pg/page/js/pkgstore.mjs";

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const stack = +opt("--stack", 0), out = opt("--out"), bundle = path.resolve(opt("--bundle"));
const mod = await WebAssembly.compile(fs.readFileSync(opt("--wasm")));
const home = new Uint8Array(fs.readFileSync(path.join(bundle, "home-prebuilt.tar")));
const indexUrl = pathToFileURL(path.join(bundle, "pkg", "index.json")).href;
const base = JSON.parse(fs.readFileSync(path.join(bundle, "pkg", "index.json"), "utf8")).base;
const get = async (url) => new Uint8Array(fs.readFileSync(fileURLToPath(url.split("?")[0])));
const enc = new TextEncoder();
fs.mkdirSync(out, { recursive: true });

for (const c of JSON.parse(fs.readFileSync(opt("--cases"), "utf8"))) {
  const m = new MemFS();
  m.untar(home, "/elm-home");
  const loaded = await new PackageStore({ fs: m, base, indexUrl, get }).ensure(c.elmjson);
  if (!loaded.ok) { console.log(JSON.stringify({ id: c.id, exit: "packages", said: loaded.text })); continue; }
  m.writeFile("/elm.json", enc.encode(c.elmjson));
  m.writeFile("/src/Main.elm", enc.encode(c.main));
  const w = new Wasi({ fs: m, args: ["ficus", "make", "src/Main.elm", "--output=main.js"], env: { ELM_HOME: "/elm-home", HOME: "/", PATH: "/" } });
  const inst = await WebAssembly.instantiate(mod, { wasi_snapshot_preview1: w.imports });
  const t = performance.now();
  let code;
  try { code = w.start(inst); } catch (e) { code = "trap: " + (e && e.message); }
  let used = null;
  if (stack) { const b = new Uint8Array(inst.exports.memory.buffer, 0, stack); let i = 0; while (i < stack && b[i] === 0) i++; used = stack - i; }
  const js = m.readFile("/main.js");
  if (js) fs.writeFileSync(path.join(out, c.id + ".js"), js);
  console.log(JSON.stringify({ id: c.id, exit: code, ms: Math.round(performance.now() - t), stack: used, fetched: loaded.fetched,
                               said: code === 0 ? "" : (w.stderr + w.stdout).slice(-1500) }));
}
