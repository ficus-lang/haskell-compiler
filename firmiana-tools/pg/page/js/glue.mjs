// glue.mjs (PG-2, PG-2b): starts the Elm page (page.js, compiled from src/Main.elm) and does what Elm leaves to JS: the compile
// backend (backend.mjs), the output frame (run.mjs), share links (share.mjs), the store (store.mjs: IndexedDB), Download and
// Open (files.mjs, zip.mjs), Ctrl+Enter outside the editor, and a save when the page is hidden (visibilitychange, pagehide).
// The Elm page decides what is saved and when; see the port messages in src/Main.elm.
// PG-3: served by `fmn playground` (manifest.json has local: true), the compiler is that server and the project named
// disk:DIR is the folder on disk (disk.mjs), kept in step at every save; IndexedDB stays on as a second copy.
// PG-4: a project is edited in one tab at a time (guard.mjs); the others show it read-only and write nothing of it.
// window.pg holds what the browser test reads (firmiana-tools/pg/page/test/pg_page_test.mjs): times, the frame's text, results.
import { BACKENDS, makeBackend } from "./backend.mjs";
import { encodeProject, decode } from "./share.mjs";
import { run } from "./run.mjs";
import { openStore } from "./store.mjs";
import { projectZip, zipName, download, openFiles } from "./files.mjs";
import { Disk } from "./disk.mjs";
import { Guard } from "./guard.mjs";

const t0 = performance.now();
const q = new URLSearchParams(location.search);
// PG-6b: the online page's manifest is in entry.js, with the hashed names; `fmn playground` serves manifest.json instead.
const entry = window.fmnEntry || null;
async function get(u) {
  const r = await fetch(u);
  if (!r.ok && entry) entry.lost();   // the site was redeployed under this page
  return r;
}
const getJson = async (u) => (await get(u)).json();
const manifest = entry ? entry.manifest : await getJson("manifest.json");
const index = await getJson(manifest.examples || "examples/index.json");
const examples = await Promise.all(index.map(async (e) => ({
  id: e.id, title: e.title, ext: e.file.split(".").pop(), source: await (await get("examples/" + e.file)).text(),
})));
// PG-6b: a failure may be that the site has another build by now
const explain = async (text) => (entry ? entry.explain(text) : text);

// PG-3: the local playground. The token is the first part of the path (/TOKEN/), the API is /TOKEN/api.
const local = !!manifest.local;
const token = local ? location.pathname.split("/")[1] : null;
const apiBase = local ? location.origin + "/" + token + "/api" : null;
const diskId = local ? "disk:" + manifest.dir : null;
let disk = null, diskProject = null, latestConfig = null;
const toElm = [];   // messages for Elm before it starts
if (local) {
  disk = new Disk(apiBase, token,
    (paths) => (app ? send({ kind: "diskChanged", paths }) : toElm.push({ kind: "diskChanged", paths })),
    (error) => app && send({ kind: "saved", ok: false, error: "disk: " + error }));
  diskProject = await disk.load();
}

// PG-4: the two-tab guard. locked and yieldProject are below (they need the page).
const guard = new Guard({ onLocked: (id) => locked(id), onYield: (id) => yieldProject(id) });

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

// a draft written at a flush (below) that the store did not get: the page went away before its IndexedDB write committed
const DRAFT = "firmiana-playground-draft";
let draft = null, draftUsed = null;
try { draft = JSON.parse(localStorage.getItem(DRAFT) || "null"); } catch (e) {}
if (draft && draft.project && local && draft.project.id === diskId) {
  // the folder is the truth for its project: a draft of it never overrides the files (PG-3 note)
  try { localStorage.removeItem(DRAFT); } catch (e) {}
  draft = null;
}
if (draft && draft.project && store && (await guard.mayWrite(draft.project.id))) {   // else: left for the tab that holds it
  const ps = stored ? stored.projects : [], i = ps.findIndex((p) => p.id === draft.project.id);
  draftUsed = false;
  if (i < 0 || ps[i].updated < draft.project.updated) {
    const r = await store.save(draft.project, null, []);
    draftUsed = r.ok;
    if (r.ok) {
      if (i < 0) ps.push(draft.project); else ps[i] = draft.project;
      stored = { projects: ps, last: draft.project.id };
    }
  }
  try { localStorage.removeItem(DRAFT); } catch (e) {}
}

