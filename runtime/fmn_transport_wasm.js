
// ---- GUI-R5: the WASM transport (gui-host docs/GUI-D-DESIGN.md section 3). Appended to the shim (WasmReactor) for NAME.mjs and the
// WASM pages: the program is the WASM instance. Everything that touches its exports, its memory or WASI is here, with WASM-yield's
// call(), the held outside events (later) and their MessageChannel continuation, and the timer of the returned deadlines. The page
// side (the shim) gets JavaScript values. The code is the shim's before R5, moved, so a WASM page behaves as before.

const WASM_FILE = "__FMN_WASM_FILE__";

async function loadModule(src) {
  if (src instanceof WebAssembly.Module) return src;
  if (src instanceof ArrayBuffer || ArrayBuffer.isView(src)) return WebAssembly.compile(src);
  const url = src != null ? new URL(String(src), import.meta.url) : new URL(WASM_FILE, import.meta.url);
  if (isNode && url.protocol === "file:") {
    const { readFile } = await import("node:fs/promises");
    return WebAssembly.compile(await readFile(url));
  }
  const resp = await fetch(url);
  return WebAssembly.compileStreaming ? WebAssembly.compileStreaming(resp) : WebAssembly.compile(await resp.arrayBuffer());
}

async function fmnProgram(options, page, ctx) {
  const mod = await loadModule(options.wasm);
  const sinks = ctx.sinks, warn = ctx.warn;
  // FIX-bom: a leading U+FEFF of a program's string is a character, as in Elm; without ignoreBOM a TextDecoder drops it
  const decoders = { 1: new TextDecoder("utf-8", { ignoreBOM: true }), 2: new TextDecoder("utf-8", { ignoreBOM: true }) };
  const env = Object.entries(options.env || {}).map(([k, v]) => k + "=" + v);
  const enc = new TextEncoder(), dec = new TextDecoder("utf-8", { ignoreBOM: true });
  let ex = null, dead = false, timer = null, timerAt = 0, pending = null;
  let more = false, posted = false;                               // WASM-yield: work queued at a budget stop; a continuation posted
  let inCall = 0, flushing = false, stopAfterCall = false;        // WASM-yield: calls in progress (a nested send is never held);
  const held = [];                                                // a held event runs; the outside events held while work is queued
  const later = (fn) => { if (inCall > 0 || flushing || (!more && held.length === 0)) return false; held.push(fn); return true; };
  const mem = () => new DataView(ex.memory.buffer);
  const bytes = (p, n) => new Uint8Array(ex.memory.buffer, p, n);
  // FIX-r2c (R2 #2): fmn_wasm_alloc gives 0 when the memory cannot grow (past 4 GB, or where a browser refuses); never write through
  // it. alloc throws a RangeError, as the Vector port path does; the callers fail the task, or end the program, where one waits.
  const tooBig = (n) => new RangeError(n + " bytes do not fit in the program's memory");
  const alloc = (n) => { const p = ex.fmn_wasm_alloc(n); if (p === 0) throw tooBig(n); return p; };
  const cstr = (p) => { const b = new Uint8Array(ex.memory.buffer); let e = p; while (b[e]) e++; return dec.decode(b.subarray(p, e)); };

  const wasi = {
    fd_write(fd, iovs, iovsLen, nwritten) {
      const dv = mem();
      let total = 0;
      for (let i = 0; i < iovsLen; i++) {
        const p = dv.getUint32(iovs + 8 * i, true), n = dv.getUint32(iovs + 8 * i + 4, true);
        if (sinks[fd]) sinks[fd](decoders[fd].decode(bytes(p, n), { stream: true }));
        total += n;
      }
      dv.setUint32(nwritten, total, true);
      return sinks[fd] ? 0 : 8;                                   // EBADF
    },
    fd_close() { return 0; },
    fd_seek() { return 70; },                                     // ESPIPE
    fd_fdstat_get(fd, p) {
      if (fd > 2) return 8;
      const dv = mem();
      dv.setUint8(p, 2); dv.setUint16(p + 2, 0, true);            // a character device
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
        bytes(buf, b.length).set(b); dv.setUint8(buf + b.length, 0);
        buf += b.length + 1;
      });
      return 0;
    },
    args_sizes_get(countP, sizeP) { const dv = mem(); dv.setUint32(countP, 0, true); dv.setUint32(sizeP, 0, true); return 0; },
    args_get() { return 0; },
    random_get(p, n) { crypto.getRandomValues(bytes(p, n)); return 0; },
    proc_exit(code) { dead = true; throw new FmnExit(code); },
  };
  const wasiImports = new Proxy(wasi, { get: (t, k) => t[k] || (() => 52) });      // ENOSYS

  // the imports of module "firmiana": their arguments out of the memory, to the page side; results back into it
  const firmiana = {
    // WEB-misc: Time.here and getZoneName (Firmiana.Mono.WebMisc.patchZone) as Elm's kernels read them: the offset now in minutes east
    // of UTC at offP (int32), the name of Intl's timeZone into buf (at most cap bytes); the result is the name's length in bytes,
    // -1 when Intl throws or gives no string (Elm's catch: Offset)
    host_zone(offP, buf, cap) {
      mem().setInt32(offP, -(new Date()).getTimezoneOffset(), true);
      let name;
      try { name = Intl.DateTimeFormat().resolvedOptions().timeZone; } catch (e) { return -1; }
      if (typeof name !== "string") return -1;
      const b = enc.encode(name);
      if (cap > 0) bytes(buf, Math.min(cap, b.length)).set(b.subarray(0, Math.min(cap, b.length)));
      return b.length;
    },
    host_start(kp, kn, rp, rn, token) { page.hostStart(dec.decode(bytes(kp, kn)), dec.decode(bytes(rp, rn)), token); },
    http_start(p, n, token) { page.httpStart(bytes(p, n).slice(), token); },
    file_hold(file) { page.fileHold(file); },
    file_release(file) { page.fileRelease(file); },
    file_read(op, file, token) { page.fileRead(op, file, token); },
    file_select(multiple, p, n, token) { page.fileSelect(multiple, dec.decode(bytes(p, n)), token); },
    file_download(wp, wn, p, n) { page.fileDownload(dec.decode(bytes(wp, wn)), bytes(p, n).slice()); },
    host_cancel(token) { page.hostCancel(token); },
    dom_step(bits) { page.step(bits); },
    dom_title(p, n) { page.title(dec.decode(bytes(p, n))); },
    // DOM-d: location.href into buf (at most cap bytes); the result is its length in bytes
    nav_href(buf, cap) {
      const b = enc.encode(page.href());
      if (b.length <= cap) bytes(buf, b.length).set(b);
      return b.length;
    },
    nav(op, p, n) { page.nav(op, dec.decode(bytes(p, n))); },
    dom_listen(target, p, n, token) { page.listen(target, dec.decode(bytes(p, n)), token); },
    dom_end(id) { page.end(id); },
    dom_unlisten(token) { page.unlisten(token); },
    // DOM-d: the live event's snapshot grown by the misses (JSON) of a decoder; its bytes at *outp (fmn_wasm_alloc'd), else -1
    dom_more(id, p, n, outp) {
      const t = page.more(id, dec.decode(bytes(p, n)));
      if (t === null) return -1;
      const b = enc.encode(t), q = ex.fmn_wasm_alloc(b.length);
      if (q === 0) {                                              // G2: the decoder sees no more; the program ends after this call
        warn("an event of " + b.length + " bytes does not fit in the program's memory; the program has ended");
        if (pending === null) pending = tooBig(b.length);
        stopSoon();
        return -1;
      }
      bytes(q, b.length).set(b);
      mem().setUint32(outp, q, true);
      return b.length;
    },
    dom_call(p, n, token) { page.call(dec.decode(bytes(p, n)), token); },
    dom_raf(token) { page.raf(token); },
    dom_raf_cancel(token) { page.rafCancel(token); },
    // DOM-b: a frame's patches (copied out of the memory first)
    dom_patch(p, n) { page.patch(bytes(p, n).slice()); },
    port_out(id, p, n, att, natt) {
      const text = dec.decode(bytes(p, n));
      let arrays = null;
      if (natt !== 0) {                                           // copy every attachment out before any subscriber runs
        const dv = mem();
        arrays = [];
        for (let k = 0; k < natt; k++) arrays.push(vectorOut(dv.getUint32(att + 12 * k, true), dv.getUint32(att + 12 * k + 4, true), dv.getUint32(att + 12 * k + 8, true)));
      }
      page.portOut(id, text, arrays, (e) => { if (pending === null) pending = e; });
    },
  };

  const instance = await WebAssembly.instantiate(mod, { wasi_snapshot_preview1: wasiImports, firmiana });
  ex = instance.exports;
  if (ex._initialize) ex._initialize();

  // every call into the program: the result is the next deadline (a delay in ms), -1 for none, -2 for a failure
  const call = (f, cont = false) => {
    if (dead) throw new Error("the program has ended");
    if (more && !cont && inCall === 0) { more = false; ex.fmn_wasm_yield_finish(); }     // WASM-yield: an entry that is not held
    let r;
    inCall++;
    try { r = f(); } finally { inCall--; if (inCall === 0 && stopAfterCall) stopNow(); }
    if (dead) { if (pending !== null) { const e = pending; pending = null; throw e; } return null; }   // R2 #3: stopped after the call
    let failure = null;
    if (r === -2) { failure = { code: ex.fmn_wasm_error_code(), text: cstr(ex.fmn_wasm_error()) }; r = ex.fmn_wasm_next(); }
    if (r === -3) { more = true; r = -1; if (!posted) { posted = true; yieldPost(); } }   // WASM-yield: no timer until the work ends
    // DOM-b: a timer already armed for no later than the new deadline stays (re-arming a due timer would cost node's 1 ms minimum
    // and run it after timers set since, where Elm's own setTimeout would have run in order)
    const at = r >= 0 ? performance.now() + r : Infinity;
    if (timer !== null && !(r >= 0 && timerAt <= at)) { clearTimeout(timer); timer = null; }
    if (r >= 0 && timer === null) { timer = setTimeout(tick, r); timerAt = at; }
    if (pending !== null) { const e = pending; pending = null; throw e; }
    return failure;
  };
  // ---- W3: vectors. Element kinds as runtime/fmn_ports_api.h enum fmn_el, by the letters of the payload's type description
  const EL = { c: 0, h: 1, n: 2, i: 3, C: 4, H: 5, N: 6, W: 7, g: 8, f: 9 };
  const SIZE = [1, 2, 4, 8, 1, 2, 4, 8, 4, 8];
  const NATIVE = [Int8Array, Int16Array, Int32Array, null, Uint8Array, Uint16Array, Uint32Array, BigUint64Array, Float32Array, Float64Array];
  const RANGE = [[-128, 127], [-32768, 32767], [-2147483648, 2147483647], null, [0, 255], [0, 65535], [0, 4294967295]];
  const vectorOut = (el, p, n) => {
    const buf = ex.memory.buffer.slice(p, p + n * SIZE[el]);      // a copy: a later call may grow the memory
    if (el !== 3) return new NATIVE[el](buf);
    const w = new Int32Array(buf), out = new Float64Array(n);      // Int: one rounding of the 64 bit value, as Number(BigInt)
    for (let i = 0; i < n; i++) out[i] = w[2 * i + 1] * 4294967296 + (w[2 * i] >>> 0);
    return out;
  };
  const isTyped = (x) => ArrayBuffer.isView(x) && !(x instanceof DataView);
  // the bytes of x as a vector of kind el (natural width), or null when an element does not fit (the decoder then explains it)
  const vectorBytes = (el, x) => {
    const n = x.length;
    if (el === 9 && x instanceof Float64Array || el === 8 && x instanceof Float32Array || el === 7 && x instanceof BigUint64Array
        || el === 3 && x instanceof BigInt64Array || el !== 3 && RANGE[el] && x instanceof NATIVE[el])
      return new Uint8Array(x.buffer, x.byteOffset, n * SIZE[el]);  // exactly the kind: no checks
    if (el === 3) {
      const buf = new ArrayBuffer(8 * n), w = new Int32Array(buf), b = new BigInt64Array(buf);
      for (let i = 0; i < n; i++) {
        const e = x[i];
        if (typeof e === "number" && Number.isInteger(e) && e >= -9223372036854775808 && e < 9223372036854775808) {
          const hi = Math.floor(e / 4294967296); w[2 * i] = e - hi * 4294967296; w[2 * i + 1] = hi;
        } else if (typeof e === "bigint" && e >= -9223372036854775808n && e < 9223372036854775808n) b[i] = e;
        else return null;
      }
      return new Uint8Array(buf);
    }
    const out = new NATIVE[el](n);
    for (let i = 0; i < n; i++) {
      let e = x[i];
      if (el === 7) {
        if (typeof e === "bigint" ? e < 0n || e > 18446744073709551615n : !(Number.isSafeInteger(e) && e >= 0)) return null;
        out[i] = BigInt(e);
      } else if (el >= 8) {
        if (typeof e !== "number") return null;
        out[i] = e;
      } else {
        if (typeof e === "bigint") e = e >= RANGE[el][0] && e <= RANGE[el][1] ? Number(e) : 0.5;
        if (typeof e !== "number" || !Number.isInteger(e) || e < RANGE[el][0] || e > RANGE[el][1]) return null;
        out[i] = e;
      }
    }
    return new Uint8Array(out.buffer);
  };
  // the type description of a port (runtime/fmn_ports.h fmn_pd_explain) as a tree; w: the subtree has a numeric Vector or a Json.Value
  const parseDesc = (d) => {
    let i = 0;
    const go = () => {
      const k = d[i++];
      let t;
      if (k === "m" || k === "l" || k === "a" || k === "V") { t = { k, e: go() }; t.el = k === "V" && t.e.k in EL ? EL[t.e.k] : -1; t.w = t.el >= 0 || t.e.w; }
      else if (k === "t") { const n = +d[i++], es = []; for (let j = 0; j < n; j++) es.push(go()); t = { k, es, w: es.some((e) => e.w) }; }
      else if (k === "r") {
        const c = d.indexOf(":", i), n = +d.slice(i, c), fs = new Map();
        i = c + 1;
        for (let j = 0; j < n; j++) { const q = d.indexOf("=", i), name = d.slice(i, q); i = q + 1; fs.set(name, go()); }
        t = { k, fs, w: [...fs.values()].some((e) => e.w) };
      } else t = { k, w: k === "v" };
      return t;
    };
    return go();
  };
  const PH = 18446744073709551615n;                                // the K-th vector: the literal PH - 10 K (runtime/fmn_wasm_vec.c)
  const numbers = (x) => "[" + Array.from(x, (e) => (typeof e === "bigint" ? e.toString() : JSON.stringify(e) ?? "null")).join(",") + "]";
  // inside a Json.Value: a typed array is an array of its numbers (Word64 and BigInt64 exact when JSON.rawJSON exists)
  const valueReplacer = (_k, v) => (isTyped(v) ? (v instanceof BigInt64Array || v instanceof BigUint64Array
    ? Array.from(v, (b) => (JSON.rawJSON ? JSON.rawJSON(b.toString()) : Number(b))) : Array.from(v)) : v);
  // JSON text of x at a position of type t; a numeric Vector there becomes a placeholder and an entry of hs
  const encode = (t, x, hs) => {
    if (!t.w) return JSON.stringify(x);
    if (t.k === "v") return JSON.stringify(x, valueReplacer);
    if (t.k === "m") return x === null ? "null" : encode(t.e, x, hs);
    if (t.k === "V" && t.el >= 0) {
      if (!isTyped(x) && !Array.isArray(x)) return JSON.stringify(typeof x === "bigint" ? Number(x) : x);   // never a placeholder
      const b = vectorBytes(t.el, x);
      if (b === null) return numbers(x);
      const h = ex.fmn_wasm_vector_alloc(t.el, x.length);
      if (h === 0) throw new RangeError("a Vector of " + x.length + " elements does not fit in the program's memory");
      hs.push(h);
      if (b.length) bytes(ex.fmn_wasm_vector_data(h), b.length).set(b);
      return (PH - 10n * BigInt(hs.length - 1)).toString();
    }
    if (t.k === "V" || t.k === "l" || t.k === "a" || t.k === "t") {
      if (!Array.isArray(x)) return JSON.stringify(x);
      const parts = [];
      for (let i = 0; i < x.length; i++) {
        const et = t.k === "t" ? t.es[i] : t.e;
        parts.push((et ? encode(et, x[i], hs) : JSON.stringify(x[i])) ?? "null");
      }
      return "[" + parts.join(",") + "]";
    }
    if (x === null || typeof x !== "object" || Array.isArray(x) || typeof x.toJSON === "function" || x instanceof Number || x instanceof String || x instanceof Boolean)
      return JSON.stringify(x);                                   // t.k === "r", and not a record: the decoder refuses it
    const parts = [];
    for (const k of Object.keys(x)) {
      const ft = t.fs.get(k), s = ft ? encode(ft, x[k], hs) : JSON.stringify(x[k]);
      if (s !== undefined) parts.push(JSON.stringify(k) + ":" + s);
    }
    return "{" + parts.join(",") + "}";
  };

  const tick = () => { timer = null; if (!dead && !later(tick)) call(() => ex.fmn_wasm_tick()); };
  // WASM-yield: the continuation's macrotask, then the held events in order while no work is queued (an event that throws leaves
  // the rest for the next task)
  const resume = () => {
    posted = false;
    if (dead) return;
    if (more) { more = false; call(() => ex.fmn_wasm_continue(), true); }
    while (!more && !dead && held.length) {
      const fn = held.shift();
      flushing = true;
      try { fn(); } catch (e) { if (held.length && !posted) { posted = true; yieldPost(); } throw e; } finally { flushing = false; }
    }
  };
  const yieldPost = (() => {
    if (isNode && typeof setImmediate === "function") return () => setImmediate(resume);
    if (typeof MessageChannel === "undefined") return () => setTimeout(resume, 0);
    const ch = new MessageChannel();
    ch.port1.onmessage = resume;
    return () => ch.port2.postMessage(0);
  })();
  const withText = (text, f, hs = []) => {
    let p = 0, q = 0, b = null;
    try {
      b = enc.encode(text);
      p = alloc(b.length);
      bytes(p, b.length).set(b);
      if (hs.length) { q = alloc(4 * hs.length); new Uint32Array(ex.memory.buffer, q, hs.length).set(hs); }
    } catch (e) {                                                 // nothing was sent: the vectors are still ours
      if (!dead) { for (const h of hs) ex.fmn_wasm_vector_free(h); if (p) ex.fmn_wasm_free(p); }
      throw e;
    }
    try { return f(p, b.length, q, hs.length); } finally { if (!dead) { ex.fmn_wasm_free(p); if (q) ex.fmn_wasm_free(q); } }
  };

  // R2 #3: inside a call the C side refuses the stop; it runs when the outermost call returns (call), -1 meanwhile
  const stop = () => {
    if (dead) return 0;
    if (inCall > 0) { stopAfterCall = true; return -1; }
    return stopNow();
  };
  function stopNow() {
    stopAfterCall = false;
    if (dead) return 0;
    if (timer !== null) { clearTimeout(timer); timer = null; }
    if (more) { more = false; ex.fmn_wasm_yield_drop(); }         // WASM-yield: the queued work and the held events are dropped
    held.length = 0;
    page.stopping();                                              // R2 #2
    const rc = ex.fmn_wasm_stop();
    dead = true;
    if (rc === -3) page.teardown();                               // refused (a trap left a call open): the host side's teardown
    return rc;
  }
  // G2: a stop asked for by the host inside a call of the program
  function stopSoon() { if (inCall > 0) stopAfterCall = true; else queueMicrotask(() => { if (!dead) stop(); }); }

  const program = {
    get dead() { return dead; },
    later,
    events: !!ex.fmn_wasm_event_decode,
    hasFiles: !!ex.fmn_wasm_file_done,
    kind: () => (ex.fmn_wasm_dom_kind ? ex.fmn_wasm_dom_kind() : 0),
    domRoot: ex.fmn_wasm_dom_root ? (b) => {
      const p = alloc(b.length);                                  // R2 #2: else init throws
      bytes(p, b.length).set(b);
      ex.fmn_wasm_dom_root(p, b.length);
      ex.fmn_wasm_free(p);
    } : null,
    start: (text, given) => withText(text, (p, n) => call(() => ex.fmn_wasm_start(p, n, given ? 1 : 0))),
    ports: () => JSON.parse(cstr(ex.fmn_wasm_ports())),
    sender(id, name, desc) {
      const type = parseDesc(desc);
      const send = (incomingValue) => {
        const hs = [];
        let text;
        try { text = encode(type, incomingValue, hs); }
        catch (e) { if (!dead) for (const h of hs) ex.fmn_wasm_vector_free(h); throw e; }
        if (text === undefined) text = "null";
        const fail = (f) => new Error(f.code === -2 ? "Trying to send an unexpected type of value through port `" + name + "`:\n" + f.text : f.text);
        // WASM-yield: held while work is queued; the value is read now and, without vectors, decoded now (Elm's error at once)
        if (!hs.length && later(() => { const f = withText(text, (p, n) => call(() => ex.fmn_wasm_send(id, p, n, 0, 0))); if (f) throw fail(f); })) {
          let checked;
          try { checked = withText(text, (p, n) => ex.fmn_wasm_check(id, p, n)); }
          catch (e) { held.pop(); throw e; }                     // G1: a value that does not fit is not delivered later
          if (checked === -2) {
            held.pop();
            throw fail({ code: ex.fmn_wasm_error_code(), text: cstr(ex.fmn_wasm_error()) });
          }
          return;
        }
        if (hs.length && later(() => send(incomingValue))) { for (const h of hs) ex.fmn_wasm_vector_free(h); return; }
        const f = withText(text, (p, n, q, nh) => call(() => ex.fmn_wasm_send(id, p, n, q, nh)), hs);
        if (f) throw fail(f);
      };
      return send;
    },
    // DOM-c: one decode round, the text copied into the memory right after the allocation, before any other call
    decode(hid, text) {
      const b = enc.encode(text), p = alloc(b.length);           // R2 #2: else the listener throws, the event is lost
      bytes(p, b.length).set(b);
      const r = ex.fmn_wasm_event_decode(hid, p, b.length);
      ex.fmn_wasm_free(p);
      return r !== -1 ? r : JSON.parse(cstr(ex.fmn_wasm_event_misses()));
    },
    eventSend(ticket, chains, sync) {
      const q = chains.length ? ex.fmn_wasm_alloc(4 * chains.length) : 0;
      if (chains.length && !q) { ex.fmn_wasm_event_drop(ticket); throw tooBig(4 * chains.length); }    // R2 #2
      if (q) new Uint32Array(ex.memory.buffer, q, chains.length).set(chains);
      try { call(() => ex.fmn_wasm_event_send(ticket, q, chains.length, sync ? 1 : 0)); }
      finally { if (q && !dead) ex.fmn_wasm_free(q); }
    },
    drop(ticket) { if (!dead) ex.fmn_wasm_event_drop(ticket); },
    // F1 (R2-fable): a held send names chain ids; while any send is held, a release waits behind it (inside a call and during the
    // flush too), so the id is not reused by another Html.map before the send runs. The queued entry releases directly.
    release(id) {
      if (dead) return;
      if (held.length) {
        held.push(() => { if (!dead) ex.fmn_wasm_event_release(id); });
        if (!posted && !flushing) { posted = true; yieldPost(); }
      }
      else ex.fmn_wasm_event_release(id);
    },
    globalEvent(token, id, text) { withText(text, (q, m) => call(() => ex.fmn_wasm_global_event(token, id, q, m))); },
    domDone(token, ok, text) { withText(text, (q, m) => call(() => ex.fmn_wasm_dom_done(token, ok, q, m))); },
    raf(token, t) { call(() => ex.fmn_wasm_raf(token, t)); },
    frame() { call(() => ex.fmn_wasm_frame(), true); },
    urlChange(_href) { call(() => ex.fmn_wasm_url_change()); },
    urlRequest(href) { withText(href, (q, m) => call(() => ex.fmn_wasm_url_request(q, m))); },
    complete(token, ok, text) {
      let sent = false;
      try { withText(text, (p, n) => { sent = true; return call(() => ex.fmn_wasm_complete(token, ok, p, n)); }); }
      catch (e) {                                                 // R2 #2: the answer does not fit; the binding fails
        if (sent || dead || !(e instanceof RangeError)) throw e;
        withText("the answer (" + e.message + ")", (p, n) => call(() => ex.fmn_wasm_complete(token, 0, p, n)));
      }
    },
    httpDone(token, raw) {
      let p = ex.fmn_wasm_alloc(raw.length);
      if (p === 0) {                                              // R2 #2: the request fails with NetworkError
        warn("an Http response of " + raw.length + " bytes does not fit in the program's memory; the request fails with NetworkError");
        raw = new Uint8Array([2]);
        p = alloc(1);
      }
      bytes(p, raw.length).set(raw);
      try { call(() => ex.fmn_wasm_http_done(token, p, raw.length)); } finally { if (!dead) ex.fmn_wasm_free(p); }
    },
    httpProgress(token, text) { withText(text, (p, n) => call(() => ex.fmn_wasm_http_progress(token, p, n))); },
    fileDone(token, make) {
      const raw = make(), p = ex.fmn_wasm_alloc(raw.length);
      if (p === 0) {                                              // R2 #2: a File task cannot fail (Task x); the program ends
        warn("a File of " + raw.length + " bytes does not fit in the program's memory; the program has ended");
        stop();
        throw tooBig(raw.length);
      }
      bytes(p, raw.length).set(raw);
      try { call(() => ex.fmn_wasm_file_done(token, p, raw.length)); } finally { if (!dead) ex.fmn_wasm_free(p); }
    },
    stop,
    debugComplete(token, ok, text) {
      const f = withText(text, (p, n) => call(() => ex.fmn_wasm_complete(token, ok, p, n)));
      return f ? { code: f.code, text: f.text } : null;
    },
    ignored() { return ex.fmn_wasm_host_ignored(); },
  };
  return program;
}
