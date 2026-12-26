// GUI-R5: a stand-in for the GUI host's native side, to test the IPC transport (runtime/fmn_transport_ipc.js) without GTK. It gives
// a firmianaChannel (post, decode, onbatch, kind) whose program is the WASM reactor of the same program behind the item protocol of
// fmn_transport_ipc.js (the fmn_rx_* calls of runtime/fmn_host.h, answered here by the reactor's fmn_wasm_* exports, and the hooks as
// batch items). Each item is applied at once, both ways (a hook's item reaches onbatch inside the program's call, a page item runs
// the program inside post), so the IPC page's DOM equals the WASM page's step by step; the real host's asynchronous batches are
// GUI-d2's. dom_more is answered synchronously: the "m" item goes to the page inside the import and its "more" answer is read back
// (the native program parks on -4 and reruns instead). nav_href and host_zone are answered here, as natively (R6, tm_gmtoff).
//   const ch = await ipcChannel(wasmBytes, { env, stdout, stderr, async, call })      then the page's init({ channel: ch, ... })
// ch.log: the items both ways, ["page", item] and ["prog", item], for tests.
// R5b: async: true makes it asynchronous as the real host is: posted items run on a later macrotask (setImmediate, which drive.mjs
// counts for its flush) and the program's items reach onbatch as batches on a later macrotask; a decode first runs the items posted
// before it (the request's "q"); "more" still runs at once (dom_more stays synchronous here). call: true adds firmianaChannel.call
// (runtime/fmn_transport_ipc.js, R5b): the posted items, then the item, at once; the reply's b is every item not yet delivered.
// GUI-R4g: in async mode a port output ("o") reaches the page at once with the items before it, and the page's items during that
// delivery (its subscriber's sends) run at once, nested, as the GUI host gives them with fmn_rx_out_yield; outYield: false: batched.
// GUI-R5c: firmianaChannel.settled() (settled: false leaves it out, as an older host).

