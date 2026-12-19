// glue.mjs (PG-2): starts the Elm page (page.js, compiled from src/Main.elm) and does what Elm leaves to JS: the compile
// backend (backend.mjs), the output frame (run.mjs), share links (share.mjs), Ctrl+Enter outside the editor.
// window.pg holds what the browser test reads (ficus-tools/pg/page/test/pg_page_test.mjs): times, the frame's text, results.
import { BACKENDS, makeBackend } from "./backend.mjs";
import { encode, decode } from "./share.mjs";
import { run } from "./run.mjs";

const t0 = performance.now();
const q = new URLSearchParams(location.search);
const getJson = async (u) => (await fetch(u)).json();
const [manifest, index] = await Promise.all([getJson("manifest.json"), getJson("examples/index.json")]);
const examples = await Promise.all(index.map(async (e) => ({
  id: e.id, title: e.title, ext: e.file.split(".").pop(), source: await (await fetch("examples/" + e.file)).text(),
})));
const initial = await decode(location.hash);

const app = Elm.Main.init({ node: document.getElementById("page"), flags: { examples, initial, backends: BACKENDS } });
const send = (m) => app.ports.fromJs.send(m);
const frame = () => document.getElementById("output");
const pg = (window.pg = { times: { glue: t0, elm: performance.now() }, output: "", outputs: 0, results: [], errors: [], manifest });

let backend = null;
async function start(id) {
  if (backend) backend.stop();
  const b = (backend = makeBackend(id, { manifest, local: q.get("local"), token: q.get("token") }));
  const t = performance.now();
  try {
    const r = await b.init((loaded, total) => b === backend && send({ kind: "progress", loaded, total }));
    if (b !== backend) return;
    pg.times.ready = performance.now();
    pg.times.readyMs = performance.now() - t;
    pg.ready = r;
    send({ kind: "ready", ms: performance.now() - t, backend: id });
  } catch (e) {
    if (b === backend) send({ kind: "failed", message: String(e && e.message || e) });
  }
}

app.ports.toJs.subscribe(async (m) => {
  if (m.kind === "compile") {
    const b = backend;
    const r = await b.compile({ main: m.main, files: { [m.main]: m.source } });
    if (b !== backend) return;
    if (r.ok) run(frame(), r.js);
    pg.results.push({ main: m.main, ok: r.ok, ms: r.ms, totalMs: r.totalMs, jsBytes: r.js ? r.js.length : 0, text: r.ok ? "" : String(r.text || "").slice(0, 2000), at: performance.now() });
    send({ kind: "result", ok: r.ok, ms: r.ms, totalMs: r.totalMs, report: r.report, text: r.text || "" });
  } else if (m.kind === "share") {
    const ext = m.main.split(".").pop();
    history.replaceState(null, "", location.pathname + location.search + (await encode(m.source, ext)));
    if (navigator.clipboard) navigator.clipboard.writeText(location.href).catch(() => {});
    send({ kind: "shared", url: location.href });
  } else if (m.kind === "backend") {
    start(m.id);
  }
});

window.addEventListener("message", (e) => {
  const f = frame();
  if (!f || e.source !== f.contentWindow || !e.data) return;
  const d = e.data;
  if (d.pg === "output") { pg.output = String(d.text); pg.outputs++; }
  else if (d.pg === "error") { pg.errors.push(String(d.message)); send({ kind: "runtime", message: String(d.message) }); }
  else if (d.pg === "console") send({ kind: "console", text: String(d.text) });
});

document.addEventListener("keydown", (e) => {
  if ((e.ctrlKey || e.metaKey) && e.key === "Enter" && !e.defaultPrevented) { e.preventDefault(); send({ kind: "compileKey" }); }
});

window.addEventListener("hashchange", async () => {
  const p = await decode(location.hash);
  if (p) send({ kind: "load", source: p.source, ext: p.ext });
});

start(BACKENDS[0].id);
