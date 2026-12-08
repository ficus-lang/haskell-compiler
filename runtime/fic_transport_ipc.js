
// ---- GUI-R5: the IPC transport (gui-host docs/GUI-D-DESIGN.md sections 3 and 5). Appended to the shim instead of
// fic_transport_wasm.js for the GUI host's native page (B5): the program is native C on the host's program thread (runtime/fic_host.h,
// R4a), reached through window.ficusChannel, which the host injects at document start:
//   ficusChannel.post(item)      an asynchronous item to the program (the channel numbers and queues it until acknowledged)
//   ficusChannel.decode(d)       the one synchronous request: d = [hid, "snapshot", [chains]]; answers { f: r } or { m: misses }
//   ficusChannel.onbatch = f     f(items): the program's hook calls, in order
// Holding, yield slices, timers and the -4 park are the program thread's (fic_host.h), so later() is always false here.
//
// Page to program (items; the channel puts the sequence number first). The fic_rx_* call each stands for, in fic_host.h's terms:
//   ["start", "flags", given, "href", "root"]  fic_rx_dom_root(root, base64, "" none) before fic_rx_start(flags, given, href)
//   ["send", ticket, [chains], sync]   fic_rx_event_send          ["drop", ticket]  fic_rx_event_drop    ["rel", id]  ..._release
//   ["glob", token, id, "json"]        fic_rx_global_event        ["more", id, "json"]  fic_rx_dom_more ("": nothing new)
//   ["done", token, ok, "text"]        fic_rx_dom_done            ["raf", token, time]  fic_rx_raf          ["frame"]  fic_rx_frame
//   ["url", "href"]  fic_rx_url_change                            ["req", "href"]  fic_rx_url_request
//   ["port", id, "json"]               fic_rx_send (no attachments: a Vector goes as an array of its numbers)
//   ["cmp", token, ok, "text"]         fic_rx_complete            ["hd", token, "base64"]  fic_rx_http_done
//   ["hp", token, "text"]              fic_rx_http_progress       ["fd", token, "base64"]  fic_rx_file_done
//   ["stop"]                           fic_rx_stop
// The synchronous decode is fic_rx_event_decode (then fic_rx_event_misses when it gives -1); its chains are always [], since the
// listener walks its eventNode chain only after the decode: a result r > 0 (ticket << 3 | 1, | 2 stopPropagation, | 4
// preventDefault: FIC_RX_EV_*) leaves the message waiting under the ticket r >> 3 until the page's "send" (sync = r & 2) or "drop".
// Program to page (batch items, the hooks of fic_rx_hooks):
//   ["i", kind, "ports"]  fic_rx_dom_kind and fic_rx_ports, once, after start
//   ["x", code, "text"]   the program failed (-2: fic_rx_error_code, fic_rx_error); the page's init throws it when it comes first
//   ["p", "base64"] dom_patch   ["s", bits] dom_step   ["t", "title"] dom_title   ["l", target, "name", token] dom_listen
//   ["u", token] dom_unlisten   ["m", id, "misses"] dom_more (the call returned -4: the page answers "more" at once)
//   ["e", id] dom_end   ["r", token] dom_raf   ["rc", token] dom_raf_cancel   ["c", "op\treq", token] dom_call   ["n", op, "url"] nav
//   ["o", port, "json"] port_out   ["hs", "kind", "req", token] host_start   ["hc", token] host_cancel
//   ["h", "base64", token] http_start   ["fh", file] file_hold   ["fx", file] file_release   ["fr", op, file, token] file_read
//   ["fs", multiple, "accept", token] file_select   ["fw", "what", "base64"] file_download
// nav_href and host_zone are answered natively (R6; the program's tm_gmtoff); stdout and stderr are the program's own.
// The program's kind is needed before start (the root it takes over): options.kind, else ficusChannel.kind; the "i" item must agree.

function ficB64(u8) {
  let s = "";
  for (let i = 0; i < u8.length; i += 0x8000) s += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000));
  return btoa(s);
}
function ficUnB64(t) {
  const s = atob(t), u = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) u[i] = s.charCodeAt(i);
  return u;
}

