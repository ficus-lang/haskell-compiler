// pg_wasi.mjs (PG-MEASURE): a WASI preview1 host with an in-memory file system, enough for the self-hosted compiler built to
// wasm32-wasip1 (ficus-tools/pg/build_wasm.sh). The same module runs under node (run_node.mjs) and in a browser (index.html).
// One preopen, "/", the root of the file system; wasi-libc's working directory starts there, so a project lives at the root.
// What is left out: sockets, symlinks and hard links (ENOSYS), rights (everything is allowed), file times other than the
// modification time (a counter that only grows, so "newer than" works). Calls that are not here answer ENOSYS and are counted
// in `missing`.

const E = { SUCCESS: 0, BADF: 8, EXIST: 20, INVAL: 28, IO: 29, ISDIR: 31, NOENT: 44, NOSYS: 52, NOTDIR: 54, NOTEMPTY: 55, SPIPE: 70 };
const FT = { CHAR: 2, DIR: 3, FILE: 4 };

export class ExitStatus extends Error { constructor(code) { super("exit " + code); this.code = code; } }

let stamp = BigInt(Date.now()) * 1000000n;
const tick = () => (stamp += 1000n);

let inodes = 1n;
const mkdir = () => ({ dir: new Map(), ino: inodes++, mtime: tick() });
const mkfile = (data) => ({ data: data || new Uint8Array(0), size: data ? data.length : 0, ino: inodes++, mtime: tick() });

export class MemFS {
  constructor() { this.root = mkdir(); }
  // [parent, name, node or undefined] of an absolute or root-relative path; null when a parent is missing or not a folder
  walk(path) {
    const parts = path.split("/").filter((p) => p !== "" && p !== ".");
    let node = this.root, parent = null, name = "";
    const stack = [];
    for (let i = 0; i < parts.length; i++) {
      const p = parts[i];
      if (p === "..") { node = stack.pop() || this.root; parent = stack[stack.length - 1] || null; name = ""; continue; }
      if (!node || !node.dir) return null;
      stack.push(node);
      parent = node; name = p; node = node.dir.get(p);
      if (!node && i < parts.length - 1) return null;
    }
    return [parent, name, node];
  }
  mkdirp(parts) {
    let d = this.root;
    for (const p of parts) { if (!d.dir.has(p)) d.dir.set(p, mkdir()); d = d.dir.get(p); }
    return d;
  }
  writeFile(path, bytes) {
    const parts = path.split("/").filter(Boolean);
    this.mkdirp(parts.slice(0, -1)).dir.set(parts[parts.length - 1], mkfile(bytes));
  }
  readFile(path) {
    const w = this.walk(path);
    if (!w || !w[2] || w[2].dir) return null;
    return w[2].data.subarray(0, w[2].size);
  }
  // every file below `path` as [path, bytes]
  *files(path = "/", node = null) {
    node = node || (this.walk(path) || [])[2];
    if (!node) return;
    if (!node.dir) { yield [path, node.data.subarray(0, node.size)]; return; }
    for (const [k, v] of node.dir) yield* this.files(path.replace(/\/$/, "") + "/" + k, v);
  }
  // the files of a ustar archive (Uint8Array) below `at`. PG-2: a pax header (type x) with "mtime=SECONDS.NANOSECONDS" gives
  // the next file that modification time exactly (a project's elm-stuff records its sources' times: prebuild_project.mjs);
  // the clock then continues after the latest time restored, so later writes are still newer.
  untar(tar, at = "/") {
    const dec = new TextDecoder();
    const str = (o, n) => { const s = dec.decode(tar.subarray(o, o + n)); const z = s.indexOf("\0"); return z < 0 ? s : s.slice(0, z); };
    let o = 0, count = 0, pax = null;
    while (o + 512 <= tar.length && tar[o] !== 0) {
      const name = str(o, 100), prefix = str(o + 345, 155), size = parseInt(str(o + 124, 12).trim() || "0", 8), type = String.fromCharCode(tar[o + 156]);
      const full = at.replace(/\/$/, "") + "/" + (prefix ? prefix + "/" : "") + name;
      o += 512;
      if (type === "x") pax = paxMtime(dec.decode(tar.subarray(o, o + size)));
      else if (type === "0" || type === "\0") {
        this.writeFile(full, tar.slice(o, o + size)); count++;
        if (pax !== null) { this.walk(full)[2].mtime = pax; if (pax >= stamp) stamp = pax + 1000n; }
        pax = null;
      }
      else if (type === "5") this.mkdirp(full.split("/").filter(Boolean));
      o += Math.ceil(size / 512) * 512;
    }
    return count;
  }
}

