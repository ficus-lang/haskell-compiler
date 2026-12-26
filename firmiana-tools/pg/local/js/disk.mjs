// disk.mjs (PG-3): the project that is a folder on this computer, under `fmn playground`. The server's API is POST {base}/NAME
// with Authorization: Bearer {token} (the server also checks Origin and Host); see terminal/src/Playground.hs.
//   project -> {dir, modules:[{path, source, size, mtime}]}     list -> {modules:[{path, size, mtime}]}
//   read {path} -> {source}    save {path, source, base?} -> {ok, size, mtime} | 409    delete {path, base} -> {ok} | 409
// A save names the text it replaces (base: what the page last had from disk; none for a new file). When the file on disk is
// something else the server refuses (409), and the page is told (onChanged) instead of writing over it. Files changed outside the
// page are found by polling `list` (every 2 s, and when the window gets the focus).
// PG-3b: when the page goes away (pagehide) the text not yet saved goes at once, in requests that outlive the page (closing).
// PG-5: the project file (elm.json, or firmiana.json) is one more file kept in step (saveConfig), never deleted by the page.
const isConfig = (path) => path === "elm.json" || path === "firmiana.json";

export class Disk {
  constructor(base, token, onChanged, onError) {
    this.base = base.replace(/\/$/, ""); this.token = token;
    this.onChanged = onChanged; this.onError = onError;
    this.known = new Map();    // path -> the text that the page and the disk last agreed on
    this.stats = new Map();    // path -> "size/mtime" of that text on disk
    this.changed = new Set();  // paths changed outside the page and not yet settled (Load or Keep)
    this.queue = Promise.resolve();
    this.busy = 0;
    this.sending = new Map();  // path -> the text of a save on its way
    this.lastSent = "";
    this.configName = "elm.json";
    this.log = [];             // for the test
  }

  async api(name, body) {
    const r = await fetch(this.base + "/" + name, {
      method: "POST", headers: { "Content-Type": "application/json", Authorization: "Bearer " + this.token }, body: JSON.stringify(body || {}),
    });
    let d = null;
    try { d = await r.json(); } catch (e) {}
    return { status: r.status, d };
  }

  // the folder's modules; the page and the disk agree on them from now on
  async load() {
    const { status, d } = await this.api("project");
    if (status !== 200 || !d) throw new Error("the playground server answered " + status);
    this.known.clear(); this.stats.clear(); this.changed.clear(); this.lastSent = "";
    for (const m of d.config ? [...d.modules, d.config] : d.modules) { this.known.set(m.path, m.source); this.stats.set(m.path, m.size + "/" + m.mtime); }
    if (d.config) this.configName = d.config.path;
    return { dir: d.dir, modules: d.modules.map((m) => ({ path: m.path, source: m.source })), config: d.config ? d.config.source : null };
  }

  // after a save of the project: write what changed, delete what went; one sync at a time
  sync(modules) {
    this.queue = this.queue.then(() => this.syncNow(modules)).catch((e) => this.onError(String(e && e.message || e)));
    return this.queue;
  }

  // the project file, when its text is not what the disk has. A folder without one gets none from a page that has no text for it.
  none(text) { return text === "" && !this.known.has(this.configName); }

  saveConfig(text) {
    if (this.none(text)) return this.queue;
    this.queue = this.queue.then(() => this.putBusy(this.configName, text)).catch((e) => this.onError(String(e && e.message || e)));
    return this.queue;
  }

  async putBusy(path, source) {
    this.busy++;
    try { await this.put(path, source); } finally { this.busy--; }
  }

  async put(path, source) {
    if (this.changed.has(path) || this.known.get(path) === source) return;
    const body = { path, source };
    if (this.known.has(path)) body.base = this.known.get(path);
    this.sending.set(path, source);
    const { status, d } = await this.api("save", body).finally(() => this.sending.delete(path));
    this.log.push("save " + path + " " + status);
    if (status === 200) { this.known.set(path, source); this.stats.set(path, d.size + "/" + d.mtime); }
    else if (status === 409 && d && d.busy) this.onError("saving " + path + ": " + d.error);
    else if (status === 409) this.mark(path);
    else this.onError("saving " + path + ": " + (d && d.error || status));
  }

  // the server wrote the project file itself (a package added or removed): the page and the disk agree on this text
  agree(config) {
    this.known.set(config.path, config.source); this.stats.set(config.path, config.size + "/" + config.mtime);
  }

