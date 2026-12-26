// guard.mjs (PG-4): one tab of a browser edits a project at a time (Web Locks; BroadcastChannel to ask the holder). A tab holds
// the lock of the project it shows, or is read-only. "Edit here" asks the holder to save and let go; a holder that does not
// answer (a frozen tab) has the lock stolen. A closed or crashed tab loses its locks by itself. No Web Locks (an old browser,
// plain http that is not localhost): every tab may edit, as before.
//   new Guard({ onLocked(id), onYield(id) })   onLocked: the lock of the current project is elsewhere; onYield: save it now
//   claim(id) -> Promise<bool>    the page now shows project id (the lock of the one before is let go)
//   takeover(id) -> Promise<bool> "Edit here"
//   mayWrite(id) -> Promise<bool> this tab has the lock, or nobody has
const PREFIX = "firmiana-pg-project:";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

export class Guard {
  constructor({ onLocked, onYield }) {
    this.locks = typeof navigator !== "undefined" && navigator.locks || null;
    this.channel = this.locks && typeof BroadcastChannel !== "undefined" ? new BroadcastChannel("firmiana-pg-guard") : null;
    this.onLocked = onLocked; this.onYield = onYield;
    this.current = null;
    this.held = new Map();     // id -> release()
    this.pending = new Map();  // id -> the claim on its way
    if (this.channel) this.channel.onmessage = (e) => this.asked(e.data);
  }

  owns(id) { return !this.locks || this.held.has(id); }

  claim(id) {
    if (!this.locks) return Promise.resolve(true);
    if (id !== this.current) { this.release(this.current); this.current = id; }
    if (this.held.has(id)) return Promise.resolve(true);
    if (!this.pending.has(id)) {
      const p = (async () => {
        // once more after a moment: a reload can find the lock of the document it replaces not yet gone
        let ok = await this.request(id, { ifAvailable: true });
        if (!ok) { await sleep(300); ok = await this.request(id, { ifAvailable: true }); }
        this.pending.delete(id);
        if (ok && this.current !== id) this.release(id);
        else if (!ok && this.current === id) this.onLocked(id);
        return ok;
      })();
      this.pending.set(id, p);
    }
    return this.pending.get(id);
  }

  async takeover(id) {
    if (!this.locks) return true;
    this.current = id;
    if (this.held.has(id)) return true;
    const stop = new AbortController(), timer = setTimeout(() => stop.abort(), 3000);
    const waiting = this.request(id, { signal: stop.signal });
    if (this.channel) this.channel.postMessage({ yield: id });
    let ok = await waiting;
    clearTimeout(timer);
    if (!ok) ok = await this.request(id, { steal: true });
    return ok;
  }

  // resolves true when the lock is granted (and held until release or steal), false when it is not
  request(id, options) {
    return new Promise((resolve) => {
      let mine = null;
      this.locks.request(PREFIX + id, options, (lock) => {
        if (!lock) { resolve(false); return; }
        return new Promise((release) => { mine = release; this.held.set(id, release); resolve(true); });
      }).catch(() => {
        // aborted while waiting, or stolen while held
        if (mine && this.held.get(id) === mine) { this.held.delete(id); if (this.current === id) this.onLocked(id); }
        resolve(false);
      });
    });
  }

  release(id) {
    const r = id !== null && this.held.get(id);
    if (r) { this.held.delete(id); r(); }
  }

  async asked(m) {
    if (!m || !m.yield || !this.held.has(m.yield)) return;
    try { await this.onYield(m.yield); }
    finally {
      this.release(m.yield);
      if (this.current === m.yield) this.onLocked(m.yield);
    }
  }

  async mayWrite(id) {
    if (!this.locks) return true;
    if (this.pending.has(id)) await this.pending.get(id);
    if (this.held.has(id)) return true;
    const s = await this.locks.query();
    return !(s.held || []).some((l) => l.name === PREFIX + id);
  }
}
