// pkgstore.mjs (PG-5b): the package bundles of the online page, fetched and unpacked into the compiler's in-memory file system
// (pg_wasi.mjs MemFS, ELM_HOME /elm-home) when a project's elm.json needs them; nothing is fetched before that. Used by
// compile_worker.mjs and, with other get/caches, by the node test (firmiana-tests/pg/pkgs/wasm_make.mjs).
//   const s = new PackageStore({fs, base, indexUrl, indexBuild, get, caches})
//   await s.ensure(elmJsonText) -> {ok: true, fetched: [names]} | {ok: false, text}
// base {name: version}: what home-prebuilt.tar already holds. indexUrl: pkg/index.json (pg_pkgs.py; PG-7: index-BUILD.json online); bundle files are relative
// to it and carry their hash (PG-6b: in the name too), so a cached one is never stale. get(url) -> Uint8Array (default: fetch). caches: the
// browser's CacheStorage, when there is one. All that a project needs is fetched before any of it is unpacked, so a failed fetch
// leaves the file system as it was.
export const CACHE = "firmiana-playground-packages";
const PARALLEL = 6, LIMIT_MS = 60000;

async function get(url) {
  let r;
  try { r = await fetch(url, { signal: AbortSignal.timeout(LIMIT_MS) }); }
  catch (e) { throw new Error(e && e.name === "TimeoutError" ? "no answer within " + LIMIT_MS / 1000 + " s" : "the network request failed"); }
  if (!r.ok) throw new Error("HTTP " + r.status);
  return new Uint8Array(await r.arrayBuffer());
}

// a server may have undone the gzip already (Content-Encoding), so look at the bytes
async function tarOf(bytes) {
  let t = bytes;
  if (t[0] === 0x1f && t[1] === 0x8b)
    t = new Uint8Array(await new Response(new Blob([t]).stream().pipeThrough(new DecompressionStream("gzip"))).arrayBuffer());
  if (new TextDecoder().decode(t.subarray(257, 262)) !== "ustar") throw new Error("the file is not a package bundle");
  return t;
}

// every dependency an application's elm.json names: {name: version}; null when it is no JSON (the compiler says so)
export function dependencies(text) {
  let j;
  try { j = JSON.parse(text); } catch (e) { return null; }
  const all = {};
  for (const section of [j && j.dependencies, j && j["test-dependencies"]])
    for (const kind of [section && section.direct, section && section.indirect])
      for (const [name, version] of Object.entries(kind || {})) if (typeof version === "string") all[name] = version;
  return all;
}

export class PackageStore {
  constructor({ fs, base, indexUrl, indexBuild, get: getter, caches }) {
    this.fs = fs; this.base = base || {}; this.indexUrl = indexUrl; this.indexBuild = indexBuild || null; this.get = getter || get; this.caches = caches || null;
    this.loaded = new Set(); this.index = null;
  }

  // the bytes of url, checked by `read`; from the cache when it is there, else fetched and then kept
  async cached(url, read) {
    let cache = null;
    try {
      cache = this.caches && (await this.caches.open(CACHE));
      const hit = cache && (await cache.match(url));
      if (hit) return await read(new Uint8Array(await hit.arrayBuffer()));
    } catch (e) { /* no storage, or a damaged entry: fetch */ }
    const bytes = await this.get(url), value = await read(bytes);
    try { if (cache) await cache.put(url, new Response(bytes)); } catch (e) { /* a full disk: it works without */ }
    return value;
  }

  async loadIndex() {
    if (this.index) return this.index;
    const index = await this.cached(this.indexUrl, async (b) => {
      const j = JSON.parse(new TextDecoder().decode(b));
      if (j.format !== 1) throw new Error("this page reads format 1, the file has " + j.format);
      // PG-6b: take only the list this page was built with (PG-7: named pkg/index-BUILD.json, so another is a 404 now)
      if (this.indexBuild && j.build !== this.indexBuild) throw new Error("it is the list of another build of the page: reload the page");
      return j;
    });
    this.index = index;
    this.forget().catch(() => {});
    return index;
  }

  url(bundle) { return new URL(bundle.file + "?h=" + bundle.sha, this.indexUrl).href; }

  // entries of an earlier build of the page
  async forget() {
    if (!this.caches) return;
    const cache = await this.caches.open(CACHE), here = new URL(".", this.indexUrl).href;
    const keep = new Set([this.indexUrl, ...Object.values(this.index.bundles).map((b) => this.url(b))]);
    for (const request of await cache.keys()) if (request.url.startsWith(here) && !keep.has(request.url)) await cache.delete(request);
  }

  async ensure(configText) {
    const deps = dependencies(configText);
    if (!deps) return { ok: true, fetched: [] };
    const want = Object.entries(deps).filter(([n, v]) => this.base[n] !== v && !this.loaded.has(n + " " + v));
    if (!want.length) return { ok: true, fetched: [] };
    let index;
    try { index = await this.loadIndex(); }
    catch (e) { return { ok: false, text: "I could not get the list of package bundles: " + (e && e.message || e) }; }
    const no = [];
    for (const [n, v] of want) {
      const b = Object.hasOwn(index.bundles, n) ? index.bundles[n] : null;
      const has = b ? b.version : Object.hasOwn(this.base, n) ? this.base[n] : null;
      if (has === null) no.push(n + " is not among its packages");
      else if (has !== v) no.push("it has " + n + " " + has + ", the project file asks for " + v);
      else if (!b) no.push("it has no bundle of " + n + " " + v);
    }
    if (no.length) return { ok: false, text: "This page cannot compile with these packages: " + no.join("; ") + ". Change the project file, or use the local playground (fmn playground)." };
    const tars = new Array(want.length), errors = [];
    let next = 0;
    const one = async () => {
      while (next < want.length && !errors.length) {
        const i = next++, [n, v] = want[i];
        try { tars[i] = await this.cached(this.url(index.bundles[n]), tarOf); }
        catch (e) { errors.push("I could not fetch " + n + " " + v + ": " + (e && e.message || e) + "."); }
      }
    };
    await Promise.all(Array.from({ length: Math.min(PARALLEL, want.length) }, one));
    if (errors.length) return { ok: false, text: errors[0] };
    want.forEach(([n, v], i) => { this.fs.untar(tars[i], "/elm-home"); this.loaded.add(n + " " + v); });
    return { ok: true, fetched: want.map(([n]) => n) };
  }
}
