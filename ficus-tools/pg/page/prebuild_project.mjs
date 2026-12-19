// prebuild_project.mjs (PG-2): the playground's project bundle with the Ficus overlay modules already compiled.
//   node prebuild_project.mjs --wasm ficus.wasm --home home-prebuilt.tar --app app.tar --out app-prebuilt.tar [--stack BYTES]
// Why: the first compile of a program that imports Vector type-checks the Vector overlay, a recursion about 8,000 wasm frames
// deep (2.05 MB of the wasm stack). node and Firefox run it; Chrome's Web Worker does not ("Maximum call stack size exceeded").
// The overlay's artifacts in elm-stuff are reused by every later compile (a Vector program then needs about 270 KB), so this
// compiles one program that imports every overlay the JS target has (FileSystem needs elm/bytes: not in the home), removes
// it, and tars the project (elm.json, elm-stuff) in modification-time order, so that untar (MemFS.untar, files made in tar
// order) keeps every artifact newer than its source. Then checks the tar: on a fresh file system, the vector example compiles
// with less than 1 MB of stack (when --stack gives the build's stack size). Exit 1 when a step fails.
import fs from "node:fs";
import { MemFS, Wasi } from "../web/pg_wasi.mjs";

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const stack = +opt("--stack", 0);
const OVERLAYS = ["Bitwise64", "Cli", "Clock", "Concurrent", "Console", "Float32", "Float64", "Int8", "Int16", "Int32", "Int64", "Io",
  "Iter", "LList", "Lazy", "Step", "Vector", "Word8", "Word16", "Word32", "Word64"];
const program = "module Main exposing (main)\n\nimport Html exposing (text)\n" + OVERLAYS.map((m) => "import " + m + "\n").join("") +
  "\n\nmain =\n    text \"overlays\"\n";

const mod = await WebAssembly.compile(fs.readFileSync(opt("--wasm")));
const home = new Uint8Array(fs.readFileSync(opt("--home"))), app = new Uint8Array(fs.readFileSync(opt("--app")));

function remove(m, p) { const w = m.walk(p); if (w && w[0] && w[2]) w[0].dir.delete(w[1]); }

async function make(m, main) {
  const w = new Wasi({ fs: m, args: ["ficus", "make", main, "--output=main.js", "--report=json"], env: { ELM_HOME: "/elm-home", HOME: "/", PATH: "/" } });
  const inst = await WebAssembly.instantiate(mod, { wasi_snapshot_preview1: w.imports });
  const t = performance.now();
  let code;
  try { code = w.start(inst); } catch (e) { code = "trap: " + e.message; }
  let used = null;
  if (stack) { const b = new Uint8Array(inst.exports.memory.buffer, 0, stack); let i = 0; while (i < stack && b[i] === 0) i++; used = stack - i; }
  return { code, ms: Math.round(performance.now() - t), used, said: (w.stdout + w.stderr).slice(0, 2000) };
}

// [path, node] of every file below the root except /elm-home
function* files(node, path) {
  for (const [k, v] of node.dir) {
    const p = path + "/" + k;
    if (p === "/elm-home") continue;
    if (v.dir) yield* files(v, p); else yield [p.slice(1), v];
  }
}

// ustar, each file after a pax header (type x) with its exact mtime, which MemFS.untar restores
function tar(entries) {
  const enc = new TextEncoder(), blocks = [];
  const header = (name, prefix, size, type) => {
    const h = new Uint8Array(512), put = (s, o, n) => h.set(enc.encode(s).subarray(0, n), o);
    const oct = (v, n) => v.toString(8).padStart(n - 1, "0") + "\0";
    put(name, 0, 100); put(oct(0o644, 8), 100, 8); put(oct(0, 8), 108, 8); put(oct(0, 8), 116, 8);
    put(oct(size, 12), 124, 12); put(oct(0, 12), 136, 12); put("        ", 148, 8); h[156] = type.charCodeAt(0);
    put("ustar\0", 257, 6); put("00", 263, 2); put(prefix, 345, 155);
    put(oct(h.reduce((s, b) => s + b, 0), 7), 148, 7);
    return h;
  };
  const padded = (bytes) => { const b = new Uint8Array(Math.ceil(bytes.length / 512) * 512); b.set(bytes); return b; };
  for (const [p, node] of entries) {
    let name = p, prefix = "";
    if (name.length > 100) { const i = p.lastIndexOf("/", 155); prefix = p.slice(0, i); name = p.slice(i + 1); }
    const t = node.mtime, rec = " mtime=" + (t / 1000000000n) + "." + String(t % 1000000000n).padStart(9, "0") + "\n";
    let len = rec.length + 2;
    while (String(len).length + rec.length !== len) len = String(len).length + rec.length;
    const pax = enc.encode(len + rec);
    blocks.push(header("PaxHeaders/" + name.slice(0, 88), "", pax.length, "x"), padded(pax));
    blocks.push(header(name, prefix, node.size, "0"), padded(node.data.subarray(0, node.size)));
  }
  blocks.push(new Uint8Array(1024));
  const out = new Uint8Array(blocks.reduce((s, b) => s + b.length, 0));
  let o = 0;
  for (const b of blocks) { out.set(b, o); o += b.length; }
  return out;
}

const m = new MemFS();
m.untar(home, "/elm-home");
m.untar(app, "/");
remove(m, "/src/Main.elm");
m.writeFile("/src/Main.fic", new TextEncoder().encode(program));
const r = await make(m, "src/Main.fic");
console.log("prebuild: overlays compiled: exit " + r.code + ", " + r.ms + " ms, stack " + r.used);
if (r.code !== 0) { console.log(r.said); process.exit(1); }
remove(m, "/src/Main.fic");
remove(m, "/main.js");
const entries = [...files(m.root, "")].sort((x, y) => (x[1].mtime < y[1].mtime ? -1 : x[1].mtime > y[1].mtime ? 1 : 0));
fs.writeFileSync(opt("--out"), tar(entries));
console.log("prebuild: " + opt("--out") + ": " + entries.length + " files");

// the check: a fresh file system from the tars, then the vector example
const v = new MemFS();
v.untar(home, "/elm-home");
v.untar(new Uint8Array(fs.readFileSync(opt("--out"))), "/");
v.writeFile("/src/Main.fic", new Uint8Array(fs.readFileSync(new URL("./examples/vector.fic", import.meta.url))));
const c = await make(v, "src/Main.fic");
const ok = c.code === 0 && (!stack || c.used < 1048576);
console.log("prebuild check: vector.fic exit " + c.code + ", " + c.ms + " ms, stack " + c.used + (ok ? " ok" : " FAIL"));
process.exit(ok ? 0 : 1);