// a share link opens as a new project; the fragment is then dropped, so a reload shows the saved work, not a second copy
const shared = await decode(location.hash);
if (shared) history.replaceState(null, "", location.pathname + location.search);

// the folder's project: the files on disk, with the tab and dates IndexedDB kept of it
if (local) {
  const ps = stored ? stored.projects : [], old = ps.find((p) => p.id === diskId), now = Date.now();
  const modules = diskProject.modules.length ? diskProject.modules : [];
  const entry = modules.find((m) => m.path === "Main.elm" || m.path === "Main.fmn") || modules[0];
  const active = old && modules.some((m) => m.path === old.active) ? old.active : entry ? entry.path : "Main.elm";
  const p = { id: diskId, name: manifest.name || "playground", modules, active, created: old ? old.created : now, updated: now };
  stored = { projects: ps.filter((q) => q.id !== diskId).concat([p]), last: diskId };
}
const backends = local ? [{ id: "local", title: "this computer" }] : BACKENDS;
// PG-5: the project file shown beside the modules: the folder's, else (online) each project's own, by default the bundle's
const defaultConfig = local ? "" : await (await get(manifest.config || "bundle/elm.json")).text();
const configName = local ? disk.configName : "elm.json";
const isConfig = (path) => path === "elm.json" || path === "firmiana.json";
if (local) latestConfig = diskProject.config;

var app = null;
app = Elm.Main.init({
  node: document.getElementById("page"),
  flags: { examples, backends, now: Date.now(), tz: -new Date().getTimezoneOffset(), storage, stored, shared, theme: window.fmnTheme.choice(),
           config: local ? diskProject.config || "" : defaultConfig, configName,
           disk: local ? { id: diskId, dir: manifest.dir } : null },
});
const send = (m) => app.ports.fromJs.send(m);
const frame = () => document.getElementById("output");
const pg = (window.pg = { times: { glue: t0, elm: performance.now() }, output: "", outputs: 0, results: [], errors: [], manifest,
                          storage, store, draftUsed, saves: 0, saveErrors: [], log: [], persist: null, lastZip: null, disk });

let backend = null;
async function start(id) {
  if (backend) backend.stop();
  const b = (backend = makeBackend(id, local ? { manifest, local: apiBase, token } : { manifest, local: q.get("local"), token: q.get("token") }));
  const t = performance.now();
  try {
    const r = await b.init((loaded, total) => b === backend && send({ kind: "progress", loaded, total }));
    if (b !== backend) return;
    pg.times.ready = performance.now();
    pg.times.readyMs = performance.now() - t;
    pg.ready = r;
    send({ kind: "ready", ms: performance.now() - t, backend: id });
  } catch (e) {
    const message = await explain(String(e && e.message || e));
    if (b === backend) send({ kind: "failed", message });
  }
}

// navigator.storage.persist() once, after the first save; the answer goes to the status line
let persistAsked = false;
async function askPersist() {
  if (persistAsked || !navigator.storage || !navigator.storage.persist) return;
  persistAsked = true;
  let granted = false;
  try {
    granted = await navigator.storage.persisted();
    if (!granted) {
      // Firefox asks the user (a door-hanger prompt) and answers only then; Chrome decides at once (site engagement)
      pg.persist = "asking";
      send({ kind: "storage", state: "asking" });
      granted = await navigator.storage.persist();
    }
  } catch (e) {}
  pg.persist = granted ? "persistent" : "best-effort";
  send({ kind: "storage", state: pg.persist });
}

const editor = () => document.querySelector("fmn-editor");

// the lock of the project on show is another tab's: read-only here (the editor at once, the rest through Elm)
function locked(id) {
  const ed = editor();
  if (ed && ed.dataset.project === id) ed.locked = true;
  pg.locked = true;
  send({ kind: "lock", id, locked: true, project: null });
}