  async syncNow(modules) {
    this.busy++;
    try {
      const now = new Map(modules.map((m) => [m.path, m.source]));
      for (const [path, source] of now) await this.put(path, source);
      for (const path of [...this.known.keys()]) {
        if (now.has(path) || this.changed.has(path) || isConfig(path)) continue;
        const { status, d } = await this.api("delete", { path, base: this.known.get(path) });
        this.log.push("delete " + path + " " + status);
        if (status === 200) { this.known.delete(path); this.stats.delete(path); }
        else if (status === 409) this.mark(path);
        else this.onError("deleting " + path + ": " + (d && d.error || status));
      }
    } finally { this.busy--; }
  }

  // PG-3b: the page is hidden or goes away. Each module whose text the disk does not have yet is saved with fetch keepalive: the browser sends
  // it even when the page is gone (at most 64 KB of bodies in all; a larger module waits for the next start). Its base is the
  // text of a save on its way, else what the page and the disk last agreed on; the server takes a text it has already as saved.
  closing(modules, config) {
    let room = 60000, sent = 0;
    const file = config === undefined || this.none(config) ? [] : [{ path: this.configName, source: config }];
    for (const { path, source } of [...modules, ...file]) {
      if (this.changed.has(path) || this.known.get(path) === source || this.sending.get(path) === source) continue;
      const body = { path, source }, base = this.sending.has(path) ? this.sending.get(path) : this.known.get(path);
      if (base !== undefined) body.base = base;
      const text = JSON.stringify(body), size = new Blob([text]).size;
      if (size > room) continue;
      room -= size; sent++;
      this.sending.set(path, source);
      try {
        fetch(this.base + "/save", { method: "POST", keepalive: true, body: text,
                                     headers: { "Content-Type": "application/json", Authorization: "Bearer " + this.token } })
          .then(async (r) => {
            // the page may stay (hidden, or bfcache): it then knows what the disk has
            if (this.sending.get(path) === source) this.sending.delete(path);
            if (r.status !== 200) return;
            const d = await r.json();
            this.known.set(path, source); this.stats.set(path, d.size + "/" + d.mtime);
          }).catch(() => { if (this.sending.get(path) === source) this.sending.delete(path); });
      } catch (e) {}
      this.log.push("closing " + path);
    }
    return sent;
  }

  mark(path) {
    this.changed.add(path);
    const paths = [...this.changed].sort(), key = paths.join("\n");
    if (key !== this.lastSent) { this.lastSent = key; this.onChanged(paths); }
  }

  // files changed outside the page: compare the listing with what the page knows, read those that differ
  async poll() {
    if (this.busy) return;
    this.busy++;
    try {
      const { status, d } = await this.api("list");
      if (status !== 200 || !d) return;
      const seen = new Set();
      for (const m of d.config ? [...d.modules, d.config] : d.modules) {
        seen.add(m.path);
        const stat = m.size + "/" + m.mtime;
        if (this.stats.get(m.path) === stat || this.changed.has(m.path)) continue;
        const r = await this.api("read", { path: m.path });
        if (r.status !== 200) continue;
        if (this.known.get(m.path) === r.d.source) this.stats.set(m.path, stat);
        else this.mark(m.path);
      }
      for (const path of this.known.keys()) if (!seen.has(path) && !this.changed.has(path)) this.mark(path);
    } catch (e) {
    } finally { this.busy--; }
  }

  // the user keeps the page's text: what is on disk now becomes the base, and the next sync writes over it
  async keep(modules, config) {
    const { status, d } = await this.api("project");
    if (status !== 200 || !d) return;
    const disk = new Map((d.config ? [...d.modules, d.config] : d.modules).map((m) => [m.path, m]));
    const page = new Set([...modules.map((m) => m.path), this.configName]);
    for (const path of this.changed) {
      const m = disk.get(path);
      if (m && page.has(path)) { this.known.set(path, m.source); this.stats.set(path, m.size + "/" + m.mtime); }
      else if (m) { this.known.delete(path); this.stats.set(path, m.size + "/" + m.mtime); }   // only on disk: left there, not deleted
      else { this.known.delete(path); this.stats.delete(path); }
    }
    this.changed.clear(); this.lastSent = "";
    if (config !== null && config !== undefined) await this.saveConfig(config);
    await this.sync(modules);
  }
}
