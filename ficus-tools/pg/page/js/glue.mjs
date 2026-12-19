// glue.mjs (PG-2, PG-2b): starts the Elm page (page.js, compiled from src/Main.elm) and does what Elm leaves to JS: the compile
// backend (backend.mjs), the output frame (run.mjs), share links (share.mjs), the store (store.mjs: IndexedDB), Download and
// Open (files.mjs, zip.mjs), Ctrl+Enter outside the editor, and a save when the page is hidden (visibilitychange, pagehide).
// The Elm page decides what is saved and when; see the port messages in src/Main.elm.
// window.pg holds what the browser test reads (ficus-tools/pg/page/test/pg_page_test.mjs): times, the frame's text, results.
import { BACKENDS, makeBackend } from "./backend.mjs";
import { encodeProject, decode } from "./share.mjs";
import { run } from "./run.mjs";
import { openStore } from "./store.mjs";
import { projectZip, zipName, download, openFiles } from "./files.mjs";

const t0 = performance.now();
const q = new URLSearchParams(location.search);
const getJson = async (u) => (await fetch(u)).json();
const [manifest, index] = await Promise.all([getJson("manifest.json"), getJson("examples/index.json")]);
const examples = await Promise.all(index.map(async (e) => ({
  id: e.id, title: e.title, ext: e.file.split(".").pop(), source: await (await fetch("examples/" + e.file)).text(),
})));

// the store: what was saved, or why nothing can be
let store = null, stored = null;
const storage = { available: false, reason: "", persisted: false };
try {
  store = await openStore();
  const all = await store.loadAll();
  stored = all.projects.length ? all : null;
  storage.available = true;
  if (navigator.storage && navigator.storage.persisted) storage.persisted = await navigator.storage.persisted().catch(() => false);
} catch (e) {
  store = null;
  storage.reason = "this browser keeps no storage for the page: " + String(e && e.message || e);
}

// a share link opens as a new project; the fragment is then dropped, so a reload shows the saved work, not a second copy
const shared = await decode(location.hash);
if (shared) history.replaceState(null, "", location.pathname + location.search);

const app = Elm.Main.init({
  node: document.getElementById("page"),
  flags: { examples, backends: BACKENDS, now: Date.now(), tz: -new Date().getTimezoneOffset(), storage, stored, shared },
});
const send = (m) => app.ports.fromJs.send(m);
const frame = () => document.getElementById("output");
const pg = (window.pg = { times: { glue: t0, elm: performance.now() }, output: "", outputs: 0, results: [], errors: [], manifest,
                          storage, store, saves: 0, saveErrors: [], persist: null, lastZip: null });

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

// navigator.storage.persist() once, after the first save; the answer goes to the status line
let persistAsked = false;
async function askPersist() {
  if (persistAsked || !navigator.storage || !navigator.storage.persist) return;
  persistAsked = true;
  let granted = false;
  try { granted = (await navigator.storage.persisted()) || (await navigator.storage.persist()); } catch (e) {}
  pg.persist = granted;
  send({ kind: "storage", persisted: granted });
}

let elmJson = null;
async function theElmJson() {
  if (elmJson === null) elmJson = await (await fetch("bundle/elm.json")).text();
  return elmJson;
}

const noStore = { ok: false, error: () => storage.reason || "no storage" };
const handlers = {
  async compile(m) {
    const b = backend;
    const r = await b.compile({ main: m.main, files: m.files });
    if (b !== backend) return;
    if (r.ok) run(frame(), r.js);
    pg.results.push({ main: m.main, files: Object.keys(m.files), ok: r.ok, ms: r.ms, totalMs: r.totalMs, jsBytes: r.js ? r.js.length : 0,
                      text: r.ok ? "" : String(r.text || "").slice(0, 2000), at: performance.now() });
    send({ kind: "result", ok: r.ok, ms: r.ms, totalMs: r.totalMs, report: r.report, text: r.text || "" });
  },
  async share(m) {
    const url = location.origin + location.pathname + location.search + (await encodeProject(m.project));
    if (navigator.clipboard) navigator.clipboard.writeText(url).catch(() => {});
    send({ kind: "shared", url });
  },
  backend(m) { start(m.id); },
  async save(m) {
    if (!store) { send({ kind: "saved", ok: false, error: noStore.error() }); return; }
    const r = await store.save(m.project, m.snapshot, m.drop);
    if (r.ok) { pg.saves++; pg.lastSave = { at: Date.now(), project: m.project.id, snapshot: !!m.snapshot }; askPersist(); }
    else pg.saveErrors.push(r.error);
    send({ kind: "saved", ...r });
  },
  async setLast(m) { if (store) await store.setLast(m.id); },
  async deleteProject(m) { if (store) await store.deleteProject(m.id); },
  async listHistory(m) { send({ kind: "history", id: m.id, items: store ? await store.history(m.id).catch(() => []) : [] }); },
  async loadSnapshot(m) {
    const s = store && (await store.snapshot(m.id, m.at).catch(() => null));
    if (s) send({ kind: "snapshot", id: m.id, at: s.at, modules: s.modules });
  },
  async dropSnapshots(m) { if (store) await store.dropSnapshots(m.id, m.drop); },
  async download(m) {
    const bytes = await projectZip(m.project, await theElmJson()), name = zipName(m.project);
    pg.lastZip = { name, bytes };
    download(name, bytes);
  },
};

app.ports.toJs.subscribe((m) => {
  const h = handlers[m.kind];
  if (h) Promise.resolve(h(m)).catch((e) => console.error("playground:", m.kind, e));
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

// a save before the page goes away or into the background (Elm answers with a save port message at once)
document.addEventListener("visibilitychange", () => { if (document.visibilityState === "hidden") send({ kind: "flush" }); });
window.addEventListener("pagehide", () => send({ kind: "flush" }));

async function openPicked(files) {
  try { send({ kind: "opened", ...(await openFiles(files)) }); }
  catch (e) { send({ kind: "openFailed", message: String(e && e.message || e) }); }
}
document.addEventListener("change", (e) => {
  if (e.target && e.target.id === "open-file") { const fs = [...e.target.files]; e.target.value = ""; openPicked(fs); }
});
document.addEventListener("dragover", (e) => { if (e.dataTransfer && [...e.dataTransfer.types].includes("Files")) e.preventDefault(); });
document.addEventListener("drop", (e) => {
  if (e.dataTransfer && e.dataTransfer.files.length) { e.preventDefault(); openPicked(e.dataTransfer.files); }
});

window.addEventListener("hashchange", async () => {
  const p = await decode(location.hash);
  if (p) { history.replaceState(null, "", location.pathname + location.search); send({ kind: "load", ...p }); }
});

start(BACKENDS[0].id);
