
// ---- GUI-R5: the IPC transport (gui-host docs/GUI-D-DESIGN.md sections 3 and 5). Appended to the shim instead of
// fmn_transport_wasm.js for the GUI host's native page (B5): the program is native C on the host's program thread (runtime/fmn_host.h,
// R4a), reached through window.firmianaChannel, which the host injects at document start:
//   firmianaChannel.post(item)      an asynchronous item to the program (the channel numbers and queues it until acknowledged)
//   firmianaChannel.decode(d)       a synchronous request: d = [hid, "snapshot", [chains]]; answers { f: r } or { m: misses }
//   firmianaChannel.call(item)      R5b, optional: a synchronous request that runs item; answers { b: items } (below)
//   firmianaChannel.onbatch = f     f(items): the program's hook calls, in order
//
// ---- R5b: synchronous calls (the SYNC REPLY FORMAT). In Elm (and on the WASM page) an event's update runs inside the listener: its
// port outputs come before the listener returns, a stopPropagation event draws at once, and the update of an animation frame registers
// the next frame before the animator does. When the channel has call(), every item that runs the program goes through it instead of
// post(), and the items of the reply are applied before call() returns (inside the listener, the frame callback or the animator):
//   "send" (the listener's message after a decode r > 0), "raf" (an animation frame of the program's subscription), "frame" (the
//   animator's draw), "req" (a diverted link), "url" (popstate), "glob" (Browser.Events), "port" (an incoming port's send), "done",
//   "cmp", "hd", "hp", "fd" (answers of the page and the host). Posted as before: "start", "stop", "drop", "rel", "more".
//   reply { b: [items] }: program-to-page items (the batch items below, "T" removed by the channel), applied here in order. Each
//   item reaches the page once, by a batch or by a reply; the items of earlier batches the page has not applied yet come first.
// Without call() (an older host) they are posted: the update's items then follow the listener (gui-host's XFAILs before R5b).
// A call made while a reply's or a batch's items are being applied (an event fired by a patch) appends its reply to them (below).
// Wire format, proposed for the host (gui-host src/host.c CHANNEL_JS and src/rx.c; the decode request's form, "s" and "q", kept):
//   request  {"s": SEQ, "q": [the unacknowledged items], "c": ITEM, "o": LAST}
//            ITEM gets the sequence number SEQ (as the same item posted would); LAST: the number of the last program item the page
//            has applied (0: none). Program items are numbered 1, 2, ... from each fmn_rx_start (a restart begins at 1 again).
//   reply    {"a": ACK, "n": FIRST, "b": [ITEMS], "w": W}, or {"e": "text"} as for decode (call() throws it)
//            a: as decode's (every page item up to ACK applied); b: every program item numbered after LAST, the first one FIRST: the
//            items of a batch already sent but not yet applied by the page, then the call's own; w: a batch's BUSY (1: the program
//            has work left, slices or a park or held items; their items come in batches).
//   batches  window.__firmianaBatch(DOC, ACK, ITEMS, BUSY, FIRST): FIRST, the number of ITEMS[0]; the page skips the items numbered at
//            or below the last it applied (a reply carried them).
//   The host (program thread): applies the request's q items in order (all of them: they come before the call), then ITEM with
//   fmn_rx_budget(4) before its fmn_rx_* call (fmn_rx_event_send, fmn_rx_raf, fmn_rx_frame, ...). Within the budget the reply has every
//   item of the call. Past it (-3) the reply
//   has the items so far and w 1, and the program goes on with fmn_rx_continue as after any -3 (the rest of the update's items, port
//   outputs included, follow the listener: the asynchronous path). An ITEM that cannot run now (the request came through
//   decode_poll during a call, or the program is parked on -4) is queued as a posted item would be (held while parked) and the reply
//   is the undelivered items with w 1. A failure (-2) is its "x" item in b. The UI thread never waits for more than the budget plus
//   one step: the page is not frozen by a long update.
// Holding, yield slices, timers and the -4 park are the program thread's (fmn_host.h), so later() is always false here.
//
// Page to program (items; the channel puts the sequence number first). The fmn_rx_* call each stands for, in fmn_host.h's terms:
//   ["start", "flags", given, "href", "root"]  fmn_rx_dom_root(root, base64, "" none) before fmn_rx_start(flags, given, href)
//   ["send", ticket, [chains], sync]   fmn_rx_event_send          ["drop", ticket]  fmn_rx_event_drop    ["rel", id]  ..._release
//   ["glob", token, id, "json"]        fmn_rx_global_event        ["more", id, "json"]  fmn_rx_dom_more ("": nothing new)
//   ["done", token, ok, "text"]        fmn_rx_dom_done            ["raf", token, time]  fmn_rx_raf          ["frame"]  fmn_rx_frame
//   ["url", "href"]  fmn_rx_url_change                            ["req", "href"]  fmn_rx_url_request
//   ["port", id, "json"]               fmn_rx_send (no attachments: a Vector goes as an array of its numbers)
//   ["cmp", token, ok, "text"]         fmn_rx_complete            ["hd", token, "base64"]  fmn_rx_http_done
//   ["hp", token, "text"]              fmn_rx_http_progress       ["fd", token, "base64"]  fmn_rx_file_done
//   ["stop"]                           fmn_rx_stop                ["cont"]  fmn_rx_continue after "y" (GUI-R4f2)
// The synchronous decode is fmn_rx_event_decode (then fmn_rx_event_misses when it gives -1); its chains are always [], since the
// listener walks its eventNode chain only after the decode: a result r > 0 (ticket << 3 | 1, | 2 stopPropagation, | 4
// preventDefault: FMN_RX_EV_*) leaves the message waiting under the ticket r >> 3 until the page's "send" (sync = r & 2) or "drop".
// Program to page (batch items, the hooks of fmn_rx_hooks):
//   ["i", kind, "ports"]  fmn_rx_dom_kind and fmn_rx_ports, once, after start
//   ["x", code, "text"]   the program failed (-2: fmn_rx_error_code, fmn_rx_error); the page's init throws it when it comes first
//   ["p", "base64"] dom_patch   ["s", bits] dom_step   ["t", "title"] dom_title   ["l", target, "name", token] dom_listen
//   ["u", token] dom_unlisten   ["m", id, "misses"] dom_more (the call returned -4: the page answers "more" at once)
//   ["e", id] dom_end   ["r", token] dom_raf   ["rc", token] dom_raf_cancel   ["c", "op\treq", token] dom_call   ["n", op, "url"] nav
//   ["o", port, "json"] port_out   ["hs", "kind", "req", token] host_start   ["hc", token] host_cancel
//   ["h", "base64", token] http_start   ["fh", file] file_hold   ["fx", file] file_release   ["fr", op, file, token] file_read
//   ["fs", multiple, "accept", token] file_select   ["fw", "what", "base64"] file_download
//   ["y"]  the host's: the call ended at fmn_rx_out_yield after the "o" before it (R4g); the page answers with call(["cont"])
// nav_href and host_zone are answered natively (R6; the program's tm_gmtoff); stdout and stderr are the program's own.
// The program's kind is needed before start (the root it takes over): options.kind, else firmianaChannel.kind; the "i" item must agree.

