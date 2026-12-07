
// ---- WEB-http: elm/http's requests (runtime/fic_http.h, runtime/fic_wasm_http.h, core-packages/elm/http/Http.fic). Appended to the
// shim (WasmReactor). A request comes from the import http_start as one byte array: a JSON text (u32 LE length first: method, url,
// headers, timeout, cred, type, track, mime, body) and the body's binary segments. It is sent with an XMLHttpRequest exactly as Elm's
// _Http_toTask sends it (elm/http 2.0.0: the same listeners in the same order, open, headers, timeout, responseType, withCredentials,
// Content-Type, send), so results, errors and progress equal Elm's. Where there is no XMLHttpRequest (node without jsdom, Deno,
// service workers) fetch sends it instead: no upload progress (no Sending events), Timeout from an AbortSignal timer.
// The answer (done) is the raw response of Http.fic ficResponse: kind 0 BadUrl_ (url), 1 Timeout_, 2 NetworkError_, 3 a response
// (status u32; responseURL, statusText, getAllResponseHeaders(), each u32 length + UTF-8; the body: u32 length + bytes, the text as
// UTF-8 for responseType "", the ArrayBuffer for "arraybuffer"). Progress events of a tracked request go as text ("S sent size",
// "R received size computable"). Both go back on a later microtask, never inside the program's call. A cancel (Http.cancel through
// Process.kill, or app.stop()) aborts the signal: as Elm's `xhr.__isAborted = true; xhr.abort()`, nothing more is reported.
// fileBody and filePart (WEB-file): the body's JSON names the File by its handle ({"f": token}, a part {"n": key, "f": token});
// fileOf gives the File object (runtime/fic_wasm_file.js), sent as Elm sends it: xhr.send(file), FormData.append(key, file).
function ficHttp(done, progress, warn, fileOf) {
  // FIX-bom: dec keeps its default (a leading BOM is dropped): it decodes the fetch fallback's response text as XMLHttpRequest,
  // and so Elm, does. The request's JSON begins with "{".
  const enc = new TextEncoder(), dec = new TextDecoder();
  const u32 = (n) => { const b = new Uint8Array(4); new DataView(b.buffer).setUint32(0, n >>> 0, true); return b; };
  const concat = (parts) => {
    const out = new Uint8Array(parts.reduce((s, p) => s + p.length, 0));
    let o = 0;
    for (const p of parts) { out.set(p, o); o += p.length; }
    return out;
  };
  const str = (s) => { const b = enc.encode(s); return [u32(b.length), b]; };
  const kind = (k, rest = []) => concat([new Uint8Array([k]), ...rest]);
  const response = (status, url, statusText, headers, body) =>
    kind(3, [u32(status), ...str(url), ...str(statusText), ...str(headers), u32(body.length), body]);
  const bodyBytes = (type, v) =>
    type === "arraybuffer" ? (v ? new Uint8Array(v) : new Uint8Array(0)) : enc.encode(v == null ? "" : String(v));

  function decode(req) {
    const dv = new DataView(req.buffer, req.byteOffset, req.byteLength);
    const n = dv.getUint32(0, true);
    const meta = JSON.parse(dec.decode(req.subarray(4, 4 + n)));
    const count = dv.getUint32(4 + n, true), segs = [];
    let o = 8 + n;
    for (let i = 0; i < count; i++) {
      const len = dv.getUint32(o, true);
      segs.push(req.slice(o + 4, o + 4 + len));
      o += 4 + len;
    }
    return { meta, segs };
  }

  // Elm's xhr.send(request.body.b): undefined, the string, the bytes (a DataView in Elm), a File, a FormData (Blob parts with their
  // type, Files)
  function payload(b, segs) {
    if (b === null) return undefined;
    if (b.s !== undefined) return b.s;
    if (b.b !== undefined) return new DataView(segs[b.b].buffer);
    if (b.f !== undefined) return fileOf(b.f);
    const form = new FormData();
    for (const p of b.p) {
      if (p.s !== undefined) form.append(p.n, p.s);
      else if (p.f !== undefined) form.append(p.n, fileOf(p.f));
      else form.append(p.n, new Blob([segs[p.b]], { type: p.m }));
    }
    return form;
  }

  function startXhr(XHR, meta, segs, signal, answer, report) {
    const xhr = new XHR();
    let aborted = false;
    xhr.addEventListener("error", () => answer(kind(2)));
    xhr.addEventListener("timeout", () => answer(kind(1)));
    xhr.addEventListener("load", () =>
      answer(response(xhr.status, xhr.responseURL, xhr.statusText, xhr.getAllResponseHeaders(), bodyBytes(meta.type, xhr.response))));
    if (meta.track) {                                            // Elm's _Http_track
      xhr.upload.addEventListener("progress", (e) => { if (!aborted) report("S " + e.loaded + " " + e.total); });
      xhr.addEventListener("progress", (e) => {
        if (!aborted) report("R " + e.loaded + " " + e.total + " " + (e.lengthComputable ? 1 : 0));
      });
    }
    try {
      xhr.open(meta.method, meta.url, true);
    } catch (e) {
      return answer(kind(0, str(meta.url)));
    }
    for (const [k, v] of meta.headers) xhr.setRequestHeader(k, v);
    xhr.timeout = meta.timeout || 0;
    xhr.responseType = meta.type;
    xhr.withCredentials = meta.cred;
    meta.mime && xhr.setRequestHeader("Content-Type", meta.mime);
    signal.addEventListener("abort", () => { aborted = true; xhr.abort(); });
    xhr.send(payload(meta.body, segs));
  }

  // the fallback: fetch (no upload progress; download progress from the body's stream)
  function startFetch(meta, segs, signal, answer, report) {
    let url;
    try { url = new URL(meta.url, globalThis.location ? globalThis.location.href : undefined).href; }
    catch (e) { return answer(kind(0, str(meta.url))); }
    const ctrl = new AbortController();
    let timedOut = false, timer = null;
    signal.addEventListener("abort", () => ctrl.abort());
    if (meta.timeout > 0) timer = setTimeout(() => { timedOut = true; ctrl.abort(); }, meta.timeout);
    const headers = new Headers();
    for (const [k, v] of meta.headers) headers.append(k, v);
    if (meta.mime) headers.set("Content-Type", meta.mime);
    const body = payload(meta.body, segs);
    (async () => {
      try {
        const r = await fetch(url, { method: meta.method, headers, body, signal: ctrl.signal,
                                     credentials: meta.cred ? "include" : "same-origin" });
        const size = +(r.headers.get("content-length") || 0), computable = r.headers.has("content-length");
        const chunks = [];
        let got = 0;
        if (r.body && r.body.getReader) {
          const reader = r.body.getReader();
          for (;;) {
            const { done: end, value } = await reader.read();
            if (end) break;
            chunks.push(value); got += value.length;
            if (meta.track && !signal.aborted) report("R " + got + " " + (computable ? size : 0) + " " + (computable ? 1 : 0));
          }
        } else chunks.push(new Uint8Array(await r.arrayBuffer()));
        const all = concat(chunks);
        const lines = [];
        r.headers.forEach((v, k) => lines.push(k + ": " + v));
        const text = meta.type === "arraybuffer" ? all : enc.encode(dec.decode(all));
        answer(response(r.status, r.url, r.statusText, lines.join("\r\n"), text));
      } catch (e) {
        answer(kind(timedOut ? 1 : 2));
      } finally {
        if (timer !== null) clearTimeout(timer);
      }
    })();
  }

  return {
    start(req, token, signal) {
      const { meta, segs } = decode(req);
      let ended = false;
      const later = (f) => Promise.resolve().then(f);
      const answer = (raw) => { if (ended || signal.aborted) return; ended = true; later(() => done(token, raw)); };
      const report = (text) => { if (!ended && !signal.aborted) later(() => progress(token, text)); };
      const XHR = globalThis.XMLHttpRequest;
      if (typeof XHR === "function") startXhr(XHR, meta, segs, signal, answer, report);
      else startFetch(meta, segs, signal, answer, report);
    },
  };
}