export async function ipcChannel(bytes, options = {}) {
  const enc = new TextEncoder(), dec = new TextDecoder("utf-8", { ignoreBOM: true });
  const sinks = { 1: options.stdout || ((t) => process.stdout.write(t)), 2: options.stderr || ((t) => process.stderr.write(t)) };
  const decoders = { 1: new TextDecoder("utf-8", { ignoreBOM: true }), 2: new TextDecoder("utf-8", { ignoreBOM: true }) };
  const env = Object.entries(options.env || {}).map(([k, v]) => k + "=" + v);
  let ex = null, dead = false, sink = null, early = [], href = "about:blank", timer = null, timerAt = 0, posted = false, more = null;
  const log = [];
  if (process.env.IPC_HOST_LOG) {                // debugging: every item both ways on stderr
    const push = log.push.bind(log);
    log.push = (e) => { process.stderr.write("ipc " + e[0] + " " + JSON.stringify(e[1]).slice(0, 160) + "\n"); return push(e); };
  }
  const mem = () => new DataView(ex.memory.buffer);
  const view = (p, n) => new Uint8Array(ex.memory.buffer, p, n);
  const text = (p, n) => dec.decode(view(p, n));
  const cstr = (p) => { const b = new Uint8Array(ex.memory.buffer); let e = p; while (b[e]) e++; return dec.decode(b.subarray(p, e)); };
  const b64 = (u8) => Buffer.from(u8).toString("base64");
  const unb64 = (t) => new Uint8Array(Buffer.from(t, "base64"));
  const deliver = (items) => { if (sink) sink(items); else early.push(items); };
  const progQ = [], pageQ = [];
  let delivering = false, pumping = false, nested = 0;
  const emit = (item) => {
    log.push(["prog", item]);
    if (!options.async || item[0] === "m") { deliver([item]); return; }
    if (item[0] === "o" && options.outYield !== false) {   // GUI-R4g: as the host with fmn_rx_out_yield: the port value goes to the
      progQ.push(item);                                     // page at once, and what its subscriber sends runs nested (below)
      nested++;
      try { deliver(progQ.splice(0)); } finally { nested--; }
      return;
    }
    progQ.push(item);
    if (!delivering) { delivering = true; setImmediate(() => { delivering = false; if (progQ.length) deliver(progQ.splice(0)); }); }
  };
  const withBytes = (b, f) => {
    const p = ex.fmn_wasm_alloc(b.length);
    if (p === 0) throw new RangeError("no memory");
    view(p, b.length).set(b);
    try { return f(p, b.length); } finally { if (!dead) ex.fmn_wasm_free(p); }
  };
  const withText = (t, f) => withBytes(enc.encode(t), f);
  // a call that runs the program: its result as fmn_host.h's (a delay, -1, -2 failure, -3 slice spent)
  const run = (f) => {
    if (dead) return;
    let r = f();
    if (r === -2) {
      const code = ex.fmn_wasm_error_code(), why = cstr(ex.fmn_wasm_error());
      r = ex.fmn_wasm_next();
      emit(["x", code, why]);
    }
    if (r === -3) { r = -1; if (!posted) { posted = true; setImmediate(() => { posted = false; run(() => ex.fmn_wasm_continue()); }); } }
    const at = r >= 0 ? performance.now() + r : Infinity;
    if (timer !== null && !(r >= 0 && timerAt <= at)) { clearTimeout(timer); timer = null; }
    if (r >= 0 && timer === null) { timer = setTimeout(() => { timer = null; run(() => ex.fmn_wasm_tick()); }, r); timerAt = at; }
  };
  const wasi = {
    fd_write(fd, iovs, iovsLen, nwritten) {
      const dv = mem();
      let total = 0;
      for (let i = 0; i < iovsLen; i++) {
        const p = dv.getUint32(iovs + 8 * i, true), n = dv.getUint32(iovs + 8 * i + 4, true);
        if (sinks[fd]) sinks[fd](decoders[fd].decode(view(p, n), { stream: true }));
        total += n;
      }
      dv.setUint32(nwritten, total, true);
      return sinks[fd] ? 0 : 8;
    },
    fd_close() { return 0; },
    fd_seek() { return 70; },
    fd_fdstat_get(fd, p) {
      if (fd > 2) return 8;
      const dv = mem();
      dv.setUint8(p, 2); dv.setUint16(p + 2, 0, true);
      dv.setBigUint64(p + 8, 0xffffffffffffffffn, true); dv.setBigUint64(p + 16, 0xffffffffffffffffn, true);
      return 0;
    },
    clock_time_get(id, _precision, out) {
      const ms = id === 0 ? Date.now() : performance.now();
      const w = Math.floor(ms);     // GUI-R4f: exact; ms * 1e6 as a double drops ns at today's epoch (1.7e18 > 2^53), and libc's truncation then read 1 ms early
      mem().setBigUint64(out, BigInt(w) * 1000000n + BigInt(Math.round((ms - w) * 1e6)), true);
      return 0;
    },
    environ_sizes_get(countP, sizeP) {
      const dv = mem();
      dv.setUint32(countP, env.length, true);
      dv.setUint32(sizeP, env.reduce((s, e) => s + enc.encode(e).length + 1, 0), true);
      return 0;
    },
    environ_get(ptrs, buf) {
      const dv = mem();
      env.forEach((e, i) => {
        const b = enc.encode(e);
        dv.setUint32(ptrs + 4 * i, buf, true);
        view(buf, b.length).set(b); dv.setUint8(buf + b.length, 0);
        buf += b.length + 1;
      });
      return 0;
    },
    args_sizes_get(countP, sizeP) { const dv = mem(); dv.setUint32(countP, 0, true); dv.setUint32(sizeP, 0, true); return 0; },
    args_get() { return 0; },
    random_get(p, n) { crypto.getRandomValues(view(p, n)); return 0; },
    proc_exit(code) { dead = true; throw new Error("the program ended with exit code " + code); },
  };
  const firmiana = {
    host_zone(offP, buf, cap) {
      mem().setInt32(offP, -(new Date()).getTimezoneOffset(), true);
      const b = enc.encode(Intl.DateTimeFormat().resolvedOptions().timeZone);
      if (cap > 0) view(buf, Math.min(cap, b.length)).set(b.subarray(0, Math.min(cap, b.length)));
      return b.length;
    },
    nav_href(buf, cap) {
      const b = enc.encode(href);
      if (b.length <= cap) view(buf, b.length).set(b);
      return b.length;
    },
    nav(op, p, n) {
      const url = text(p, n);
      if (op === 0 || op === 1) href = new URL(url, href).href;     // R6: pushUrl and replaceUrl change the location natively
      emit(["n", op, url]);
    },
    host_start(kp, kn, rp, rn, token) { emit(["hs", text(kp, kn), text(rp, rn), token]); },
    host_cancel(token) { emit(["hc", token]); },
    http_start(p, n, token) { emit(["h", b64(view(p, n)), token]); },
    file_hold(file) { emit(["fh", file]); },
    file_release(file) { emit(["fx", file]); },
    file_read(op, file, token) { emit(["fr", op, file, token]); },
    file_select(multiple, p, n, token) { emit(["fs", multiple, text(p, n), token]); },
    file_download(wp, wn, p, n) { emit(["fw", text(wp, wn), b64(view(p, n))]); },
    dom_step(bits) { emit(["s", bits]); },
    dom_title(p, n) { emit(["t", text(p, n)]); },
    dom_listen(target, p, n, token) { emit(["l", target, text(p, n), token]); },
    dom_unlisten(token) { emit(["u", token]); },
    dom_end(id) { emit(["e", id]); },
    dom_raf(token) { emit(["r", token]); },
    dom_raf_cancel(token) { emit(["rc", token]); },
    dom_call(p, n, token) { emit(["c", text(p, n), token]); },
    dom_patch(p, n) { emit(["p", b64(view(p, n))]); },
    dom_more(id, p, n, outp) {
      more = { id, answer: null };
      emit(["m", id, text(p, n)]);
      const t = more.answer;
      more = null;
      if (t === null || t === "") return -1;
      const b = enc.encode(t), q = ex.fmn_wasm_alloc(b.length);
      if (q === 0) return -1;
      view(q, b.length).set(b);
      mem().setUint32(outp, q, true);
      return b.length;
    },
    port_out(id, p, n, _att, natt) {
      if (natt !== 0) throw new Error("ipc_host: Vector attachments are not carried (GUI-d4)");
      emit(["o", id, text(p, n)]);
    },
  };
  const instance = await WebAssembly.instantiate(await WebAssembly.compile(bytes), { wasi_snapshot_preview1: wasi, firmiana });
  ex = instance.exports;
  if (ex._initialize) ex._initialize();

  const apply = (it) => {
    const k = it[0];
    if (k === "start") {
      const [, flags, given, h, root] = it;
      href = h;
      if (root !== "" && ex.fmn_wasm_dom_root) withBytes(unb64(root), (p, n) => ex.fmn_wasm_dom_root(p, n));
      let failed = false;
      run(() => { const r = withText(flags, (p, n) => ex.fmn_wasm_start(p, n, given)); failed = r === -2; return r; });
      if (!failed) emit(["i", ex.fmn_wasm_dom_kind ? ex.fmn_wasm_dom_kind() : 0, cstr(ex.fmn_wasm_ports())]);
      return;
    }
    if (dead) return;
    switch (k) {
      case "more":
        if (more === null || more.id !== it[1]) throw new Error("ipc_host: a more item without its dom_more");
        more.answer = it[2];
        break;
      case "send": {
        const chains = it[2], q = chains.length ? ex.fmn_wasm_alloc(4 * chains.length) : 0;
        if (q) new Uint32Array(ex.memory.buffer, q, chains.length).set(chains);
        try { run(() => ex.fmn_wasm_event_send(it[1], q, chains.length, it[3])); } finally { if (q && !dead) ex.fmn_wasm_free(q); }
        break;
      }
      case "drop": ex.fmn_wasm_event_drop(it[1]); break;
      case "rel": ex.fmn_wasm_event_release(it[1]); break;
      case "glob": withText(it[3], (p, n) => run(() => ex.fmn_wasm_global_event(it[1], it[2], p, n))); break;
      case "done": withText(it[3], (p, n) => run(() => ex.fmn_wasm_dom_done(it[1], it[2], p, n))); break;
      case "raf": run(() => ex.fmn_wasm_raf(it[1], it[2])); break;
      case "frame": run(() => ex.fmn_wasm_frame()); break;
      case "url": href = it[1]; run(() => ex.fmn_wasm_url_change()); break;
      case "req": withText(it[1], (p, n) => run(() => ex.fmn_wasm_url_request(p, n))); break;
      case "port": withText(it[2], (p, n) => run(() => ex.fmn_wasm_send(it[1], p, n, 0, 0))); break;
      case "cmp": withText(it[3], (p, n) => run(() => ex.fmn_wasm_complete(it[1], it[2], p, n))); break;
      case "hd": withBytes(unb64(it[2]), (p, n) => run(() => ex.fmn_wasm_http_done(it[1], p, n))); break;
      case "hp": withText(it[2], (p, n) => run(() => ex.fmn_wasm_http_progress(it[1], p, n))); break;
      case "fd": withBytes(unb64(it[2]), (p, n) => run(() => ex.fmn_wasm_file_done(it[1], p, n))); break;
      case "stop": if (timer !== null) clearTimeout(timer); ex.fmn_wasm_stop(); dead = true; break;
      default: throw new Error("ipc_host: unknown page item " + JSON.stringify(k));
    }
  };
  const pump = () => { while (pageQ.length) apply(pageQ.shift()); };
  const ch = {
    kind: ex.fmn_wasm_dom_kind ? ex.fmn_wasm_dom_kind() : 0,
    log,
    post(item) {
      log.push(["page", item]);
      if (!options.async || nested > 0 || item[0] === "more") { apply(item); return; }
      pageQ.push(item);
      if (!pumping) { pumping = true; setImmediate(() => { pumping = false; pump(); }); }
    },
    decode(d) {
      log.push(["page", ["decode", d[0], d[2]]]);
      pump();
      const r = withText(d[1], (p, n) => ex.fmn_wasm_event_decode(d[0], p, n));
      return r === -1 ? { m: JSON.parse(cstr(ex.fmn_wasm_event_misses())) } : { f: r };
    },
    get onbatch() { return sink; },
    set onbatch(f) { sink = f; if (sink && early.length) { const e = early; early = []; for (const b of e) sink(b); } },
  };
  // GUI-R5c: settled() as the host's (src/host.c): resolved once every posted item has run and every program item reached the page
  // (here: no posted item queued and no batch pending, checked on later macrotasks); options.settled === false leaves it out
  if (options.settled !== false) ch.settled = () => new Promise((resolve) => {
    const look = () => { if (!pumping && !delivering && pageQ.length === 0 && progQ.length === 0) resolve(); else setImmediate(look); };
    look();
  });
  if (options.call) ch.call = (item) => {
    log.push(["page", ["call"].concat(item)]);
    pump();
    apply(item);
    return { b: progQ.splice(0) };
  };
  return ch;
}
