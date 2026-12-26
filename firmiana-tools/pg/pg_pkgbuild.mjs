// pg_pkgbuild.mjs (PG-5b): the artifacts of every curated package, built by the WASM compiler that will read them.
//   node pg_pkgbuild.mjs --wasm fmn.wasm --home ELM_HOME --jobs jobs.json --out DIR [--stack BYTES]
// ELM_HOME (on disk) has the packages' sources and registry.dat (pg_pkgsrc.make_home); jobs.json is
// [{name, version, elmjson}] in dependency order, elmjson an application that depends on exactly that package's closure.
// One in-memory file system for all: each job is a compile of an empty program, so it builds that package (the ones before it
// are read from their artifacts). Writes DIR/<name>/<version>/artifacts-firmiana.dat and prints one JSON line per package
// {name, ok, ms, stack, said}; a package whose dependency failed fails too. Exit 1 when any failed.
import fs from "node:fs";
import path from "node:path";
import { MemFS, Wasi } from "./web/pg_wasi.mjs";

const a = process.argv.slice(2), opt = (k, d) => { const i = a.indexOf(k); return i < 0 ? d : a[i + 1]; };
const stack = +opt("--stack", 0), out = opt("--out");
const MAIN = `module Main exposing (main)


main : Program () () ()
main =
    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }
`;

const m = new MemFS();
(function load(dir, rel) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name), r = rel + "/" + e.name;
    if (e.isDirectory()) { m.mkdirp(r.split("/").filter(Boolean)); load(p, r); }
    else if (e.isFile()) m.writeFile(r, new Uint8Array(fs.readFileSync(p)));
  }
})(opt("--home"), "/elm-home");

function remove(p) { const w = m.walk(p); if (w && w[0] && w[2]) w[0].dir.delete(w[1]); }
const enc = new TextEncoder();
const mod = await WebAssembly.compile(fs.readFileSync(opt("--wasm")));
m.writeFile("/src/Main.elm", enc.encode(MAIN));

let failed = 0;
for (const job of JSON.parse(fs.readFileSync(opt("--jobs"), "utf8"))) {
  remove("/elm-stuff");
  remove("/main.js");
  m.writeFile("/elm.json", enc.encode(JSON.stringify(job.elmjson, null, 4)));
  const w = new Wasi({ fs: m, args: ["fmn", "make", "src/Main.elm", "--output=main.js"], env: { ELM_HOME: "/elm-home", HOME: "/", PATH: "/" } });
  const inst = await WebAssembly.instantiate(mod, { wasi_snapshot_preview1: w.imports });
  const t = performance.now();
  let code;
  try { code = w.start(inst); } catch (e) { code = "trap: " + (e && e.message); }
  let used = null;
  if (stack) { const b = new Uint8Array(inst.exports.memory.buffer, 0, stack); let i = 0; while (i < stack && b[i] === 0) i++; used = stack - i; }
  const art = m.readFile("/elm-home/0.19.3/packages/" + job.name + "/" + job.version + "/artifacts-firmiana.dat");
  const ok = code === 0 && !!art;
  if (ok) {
    const dir = path.join(out, job.name, job.version);
    fs.mkdirSync(dir, { recursive: true });
    fs.writeFileSync(path.join(dir, "artifacts-firmiana.dat"), art);
  } else failed++;
  console.log(JSON.stringify({ name: job.name, ok, ms: Math.round(performance.now() - t), stack: used,
                               said: ok ? "" : "exit " + code + ": " + (w.stderr + w.stdout).slice(-1500) }));
}
process.exit(failed ? 1 : 0);
