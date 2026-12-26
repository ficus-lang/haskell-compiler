// ---- WEB-file: elm/file's host side (runtime/fmn_file.h, runtime/fmn_wasm_file.h, core-packages/elm/file). Appended to the shim
// (WasmReactor); the shim makes one fmnFile at the first use (a File in an event's snapshot, an import of the program, a request of
// Http with a file). A self-contained part: it needs only what `env` gives.
//   env.answer(token, make): the answer of a read or a selection, make() its bytes (the shim's fileDone: when the program takes it,
//     which WASM-yield may hold: a selection makes its handles then, so they are held in the same task)
//   env.doc(): the document (the shim's, else the global one), for the input of File.Select and the link of File.Download
//   env.settled(): GUI-R5c, optional: a promise resolved once the program has answered what the page sent (null: no wait)
//
// Handles. A File object of the host stays here; the program has its handle, a token (generation << 16 | slot, generations 1..32767,
// as W2b's tokens), and its description [token, name, mime, size, lastModified]. One File object has one handle while it is held
// (a WeakMap). The program holds a handle (file_hold) when it makes the File value; it releases it (file_release) when the value
// is freed (its sweep after a call) or the program stops. A handle made here (an event's snapshot, a selection) that the program has
// not held by the end of the current task is released here.
//
// As Elm's kernel (elm/file 1.0.5): File.decoder accepts `value instanceof File` (the global File); Select makes an <input
// type=file> (multiple for files, accept = the MIME list joined by ","), listens for "change", clicks it (a MouseEvent, else IE's
// event on a node put in the body for the click) and answers with event.target.files (a change without files is not answered: in
// Elm it gives undefined); the reads are FileReader's readAsText, readAsArrayBuffer and readAsDataURL, answered on "loadend" (an error
// gives "" or no bytes, where Elm gives null), aborted by a kill; downloads use one <a> node: a Blob of the content with the MIME
// type, an object URL, `download` = the name, click, revoke (msSaveOrOpenBlob where it exists); a URL download sets `download` to "",
// and target = "_blank" when the origin differs (and keeps it, as Elm's shared node does).
function fmnFile(env) {
  const enc = new TextEncoder();
  const slots = [];                                               // { file, gen, live, held }
  const byFile = new WeakMap();                                   // File -> token
  let fresh = [], sweepPosted = false;
  const FileC = () => globalThis.File || (env.doc() && env.doc().defaultView && env.doc().defaultView.File);
  const isFile = (v) => { const F = FileC(); return typeof F === "function" && v instanceof F; };
  const slotOf = (token) => {
    const i = token & 0xFFFF, s = slots[i];
    return token > 0 && s !== undefined && s.live && s.gen === token >>> 16 ? s : null;
  };
  const drop = (token) => {
    const s = slotOf(token);
    if (s === null) return;
    byFile.delete(s.file);
    s.file = null; s.live = false; s.held = false;
    s.gen = s.gen % 32767 + 1;
  };
  // the handles made in this task that the program did not hold go at its end. GUI-R5c: env.settled() (the IPC page: a promise of
  // firmianaChannel.settled(), resolved once the program has answered every item posted so far) delays the drop until then, so a hold
  // the native program sends in a later batch (fh) comes first; without it (the WASM pages) the drop is at the task's end, as before
  const sweepLater = () => {
    if (sweepPosted) return;
    sweepPosted = true;
    queueMicrotask(() => {
      sweepPosted = false;
      const made = fresh;
      fresh = [];
      const sweep = () => { for (const t of made) { const s = slotOf(t); if (s !== null && !s.held) drop(t); } };
      const after = env.settled ? env.settled() : null;
      if (after) after.then(sweep, sweep); else sweep();
    });
  };
  const handle = (file) => {
    const known = byFile.get(file);
    if (known !== undefined && slotOf(known) !== null) return known;
    let i = slots.findIndex((s) => !s.live);
    if (i < 0) {
      if (slots.length >= 65536) throw new Error("elm/file: more than 65536 files held");
      i = slots.length;
      slots.push({ file: null, gen: 1, live: false, held: false });
    }
    const s = slots[i];
    s.file = file; s.live = true; s.held = false;
    const token = (s.gen << 16) | i;
    byFile.set(file, token);
    fresh.push(token);
    sweepLater();
    return token;
  };
  const describe = (file) => [handle(file), String(file.name), String(file.type), +file.size || 0, +file.lastModified || 0];
  const click = (node) => {                                       // Elm's _File_click
    const doc = env.doc(), win = doc && doc.defaultView;
    const ME = globalThis.MouseEvent || (win && win.MouseEvent);
    if (typeof ME === "function") node.dispatchEvent(new ME("click"));
    else {
      const event = doc.createEvent("MouseEvents");
      event.initMouseEvent("click", true, true, win, 0, 0, 0, 0, 0, false, false, false, false, 0, null);
      doc.body.appendChild(node);
      node.dispatchEvent(event);
      doc.body.removeChild(node);
    }
  };
  let downloadNode = null;
  const readers = new Map();                                      // token -> the FileReader of a read

  return {
    isFile,
    live: () => slots.filter((s) => s.live).length,                 // tests: the handles not released (app.debug.files())
    // DOM-c's snapshot of a File (runtime/fmn_wasm_dom.js): its description, under the key "\u0000f"
    describe,
    fileOf: (token) => { const s = slotOf(token); return s === null ? null : s.file; },
    hold(token) { const s = slotOf(token); if (s !== null) s.held = true; },
    release(token) { drop(token); },
    read(op, file, token) {
      const s = slotOf(file);
      if (s === null) { queueMicrotask(() => env.answer(token, () => new Uint8Array(0))); return; }
      const R = globalThis.FileReader || env.doc().defaultView.FileReader;
      const reader = new R();
      readers.set(token, reader);
      reader.addEventListener("loadend", () => {
        if (!readers.has(token)) return;
        readers.delete(token);
        const r = reader.result;
        env.answer(token, () => (op === 1 ? (r ? new Uint8Array(r) : new Uint8Array(0)) : enc.encode(r == null ? "" : String(r))));
      });
      if (op === 0) reader.readAsText(s.file);
      else if (op === 1) reader.readAsArrayBuffer(s.file);
      else reader.readAsDataURL(s.file);
    },
    select(multiple, accept, token) {
      const node = env.doc().createElement("input");
      node.type = "file";
      if (multiple) node.multiple = true;
      node.accept = accept;
      node.addEventListener("change", (event) => {
        const files = event.target.files;
        if (!files || files.length === 0) return;
        const list = multiple ? Array.from(files) : [files[0]];
        env.answer(token, () => enc.encode(JSON.stringify(list.map(describe))));
      });
      click(node);
    },
    // a cancel (kill, stop): a read is aborted (its loadend is not answered); a selection's later change is dropped by the shim
    cancel(token) {
      const reader = readers.get(token);
      if (reader === undefined) return;
      readers.delete(token);
      try { reader.abort(); } catch (e) { /* not reading */ }
    },
    download(what, content) {
      const doc = env.doc(), win = doc.defaultView || globalThis;
      if (downloadNode === null) downloadNode = doc.createElement("a");
      const node = downloadNode;
      if (what[0] === 1) {                                        // _File_downloadUrl
        node.href = what[1];
        node.download = "";
        const loc = globalThis.location || win.location;
        node.origin === loc.origin || (node.target = "_blank");
        click(node);
        return;
      }
      const B = globalThis.Blob || win.Blob, U = globalThis.URL || win.URL, nav = globalThis.navigator || win.navigator;
      const blob = new B([content], { type: what[2] });
      if (nav && nav.msSaveOrOpenBlob) { nav.msSaveOrOpenBlob(blob, what[1]); return; }
      const objectUrl = U.createObjectURL(blob);
      node.href = objectUrl;
      node.download = what[1];
      click(node);
      U.revokeObjectURL(objectUrl);
    },
  };
}