async function ficProgram(options, page, ctx) {
  const ch = options.channel || (typeof ficusChannel !== "undefined" ? ficusChannel : null);
  if (ch === null) throw new Error("a native page needs the host's ficusChannel");
  const kind = options.kind != null ? options.kind : ch.kind != null ? ch.kind : null;
  if (kind === null) throw new Error("a native page needs the program's kind (the option kind, or ficusChannel.kind)");
  let dead = false, root = null, info = null, waiting = [], failure = null;
  let readyDone = null, readyFail = null;
  const ready = new Promise((resolve, reject) => { readyDone = resolve; readyFail = reject; });
  const post = (...item) => { if (!dead) ch.post(item); };
  // a typed array in a port value goes as an array of its numbers (W3 attachments over the channel: GUI-d4)
  const replacer = (_k, v) => (ArrayBuffer.isView(v) && !(v instanceof DataView)
    ? Array.from(v, (b) => (typeof b === "bigint" ? (JSON.rawJSON ? JSON.rawJSON(b.toString()) : Number(b)) : b)) : v);
  const fail = (e) => { if (failure === null) failure = e; };
  const apply = (it) => {
    switch (it[0]) {
      case "p": page.patch(ficUnB64(it[1])); break;
      case "s": page.step(it[1]); break;
      case "t": page.title(it[1]); break;
      case "l": page.listen(it[1], it[2], it[3]); break;
      case "u": page.unlisten(it[1]); break;
      case "m": { const t = page.more(it[1], it[2]); post("more", it[1], t === null ? "" : t); break; }
      case "e": page.end(it[1]); break;
      case "r": page.raf(it[1]); break;
      case "rc": page.rafCancel(it[1]); break;
      case "c": page.call(it[1], it[2]); break;
      case "n": page.nav(it[1], it[2]); break;
      case "o": page.portOut(it[1], it[2], null, fail); break;
      case "hs": page.hostStart(it[1], it[2], it[3]); break;
      case "hc": page.hostCancel(it[1]); break;
      case "h": page.httpStart(ficUnB64(it[1]), it[2]); break;
      case "fh": page.fileHold(it[1]); break;
      case "fx": page.fileRelease(it[1]); break;
      case "fr": page.fileRead(it[1], it[2], it[3]); break;
      case "fs": page.fileSelect(it[1], it[2], it[3]); break;
      case "fw": page.fileDownload(it[1], ficUnB64(it[2])); break;
      default: ctx.warn("an unknown item from the program: " + JSON.stringify(it[0]));
    }
  };
  // the program's batches: applied in order once the page has its ports (items after "i" wait for program.ports()); an exception
  // of a port subscriber is thrown after the batch, as the WASM transport throws it when the program's call returns
  const run = (items) => {
    for (const it of items) {
      if (it[0] === "i") {
        if (info !== null) continue;
        info = { kind: it[1], ports: it[2] };
        if (info.kind !== kind) readyFail(new Error("the page was made for a program of kind " + kind + ", the program's is " + info.kind));
        else readyDone();
      } else if (it[0] === "x") {
        const e = new Error(it[2]);
        dead = true;
        if (info === null) { info = { kind, ports: "[]" }; readyFail(e); }
        else ctx.warn(it[2]);
      } else if (waiting !== null) waiting.push(it);
      else apply(it);
    }
    if (failure !== null) { const e = failure; failure = null; throw e; }
  };
  ch.onbatch = run;

  const program = {
    get dead() { return dead; },
    later: () => false,
    events: true,
    hasFiles: typeof ficFile === "function",
    kind: () => kind,
    domRoot(b) { root = b; },
    start(text, given) {
      post("start", text, given ? 1 : 0, page.href(), root === null ? "" : ficB64(root));
      return null;
    },
    ready,
    ports() {
      const list = JSON.parse(info.ports), items = waiting;
      waiting = null;
      if (items.length) queueMicrotask(() => run(items));   // after init has made the ports
      return list;
    },
    sender(id, _name, _desc) {
      return (incomingValue) => {
        if (dead) throw new Error("the program has ended");
        const text = JSON.stringify(incomingValue, replacer);
        post("port", id, text === undefined ? "null" : text);
      };
    },
    decode(hid, text) {
      const r = ch.decode([hid, text, []]);
      return r.m !== undefined ? r.m : r.f;
    },
    eventSend(ticket, chains, sync) { post("send", ticket, chains.slice(), sync ? 1 : 0); },
    drop(ticket) { post("drop", ticket); },
    release(id) { post("rel", id); },
    globalEvent(token, id, text) { post("glob", token, id, text); },
    domDone(token, ok, text) { post("done", token, ok, text); },
    raf(token, t) { post("raf", token, t); },
    frame() { post("frame"); },
    urlChange(href) { post("url", href); },
    urlRequest(href) { post("req", href); },
    complete(token, ok, text) { post("cmp", token, ok, text); },
    httpDone(token, raw) { post("hd", token, ficB64(raw)); },
    httpProgress(token, text) { post("hp", token, text); },
    fileDone(token, make) { post("fd", token, ficB64(make())); },
    stop() {
      if (dead) return 0;
      post("stop");
      dead = true;
      page.stopping();
      page.teardown();                                            // the program's own teardown items find nothing left
      return 0;
    },
    debugComplete(token, ok, text) { post("cmp", token, ok, text); return null; },
    ignored() { return 0; },
  };
  return program;
}