// another tab asked for the project: write the text as it is now, then guard.mjs lets the lock go
async function yieldProject(id) {
  const ed = editor();
  if (!latest || latest.id !== id) return;
  let project = latest;
  if (ed && ed.dataset.project === id) {
    ed.locked = true;
    project = withEditor(latest, ed);
  }
  const modules = project.modules;
  if (disk && isConfig(ed && ed.dataset.path)) await disk.saveConfig(ed.text);
  if (disk && id === diskId) await disk.sync(modules);
  if (store && JSON.stringify([modules, project.config]) !== saved.get(id)) {
    const r = await store.save({ ...project, updated: Date.now() }, null, []);
    if (r.ok) saved.set(id, stamp(project));
  }
}

async function storedProject(id) {
  const all = store ? await store.loadAll().catch(() => null) : null;
  return (all && all.projects.find((q) => q.id === id)) || null;
}

// "Edit here": the newest copy of the project (the folder's files for the folder's project)
async function newest(id) {
  const p = await storedProject(id);
  if (!disk || id !== diskId) return p;
  const d = await disk.load(), old = p || latest;
  const active = d.modules.some((m) => m.path === old.active) ? old.active : d.modules[0] ? d.modules[0].path : old.active;
  return { ...old, modules: d.modules, active };
}

// the page shows project id: claim its lock; then take the stored copy, which another tab may have written since this page
// read it (Elm takes it only when it is newer)
async function show(id) {
  const ed = editor();
  if (ed) ed.locked = false;
  pg.locked = false;
  if (!(await guard.claim(id)) || guard.current !== id) return;
  if (disk && id === diskId) return;   // the folder's files: the polling finds changes
  const p = await storedProject(id);
  if (p && guard.current === id) send({ kind: "lock", id, locked: false, project: p });
}

const noStore = { ok: false, error: () => storage.reason || "no storage" };

// PG-5: the package picker. Under `fmn playground` the server does the work (install's own code); the online page edits the
// project's elm.json from packages.json.
let packageList = null;
async function thePackageList() {
  if (packageList === null) {
    const r = await fetch(manifest.packageList || "packages.json");
    if (!r.ok) throw new Error(await explain("packages.json: HTTP " + r.status));
    const j = await r.json();
    if (j.format !== 1) throw new Error("packages.json: this page reads format 1, the file has " + j.format);
    packageList = j;
  }
  return packageList;
}

