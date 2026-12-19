// pg_bench.mjs (PG-MEASURE): the measurement that run_node.mjs (node) and bench.html (browsers) share, the same steps as
// ../pg_native.py: per run, on a fresh in-memory file system with the home tar at /elm-home and the counter at /,
//   cold        make (the packages are built unless the home has their artifacts)
//   warm        make again (main.js removed)
//   edit        Main.elm with a comment added: Main compiled again
//   edit_error  Main.elm replaced by the type error
//   error       the type error on a fresh file system
// Each make is a fresh instance of the compiled module (a WASI command). Returns {mode: [run, ...]} with instantiate_ms, make_ms,
// exit, peak_mb (the linear memory at the end: it never shrinks), the text written (stdout + stderr), and main.js of cold and warm.
import { MemFS, Wasi } from "./pg_wasi.mjs";

export const MODES = ["cold", "warm", "edit", "edit_error", "error"];

export async function bench(mod, { home, app, apperr, runs = 3, now = () => performance.now() }) {
  const fresh = (project) => { const m = new MemFS(); m.untar(home, "/elm-home"); m.untar(project, "/"); return m; };
  const errMain = new MemFS(); errMain.untar(apperr, "/");
  const errSource = errMain.readFile("/src/Main.elm");
  const once = async (m) => {
    const w = new Wasi({ fs: m, args: ["ficus", "make", "src/Main.elm", "--output=main.js"], env: { ELM_HOME: "/elm-home", HOME: "/", PATH: "/" } });
    const a = now();
    const inst = await WebAssembly.instantiate(mod, { wasi_snapshot_preview1: w.imports });
    const b = now();
    let code;
    try { code = w.start(inst); } catch (e) { code = "trap: " + (e && e.message); }
    const c = now();
    const js = m.readFile("/main.js");
    if (js) m.walk("/main.js")[0].dir.delete("main.js");
    return { instantiate_ms: +(b - a).toFixed(1), make_ms: +(c - b).toFixed(1), exit: code, peak_mb: +(inst.exports.memory.buffer.byteLength / 1048576).toFixed(1),
             said: w.stdout + w.stderr, missing: w.missing, js };
  };
  const out = Object.fromEntries(MODES.map((k) => [k, []]));
  for (let i = 0; i < runs; i++) {
    const m = fresh(app);
    out.cold.push(await once(m));
    out.warm.push(await once(m));
    const src = m.readFile("/src/Main.elm");
    m.writeFile("/src/Main.elm", new Uint8Array([...src, ...new TextEncoder().encode("\n-- edited " + i + "\n")]));
    out.edit.push(await once(m));
    m.writeFile("/src/Main.elm", errSource.slice());
    out.edit_error.push(await once(m));
    out.error.push(await once(fresh(apperr)));
  }
  return out;
}

export function summary(out) {
  const med = (xs) => xs.slice().sort((x, y) => x - y)[Math.floor(xs.length / 2)];
  return Object.fromEntries(Object.entries(out).map(([k, rs]) => [k, { median_ms: med(rs.map((r) => r.make_ms)), median_instantiate_ms: med(rs.map((r) => r.instantiate_ms)),
    peak_mb: Math.max(...rs.map((r) => r.peak_mb)), exits: rs.map((r) => r.exit) }]));
}