export class Wasi {
  // fs: a MemFS; args: [program, ...]; env: {NAME: value}
  constructor({ fs, args = ["ficus"], env = {} }) {
    this.fs = fs; this.args = args; this.env = Object.entries(env).map(([k, v]) => k + "=" + v);
    this.out = []; this.err = []; this.missing = {}; this.calls = 0;
    this.fds = new Map([[0, { std: 0 }], [1, { std: 1 }], [2, { std: 2 }], [3, { node: fs.root, path: "/", pre: true }]]);
    this.next = 4;
    this.enc = new TextEncoder();
    const self = this;
    const imp = {};
    for (const name of Object.getOwnPropertyNames(Wasi.prototype)) if (name.startsWith("w_")) imp[name.slice(2)] = (...a) => { self.calls++; return self[name](...a); };
    this.imports = new Proxy(imp, { get: (t, k) => t[k] || ((...a) => { self.missing[k] = (self.missing[k] || 0) + 1; return E.NOSYS; }) });
  }
  start(instance) {
    this.mem = instance.exports.memory;
    try { instance.exports._start(); return 0; } catch (e) { if (e instanceof ExitStatus) return e.code; throw e; }
  }
  get stdout() { return new TextDecoder().decode(concat(this.out)); }
  get stderr() { return new TextDecoder().decode(concat(this.err)); }
  get dv() { return new DataView(this.mem.buffer); }
  get u8() { return new Uint8Array(this.mem.buffer); }
  str(p, n) { return new TextDecoder().decode(this.u8.subarray(p, p + n)); }
  strings(list, ptrs, buf) {
    const dv = this.dv, u8 = this.u8;
    for (const s of list) { const b = this.enc.encode(s + "\0"); dv.setUint32(ptrs, buf, true); ptrs += 4; u8.set(b, buf); buf += b.length; }
    return E.SUCCESS;
  }
  sizes(list, cnt, size) { this.dv.setUint32(cnt, list.length, true); this.dv.setUint32(size, list.reduce((a, s) => a + this.enc.encode(s).length + 1, 0), true); return E.SUCCESS; }
  resolve(fd, p, n) {
    const d = this.fds.get(fd);
    if (!d || !d.node || !d.node.dir) return null;
    const rel = this.str(p, n);
    return rel.startsWith("/") ? rel : d.path.replace(/\/$/, "") + "/" + rel;
  }
  stat(ptr, node, std) {
    const dv = this.dv;
    for (let i = 0; i < 64; i += 8) dv.setBigUint64(ptr + i, 0n, true);
    dv.setBigUint64(ptr + 8, node ? node.ino : 0n, true);
    dv.setUint8(ptr + 16, std ? FT.CHAR : node.dir ? FT.DIR : FT.FILE);
    dv.setBigUint64(ptr + 24, 1n, true);
    dv.setBigUint64(ptr + 32, BigInt(node && !node.dir ? node.size : 0), true);
    for (const o of [40, 48, 56]) dv.setBigUint64(ptr + o, node ? node.mtime : 0n, true);
    return E.SUCCESS;
  }