async function localEdit(m) {
  const name = disk.configName;
  if (disk.changed.has(name)) return { ok: false, text: name + " was changed on disk: load it or keep the page's first." };
  await disk.saveConfig(m.config);   // the file on disk is what the editor shows
  if (disk.known.get(name) !== m.config) return { ok: false, text: name + " could not be saved, so nothing was changed." };
  disk.busy++;                       // no polling while the server rewrites the file
  try {
    const { status, d } = await disk.api("package-" + m.op, { name: m.name });
    if (!d) return { ok: false, text: "the playground server answered " + status };
    if (d.ok && d.config) { disk.agree(d.config); latestConfig = d.config.source; }
    return { ok: !!d.ok, text: d.text || d.error || "", config: d.ok && d.config ? d.config.source : "" };
  } finally { disk.busy--; }
}
const handlers = {
  async compile(m) {
    const b = backend;
    let files = m.files;
    if (disk) { latestConfig = m.config; await disk.saveConfig(m.config); }   // the server compiles with the folder's file
    else files = { ...files, "elm.json": m.config };
    const r = await b.compile({ main: m.main, files });
    if (b !== backend) return;
    if (r.ok) run(frame(), r.js);
    pg.results.push({ main: m.main, files: Object.keys(m.files), ok: r.ok, ms: r.ms, totalMs: r.totalMs, jsBytes: r.js ? r.js.length : 0,
                      text: r.ok ? "" : String(r.text || "").slice(0, 2000), at: performance.now() });
    // PG-6: the online page refuses other versions than its own; when they are only minor ones it offers to switch
    let offer = [];
    if (!r.ok && !r.report && !disk && b.packages) {
      try { offer = (await import("./versions.mjs")).versionOffer(m.config, await thePackageList()); }
      catch (e) { console.error("playground: versions:", e); }
      if (b !== backend) return;
    }
    const text = !r.ok && !r.report ? await explain(r.text || "") : r.text || "";
    if (b !== backend) return;
    send({ kind: "result", ok: r.ok, ms: r.ms, totalMs: r.totalMs, report: r.report, text, offer });
  },
  async share(m) {
    const project = { ...m.project };
    if (local || project.config === defaultConfig) delete project.config;
    const url = location.origin + location.pathname + location.search + (await encodeProject(project));
    if (navigator.clipboard) navigator.clipboard.writeText(url).catch(() => {});
    send({ kind: "shared", url });
  },
  backend(m) { start(m.id); },
  async theme(m) {
    window.fmnTheme.set(m.choice);
    if (disk) await disk.api("theme", { theme: m.choice });   // PG-5: kept by the server, the port (the origin) changes each start
  },
  async catalog(m) {
    try {
      if (disk) {
        const { status, d } = await disk.api("packages", { refresh: m.refresh });
        send({ kind: "catalog", ...(d || { packages: [], error: "the playground server answered " + status }) });
      } else {
        const list = await thePackageList();
        send({ kind: "catalog", ok: true, packages: list.packages, now: Date.now() });
      }
    } catch (e) { send({ kind: "catalog", ok: false, packages: [], now: Date.now(), error: String(e && e.message || e) }); }
  },
  async packageEdit(m) {
    let r;
    try {
      if (disk) r = await localEdit(m);
      else if (m.op === "switch") {
        r = (await import("./versions.mjs")).switchVersions(m.config, await thePackageList());
        if (r.ok && backend.packages) { const f = await backend.packages(r.config); if (!f.ok) r = { ok: false, text: f.text }; }
      } else {
        const { addPackage, removePackage } = await import("./packages.mjs");
        r = (m.op === "add" ? addPackage : removePackage)(m.config, m.name, await thePackageList());
        // PG-5b: Add fetches the bundles first, so a failed fetch leaves the project as it was
        if (r.ok && m.op === "add" && backend.packages) {
          const f = await backend.packages(r.config);
          if (!f.ok) r = { ok: false, text: f.text };
        }
      }
    } catch (e) { r = { ok: false, text: String(e && e.message || e) }; }
    if (!r.ok && !disk) r = { ...r, text: await explain(r.text || "") };
    send({ kind: "packageDone", op: m.op, name: m.name, id: m.id, ok: r.ok, text: r.text || "", config: r.config || "" });
  },
  async editHere(m) {
    if (!(await guard.takeover(m.id))) return;
    const p = await newest(m.id);
    const folder = disk ? (await disk.load()).config : null;
    pg.locked = false;
    if (p) { latest = p; saved.set(p.id, stamp(p)); }
    send({ kind: "lock", id: m.id, locked: false, project: p, ...(folder !== null ? { config: folder } : {}) });
    const ed = editor();
    if (ed) ed.locked = false;
  },
  draft(m) { latest = m.project; if (!saved.has(m.project.id)) saved.set(m.project.id, stamp(m.project)); },
  async save(m) {
    latest = m.project;
    if (!(await guard.mayWrite(m.project.id))) return;
    if (disk && m.config !== null) { latestConfig = m.config; disk.saveConfig(m.config); }
    if (disk && m.project.id === diskId) disk.sync(m.project.modules);
    if (!store) { send({ kind: "saved", ok: false, error: noStore.error() }); return; }
    const r = await store.save(m.project, m.snapshot, m.drop);
    if (r.ok) {
      saved.set(m.project.id, stamp(m.project));
      try { const d = JSON.parse(localStorage.getItem(DRAFT) || "null"); if (d && d.project.id === m.project.id && d.project.updated <= m.project.updated) localStorage.removeItem(DRAFT); } catch (e) {}
      pg.saves++; pg.lastSave = { at: Date.now(), project: m.project.id, snapshot: !!m.snapshot }; askPersist(); }
    else pg.saveErrors.push(r.error);
    send({ kind: "saved", ...r });
  },
  async setLast(m) { const shown = show(m.id); if (store) await store.setLast(m.id); await shown; },
  async deleteProject(m) {
    if (latest && latest.id === m.id) latest = null;   // no draft brings it back
    try { const d = JSON.parse(localStorage.getItem(DRAFT) || "null"); if (d && d.project.id === m.id) localStorage.removeItem(DRAFT); } catch (e) {}
    if (store && (await guard.mayWrite(m.id))) await store.deleteProject(m.id);
  },
  async diskReload() {
    const p = await disk.load();
    latestConfig = p.config;
    send({ kind: "diskModules", modules: p.modules, ...(p.config !== null ? { config: p.config } : {}) });
  },
  async diskKeep() { if (guard.owns(diskId)) await disk.keep(latest && latest.id === diskId ? latest.modules : diskProject.modules, latestConfig); },
  async listHistory(m) { send({ kind: "history", id: m.id, items: store ? await store.history(m.id).catch(() => []) : [] }); },
  async loadSnapshot(m) {
    const s = store && (await store.snapshot(m.id, m.at).catch(() => null));
    if (s) send({ kind: "snapshot", id: m.id, at: s.at, modules: s.modules });
  },
  async dropSnapshots(m) { if (store && (await guard.mayWrite(m.id))) await store.dropSnapshots(m.id, m.drop); },
  async download(m) {
    const bytes = await projectZip(m.project, m.config, configName), name = zipName(m.project);
    pg.lastZip = { name, bytes };
    download(name, bytes);
  },
};

