// store.mjs (PG-2b): the playground's work in the browser's IndexedDB (database "ficus-playground"). No server. The Elm page
// decides what to write (src/Main.elm, src/History.elm); this module only writes and reads.
//   projects   key id:          {id, name, modules:[{path, source}], active, created, updated}
//   snapshots  key [project,at]: {project, at, bytes, label, modules}   (at most 20 a project: History.elm thins them)
//   meta       key "last":       {key, id}  the project shown last
// openStore() -> Store, or throws when there is no usable storage (no IndexedDB, blocked, a broken database).
// Every write resolves to {ok, error, full}: full when the browser refused for quota (QuotaExceededError).
const NAME = "ficus-playground", VERSION = 1;

const req = (r) => new Promise((ok, no) => { r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
const done = (tx) => new Promise((ok, no) => {
  tx.oncomplete = () => ok();
  tx.onerror = () => no(tx.error);
  tx.onabort = () => no(tx.error || new DOMException("the write was aborted", "AbortError"));
});
const failure = (e) => ({ ok: false, full: !!e && (e.name === "QuotaExceededError" || /quota/i.test(e.message || "")), error: String(e && e.message || e) });
const range = (id) => IDBKeyRange.bound([id, -Infinity], [id, Infinity]);

export async function openStore(timeoutMs = 5000) {
  if (typeof indexedDB === "undefined" || !indexedDB) throw new Error("this browser gives the page no IndexedDB");
  const open = new Promise((ok, no) => {
    const r = indexedDB.open(NAME, VERSION);
    r.onupgradeneeded = () => {
      const db = r.result;
      if (!db.objectStoreNames.contains("projects")) db.createObjectStore("projects", { keyPath: "id" });
      if (!db.objectStoreNames.contains("snapshots")) db.createObjectStore("snapshots", { keyPath: ["project", "at"] });
      if (!db.objectStoreNames.contains("meta")) db.createObjectStore("meta", { keyPath: "key" });
    };
    r.onsuccess = () => ok(r.result);
    r.onerror = () => no(r.error);
    r.onblocked = () => no(new Error("the store is blocked by another tab of an older playground"));
  });
  const db = await Promise.race([open, new Promise((_, no) => setTimeout(() => no(new Error("the store did not open")), timeoutMs))]);
  db.onversionchange = () => db.close();
  return new Store(db);
}

class Store {
  constructor(db) { this.db = db; }

  // {projects, last}
  async loadAll() {
    const tx = this.db.transaction(["projects", "meta"], "readonly");
    const [projects, last] = await Promise.all([req(tx.objectStore("projects").getAll()), req(tx.objectStore("meta").get("last"))]);
    return { projects, last: last ? last.id : null };
  }

  // the project, its snapshot (when one is given: at, bytes, label; the modules are the project's), the snapshots to drop
  async save(project, snapshot, drop) {
    try {
      const tx = this.db.transaction(["projects", "snapshots", "meta"], "readwrite");
      tx.objectStore("projects").put(project);
      tx.objectStore("meta").put({ key: "last", id: project.id });
      const s = tx.objectStore("snapshots");
      if (snapshot) s.put({ project: project.id, at: snapshot.at, bytes: snapshot.bytes, label: snapshot.label || "", modules: project.modules });
      for (const at of drop || []) s.delete([project.id, at]);
      await done(tx);
      return { ok: true };
    } catch (e) { return failure(e); }
  }

  async setLast(id) {
    try { const tx = this.db.transaction("meta", "readwrite"); tx.objectStore("meta").put({ key: "last", id }); await done(tx); return { ok: true }; }
    catch (e) { return failure(e); }
  }

  async deleteProject(id) {
    try {
      const tx = this.db.transaction(["projects", "snapshots"], "readwrite");
      tx.objectStore("projects").delete(id);
      tx.objectStore("snapshots").delete(range(id));
      await done(tx);
      return { ok: true };
    } catch (e) { return failure(e); }
  }

  // [{at, bytes, label}] oldest first
  async history(id) {
    const all = await req(this.db.transaction("snapshots", "readonly").objectStore("snapshots").getAll(range(id)));
    return all.map((s) => ({ at: s.at, bytes: s.bytes, label: s.label || "" }));
  }

  async snapshot(id, at) {
    return req(this.db.transaction("snapshots", "readonly").objectStore("snapshots").get([id, at]));
  }

  async dropSnapshots(id, drop) {
    try { const tx = this.db.transaction("snapshots", "readwrite"); for (const at of drop) tx.objectStore("snapshots").delete([id, at]); await done(tx); return { ok: true }; }
    catch (e) { return failure(e); }
  }

  // records and their JSON sizes, for the test and the note
  async sizes() {
    const tx = this.db.transaction(["projects", "snapshots"], "readonly");
    const [p, s] = await Promise.all([req(tx.objectStore("projects").getAll()), req(tx.objectStore("snapshots").getAll())]);
    const bytes = (xs) => xs.reduce((n, x) => n + new TextEncoder().encode(JSON.stringify(x)).length, 0);
    return { projects: p.length, projectBytes: bytes(p), snapshots: s.length, snapshotBytes: bytes(s) };
  }
}