function fmnB64(u8) {
  let s = "";
  for (let i = 0; i < u8.length; i += 0x8000) s += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000));
  return btoa(s);
}
function fmnUnB64(t) {
  const s = atob(t), u = new Uint8Array(s.length);
  for (let i = 0; i < s.length; i++) u[i] = s.charCodeAt(i);
  return u;
}

async function fmnProgram(options, page, ctx) {
  const ch = options.channel || (typeof firmianaChannel !== "undefined" ? firmianaChannel : null);
  if (ch === null) throw new Error("a native page needs the host's firmianaChannel");
  const kind = options.kind != null ? options.kind : ch.kind != null ? ch.kind : null;
  if (kind === null) throw new Error("a native page needs the program's kind (the option kind, or firmianaChannel.kind)");
  let dead = false, root = null, info = null, waiting = [], failure = null;
  let readyDone = null, readyFail = null;
  const ready = new Promise((resolve, reject) => { readyDone = resolve; readyFail = reject; });
  const post = (...item) => { if (!dead) ch.post(item); };
  // R5b: the items that run the program go synchronously when the channel can (the reply's items are applied before call returns)
  const call = typeof ch.call === "function" ? (...item) => { if (!dead) run(ch.call(item).b || []); } : post;
  // a typed array in a port value goes as an array of its numbers (W3 attachments over the channel: GUI-d4)
  const replacer = (_k, v) => (ArrayBuffer.isView(v) && !(v instanceof DataView)
    ? Array.from(v, (b) => (typeof b === "bigint" ? (JSON.rawJSON ? JSON.rawJSON(b.toString()) : Number(b)) : b)) : v);
  const fail = (e) => { if (failure === null) failure = e; };
  const apply = (it) => {
    switch (it[0]) {
      case "p": page.patch(fmnUnB64(it[1])); break;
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
      case "h": page.httpStart(fmnUnB64(it[1]), it[2]); break;
      case "fh": page.fileHold(it[1]); break;
      case "fx": page.fileRelease(it[1]); break;
      case "fr": page.fileRead(it[1], it[2], it[3]); break;
      case "fs": page.fileSelect(it[1], it[2], it[3]); break;
      case "fw": page.fileDownload(it[1], fmnUnB64(it[2])); break;
      case "y": call("cont"); break;      // GUI-R4f2: the host's fmn_rx_out_yield: the port's subscriber has run (its sends went)
      default: ctx.warn("an unknown item from the program: " + JSON.stringify(it[0]));
    }
  };
  // the program's batches: applied in order once the page has its ports (items after "i" wait for program.ports()); an exception
  // of a port subscriber is thrown after the batch, as the WASM transport throws it when the program's call returns. R5b: a call()
  // made while items are being applied (an event fired by a patch: blur on remove) has its reply appended to the running batch, as
  // the WASM program, inside its call there, runs that event's update after the call's own work
  let running = null;
  const run = (items) => {
    if (running !== null) { for (const it of items) running.push(it); return; }
    running = items.slice();
    try { for (let i = 0; i < running.length; i++) one(running[i]); } finally { running = null; }
    if (failure !== null) { const e = failure; failure = null; throw e; }
  };
  const one = (it) => {
    if (it[0] === "i") {
      if (info !== null) return;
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
  };
  ch.onbatch = run;

  const program = {
    get dead() { return dead; },
    later: () => false,
    events: true,
    hasFiles: typeof fmnFile === "function",
    // GUI-R5c: elm/file's drop of the handles the program has not held waits for this (its hold, fh, may come in a later batch)
    settled: typeof ch.settled === "function" ? () => ch.settled() : null,
    kind: () => kind,
    domRoot(b) { root = b; },
    start(text, given) {
      post("start", text, given ? 1 : 0, page.href(), root === null ? "" : fmnB64(root));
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
        call("port", id, text === undefined ? "null" : text);
      };
    },
    decode(hid, text) {
      const r = ch.decode([hid, text, []]);
      return r.m !== undefined ? r.m : r.f;
    },
    eventSend(ticket, chains, sync) { call("send", ticket, chains.slice(), sync ? 1 : 0); },
    drop(ticket) { post("drop", ticket); },
    release(id) { post("rel", id); },
    globalEvent(token, id, text) { call("glob", token, id, text); },
    domDone(token, ok, text) { call("done", token, ok, text); },
    raf(token, t) { call("raf", token, t); },
    frame() { call("frame"); },
    urlChange(href) { call("url", href); },
    urlRequest(href) { call("req", href); },
    complete(token, ok, text) { call("cmp", token, ok, text); },
    httpDone(token, raw) { call("hd", token, fmnB64(raw)); },
    httpProgress(token, text) { call("hp", token, text); },
    fileDone(token, make) { call("fd", token, fmnB64(make())); },
    stop() {
      if (dead) return 0;
      post("stop");
      dead = true;
      page.stopping();
      page.teardown();                                            // the program's own teardown items find nothing left
      return 0;
    },
    debugComplete(token, ok, text) { call("cmp", token, ok, text); return null; },
    ignored() { return 0; },
  };
  return program;
}