app.ports.toJs.subscribe((m) => {
  pg.log.push(m.kind + (m.id ? " " + m.id : m.project ? " " + m.project.id : "")); if (pg.log.length > 40) pg.log.shift();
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
// The IndexedDB write that Elm asks for may not commit before the page goes away, and Elm's port may deliver it a tick
// late; so the last draft not yet saved also goes to localStorage at once (read back at the next load, above).
let latest = null;
const saved = new Map();   // project id -> stamp of the text last saved
const stamp = (p) => JSON.stringify([p.modules, p.config]);
// the project with what the editor has: a module's text, or (online) its elm.json
function withEditor(project, ed) {
  const path = ed.dataset.path;
  if (isConfig(path)) return disk ? project : { ...project, config: ed.text === defaultConfig ? "" : ed.text };
  return { ...project, modules: project.modules.map((md) => (md.path === path ? { ...md, source: ed.text } : md)) };
}
// PG-3b: for the folder's project (under `fmn playground`) the draft is not kept: when the page is hidden or goes away its text
// goes to the server at once (disk.closing: fetch with keepalive, which outlives the page), and the server writes it as any save.
// Both events: hidden is the last one that every browser delivers (headless Firefox closing a tab over WebDriver BiDi ran no
// pagehide listener of this page), and a hidden page that stays has only saved early.
const flush = () => {
  const ed = document.querySelector("fmn-editor");
  if (latest && ed && ed.dataset.project === latest.id && guard.owns(latest.id)) {
    const project = withEditor(latest, ed);
    const folderFile = disk && isConfig(ed.dataset.path) ? ed.text : undefined;
    if (disk && latest.id === diskId) pg.closing = disk.closing(project.modules, folderFile);
    else {
      if (folderFile !== undefined) pg.closing = disk.closing([], folderFile);
      if (stamp(project) !== saved.get(latest.id)) {
        try { localStorage.setItem(DRAFT, JSON.stringify({ project: { ...project, updated: Date.now() } })); pg.drafts = (pg.drafts || 0) + 1; } catch (e) {}
      }
    }
  }
  send({ kind: "flush" });
};
document.addEventListener("visibilitychange", () => { if (document.visibilityState === "hidden") flush(); });
window.addEventListener("pagehide", flush);

async function openPicked(files) {
  try {
    const p = await openFiles(files);
    if (local || p.config === defaultConfig) delete p.config;
    send({ kind: "opened", ...p });
  }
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

for (const m of toElm) send(m);
if (local) {
  const poll = () => guard.owns(diskId) && disk.poll();   // PG-4: a read-only tab has no banner for the other tab's saves
  setInterval(poll, 2000);
  window.addEventListener("focus", poll);
}
start(backends[0].id);