  w_args_get(ptrs, buf) { return this.strings(this.args, ptrs, buf); }
  w_args_sizes_get(cnt, size) { return this.sizes(this.args, cnt, size); }
  w_environ_get(ptrs, buf) { return this.strings(this.env, ptrs, buf); }
  w_environ_sizes_get(cnt, size) { return this.sizes(this.env, cnt, size); }
  w_clock_res_get(id, ptr) { this.dv.setBigUint64(ptr, 1000n, true); return E.SUCCESS; }
  w_clock_time_get(id, prec, ptr) {
    const ns = id === 0 ? BigInt(Date.now()) * 1000000n : BigInt(Math.round(performance.now() * 1e6));
    this.dv.setBigUint64(ptr, ns, true); return E.SUCCESS;
  }
  w_random_get(ptr, n) { crypto.getRandomValues(this.u8.subarray(ptr, ptr + n)); return E.SUCCESS; }
  w_sched_yield() { return E.SUCCESS; }
  w_proc_exit(code) { throw new ExitStatus(code); }
  w_poll_oneoff(inp, out, n, nout) {
    // only clocks: every subscription is due at once (the compiler sleeps only while it waits for a lock)
    const dv = this.dv;
    for (let i = 0; i < n; i++) {
      const s = inp + i * 48, e = out + i * 32;
      dv.setBigUint64(e, dv.getBigUint64(s, true), true); dv.setUint16(e + 8, 0, true); dv.setUint8(e + 10, dv.getUint8(s + 8));
    }
    dv.setUint32(nout, n, true); return E.SUCCESS;
  }
  w_fd_prestat_get(fd, ptr) {
    const d = this.fds.get(fd);
    if (!d || !d.pre) return E.BADF;
    this.dv.setUint8(ptr, 0); this.dv.setUint32(ptr + 4, this.enc.encode(d.path).length, true); return E.SUCCESS;
  }
  w_fd_prestat_dir_name(fd, ptr, n) { const d = this.fds.get(fd); if (!d || !d.pre) return E.BADF; this.u8.set(this.enc.encode(d.path).subarray(0, n), ptr); return E.SUCCESS; }
  w_fd_fdstat_get(fd, ptr) {
    const d = this.fds.get(fd);
    if (!d) return E.BADF;
    const dv = this.dv;
    dv.setUint8(ptr, d.std !== undefined ? FT.CHAR : d.node.dir ? FT.DIR : FT.FILE);
    dv.setUint16(ptr + 2, d.append ? 1 : 0, true);
    dv.setBigUint64(ptr + 8, 0xFFFFFFFFFFFFFFFFn, true); dv.setBigUint64(ptr + 16, 0xFFFFFFFFFFFFFFFFn, true);
    return E.SUCCESS;
  }
  w_fd_fdstat_set_flags(fd, flags) { const d = this.fds.get(fd); if (!d) return E.BADF; d.append = !!(flags & 1); return E.SUCCESS; }
  w_fd_filestat_get(fd, ptr) { const d = this.fds.get(fd); if (!d) return E.BADF; return this.stat(ptr, d.node, d.std !== undefined); }
  w_fd_filestat_set_size(fd, size) {
    const d = this.fds.get(fd);
    if (!d || !d.node || d.node.dir) return E.BADF;
    grow(d.node, Number(size)); d.node.size = Number(size); d.node.mtime = tick(); return E.SUCCESS;
  }
  w_fd_filestat_set_times() { return E.SUCCESS; }
  w_path_filestat_set_times() { return E.SUCCESS; }
  w_fd_advise() { return E.SUCCESS; }
  w_fd_sync() { return E.SUCCESS; }
  w_fd_datasync() { return E.SUCCESS; }
  w_fd_close(fd) { if (!this.fds.has(fd)) return E.BADF; this.fds.delete(fd); return E.SUCCESS; }
  iov(iovs, n, f) {
    const dv = this.dv;
    let total = 0;
    for (let i = 0; i < n; i++) {
      const p = dv.getUint32(iovs + 8 * i, true), len = dv.getUint32(iovs + 8 * i + 4, true);
      const got = f(p, len);
      total += got;
      if (got < len) break;
    }
    return total;
  }
  w_fd_write(fd, iovs, n, nw) { return this.pwrite(fd, iovs, n, null, nw); }
  w_fd_pwrite(fd, iovs, n, at, nw) { return this.pwrite(fd, iovs, n, Number(at), nw); }
  pwrite(fd, iovs, n, at, nw) {
    const d = this.fds.get(fd);
    if (!d) return E.BADF;
    if (d.std !== undefined) {
      const t = this.iov(iovs, n, (p, len) => { (fd === 2 ? this.err : this.out).push(this.u8.slice(p, p + len)); return len; });
      this.dv.setUint32(nw, t, true); return E.SUCCESS;
    }
    const f = d.node;
    if (f.dir) return E.ISDIR;
    let pos = at !== null ? at : d.append ? f.size : d.pos;
    const t = this.iov(iovs, n, (p, len) => { grow(f, pos + len); f.data.set(this.u8.subarray(p, p + len), pos); pos += len; if (pos > f.size) f.size = pos; return len; });
    if (at === null) d.pos = pos;
    f.mtime = tick();
    this.dv.setUint32(nw, t, true); return E.SUCCESS;
  }
  w_fd_read(fd, iovs, n, nr) { return this.pread(fd, iovs, n, null, nr); }
  w_fd_pread(fd, iovs, n, at, nr) { return this.pread(fd, iovs, n, Number(at), nr); }
  pread(fd, iovs, n, at, nr) {
    const d = this.fds.get(fd);
    if (!d) return E.BADF;
    if (d.std !== undefined) { this.dv.setUint32(nr, 0, true); return E.SUCCESS; }
    const f = d.node;
    if (f.dir) return E.ISDIR;
    let pos = at !== null ? at : d.pos;
    const t = this.iov(iovs, n, (p, len) => { const k = Math.max(0, Math.min(len, f.size - pos)); this.u8.set(f.data.subarray(pos, pos + k), p); pos += k; return k; });
    if (at === null) d.pos = pos;
    this.dv.setUint32(nr, t, true); return E.SUCCESS;
  }
  w_fd_seek(fd, off, whence, ptr) {
    const d = this.fds.get(fd);
    if (!d) return E.BADF;
    if (d.std !== undefined) return E.SPIPE;
    const base = whence === 0 ? 0 : whence === 1 ? d.pos : d.node.size;
    const pos = base + Number(off);
    if (pos < 0) return E.INVAL;
    d.pos = pos; this.dv.setBigUint64(ptr, BigInt(pos), true); return E.SUCCESS;
  }
  w_fd_tell(fd, ptr) { const d = this.fds.get(fd); if (!d) return E.BADF; this.dv.setBigUint64(ptr, BigInt(d.pos || 0), true); return E.SUCCESS; }
  w_fd_readdir(fd, buf, len, cookie, used) {
    const d = this.fds.get(fd);
    if (!d || !d.node || !d.node.dir) return E.NOTDIR;
    const entries = [[".", d.node], ["..", d.node], ...d.node.dir];
    const dv = this.dv, u8 = this.u8;
    let o = 0;
    for (let i = Number(cookie); i < entries.length && o < len; i++) {
      const [name, node] = entries[i], b = this.enc.encode(name), head = new DataView(new ArrayBuffer(24));
      head.setBigUint64(0, BigInt(i + 1), true); head.setBigUint64(8, node.ino, true); head.setUint32(16, b.length, true);
      head.setUint8(20, node.dir ? FT.DIR : FT.FILE);
      const all = new Uint8Array(24 + b.length); all.set(new Uint8Array(head.buffer)); all.set(b, 24);
      const k = Math.min(all.length, len - o);
      u8.set(all.subarray(0, k), buf + o); o += k;
    }
    dv.setUint32(used, o, true); return E.SUCCESS;
  }
  w_path_open(fd, dirflags, p, n, oflags, rb, ri, fdflags, out) {
    const path = this.resolve(fd, p, n);
    if (path === null) return E.BADF;
    const w = this.fs.walk(path);
    if (!w) return E.NOENT;
    let [parent, name, node] = w;
    if (node && (oflags & 4) && (oflags & 1)) return E.EXIST;
    if (!node) {
      if (!(oflags & 1)) return E.NOENT;
      if (!parent || !parent.dir) return E.NOTDIR;
      node = mkfile(); parent.dir.set(name, node); parent.mtime = tick();
    }
    if ((oflags & 2) && !node.dir) return E.NOTDIR;
    if (node.dir && (rb & 64n) && !(oflags & 2)) {}  // reading a folder as a file is refused at read time
    if ((oflags & 8) && !node.dir) { node.size = 0; node.mtime = tick(); }
    const fdn = this.next++;
    this.fds.set(fdn, { node, path: path, pos: 0, append: !!(fdflags & 1) });
    this.dv.setUint32(out, fdn, true); return E.SUCCESS;
  }
  w_path_filestat_get(fd, flags, p, n, ptr) {
    const path = this.resolve(fd, p, n);
    if (path === null) return E.BADF;
    const w = this.fs.walk(path);
    if (!w || !w[2]) return E.NOENT;
    return this.stat(ptr, w[2], false);
  }
  w_path_create_directory(fd, p, n) {
    const path = this.resolve(fd, p, n), w = path !== null && this.fs.walk(path);
    if (!w) return E.NOENT;
    if (w[2]) return E.EXIST;
    w[0].dir.set(w[1], mkdir()); w[0].mtime = tick(); return E.SUCCESS;
  }
  w_path_remove_directory(fd, p, n) {
    const path = this.resolve(fd, p, n), w = path !== null && this.fs.walk(path);
    if (!w || !w[2]) return E.NOENT;
    if (!w[2].dir) return E.NOTDIR;
    if (w[2].dir.size) return E.NOTEMPTY;
    w[0].dir.delete(w[1]); return E.SUCCESS;
  }
  w_path_unlink_file(fd, p, n) {
    const path = this.resolve(fd, p, n), w = path !== null && this.fs.walk(path);
    if (!w || !w[2]) return E.NOENT;
    if (w[2].dir) return E.ISDIR;
    w[0].dir.delete(w[1]); return E.SUCCESS;
  }
  w_path_rename(fd, p, n, fd2, q, m) {
    const a = this.resolve(fd, p, n), b = this.resolve(fd2, q, m);
    const wa = a !== null && this.fs.walk(a), wb = b !== null && this.fs.walk(b);
    if (!wa || !wa[2] || !wb || !wb[0]) return E.NOENT;
    if (wb[2] && wb[2].dir && wb[2].dir.size) return E.NOTEMPTY;
    wa[0].dir.delete(wa[1]); wb[0].dir.set(wb[1], wa[2]); return E.SUCCESS;
  }
  w_path_readlink() { return E.INVAL; }
}

// the mtime of a pax extended header ("LEN mtime=S.FRACTION\n" records) in nanoseconds, or null
function paxMtime(text) {
  const m = /(?:^|\n)\d+ mtime=(\d+)(?:\.(\d{1,9}))?\n/.exec(text);
  return m ? BigInt(m[1]) * 1000000000n + BigInt((m[2] || "").padEnd(9, "0")) : null;
}

function grow(f, need) {
  if (need <= f.data.length) return;
  const d = new Uint8Array(Math.max(need, f.data.length * 2, 4096));
  d.set(f.data.subarray(0, f.size)); f.data = d;
}

function concat(parts) {
  const n = parts.reduce((a, p) => a + p.length, 0), out = new Uint8Array(n);
  let o = 0;
  for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
}
