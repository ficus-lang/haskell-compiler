
// ---- DOM-b (docs/DOM-DESIGN.md section 6): the DOM side of a browser program (Browser.sandbox, Browser.element). Appended to the
// shim (WasmReactor). The program draws in C (view, then elm/virtual-dom's diff, runtime/fic_vdom_diff.h) and hands over one patch
// buffer per frame through the import ficus.dom_patch; this applies it as _VirtualDom_applyPatches does (render, applyFacts,
// applyPatch, applyPatchReorder ported from elm/virtual-dom 1.0.5). Elm finds each patch's DOM node by walking the old virtual tree
// (addDomNodes); the buffer gives the path of child positions instead, resolved for every patch before any is applied (as Elm does).
// KEYED-1 (docs/notes/KEYED-1.md): the page differs from Elm's only where Elm's is not the view's: duplicate keys (the diff in
// runtime/fic_vdom_diff.h has no stale yNextKey at the last new child) and a redraw under Html.lazy (locate below).
// DOM-c (docs/DOM-DESIGN.md section 7): events. A listener is registered as Elm registers it (_VirtualDom_applyEvents: one per node
// and event, passive for Normal and MayStopPropagation handlers, the handler swapped when its constructor stays) and runs
// _VirtualDom_makeCallback through the host (the shim): the handler id and a snapshot of the event go to the program, which decodes;
// then stopPropagation and preventDefault, then the tagger chain ids of the listener's eventNode chain (Elm's objects, kept as Elm
// keeps them: elm_event_node_ref, the tagger patch, the redraw that copies the reference) and the send. An id names an object the
// program keeps alive: it is released when it is replaced, or when its listener or eventNode is collected (FinalizationRegistry).
function ficDom(rootNode, divert) {               // DOM-d: divert, an application's divertHrefToApp (links of `a` elements)
  const doc = rootNode.ownerDocument;
  const dec = new TextDecoder("utf-8", { ignoreBOM: true }), enc = new TextEncoder();
  let root = rootNode;
  const own = ficDomMend();                                      // COMPAT-3: the program's own children (fic_wasm_dom_mend.js)
  own.ownTree(root);
  own.setRoot(root);
  let host = null;                                               // { decode(id, event), send(ticket, chains, sync), drop(ticket), release(id), files(v) }
  const rootEventNode = {};                                      // Elm's sendToApp: no tagger
  const release = (cell) => { const id = cell.id; cell.id = 0; if (id && host) host.release(id); };
  const registry = typeof FinalizationRegistry !== "undefined" ? new FinalizationRegistry(release) : null;
  const newEventNode = (id, parent) => {
    const en = { tagger: id, parent, cell: { id } };
    if (registry) registry.register(en, en.cell);
    return en;
  };
  let passiveSupported = false;
  try {
    doc.defaultView.addEventListener("t", null, Object.defineProperty({}, "passive", { get: () => { passiveSupported = true; return true; } }));
  } catch (e) {}

  // ---- the buffer (runtime/fic_vdom_diff.h): words, then the strings' bytes
  const reader = (buf) => {
    const nw = buf[4] | (buf[5] << 8) | (buf[6] << 16) | (buf[7] << 24);
    const w = new Uint32Array(buf.buffer, buf.byteOffset, nw), bytes = buf.subarray(4 * nw);
    let i = 2;
    const r = {
      w: () => w[i++],
      s: () => { const o = w[i++], n = w[i++]; return dec.decode(bytes.subarray(o, o + n)); },
      f64: () => { const dv = new DataView(new ArrayBuffer(8)); dv.setUint32(0, w[i++], true); dv.setUint32(4, w[i++], true); return dv.getFloat64(0, true); },
    };
    return r;
  };
  const readFacts = (r) => {
    const n = r.w(), items = [];
    for (let j = 0; j < n; j++) {
      const kind = r.w(), key = r.s();
      if (kind === 0) { const h = r.w(); items.push({ kind, key, h, id: h !== 255 ? r.w() : 0 }); }
      else if (kind === 1) items.push({ kind, key, v: r.s() });
      else if (kind === 2) {
        const vt = r.w();
        items.push({ kind, key, v: vt === 0 ? r.s() : vt === 1 ? r.f64() : vt === 2 ? r.w() !== 0 : vt === 3 ? null : JSON.parse(r.s()) });
      } else if (kind === 3) { const has = r.w(); items.push({ kind, key, v: has ? r.s() : undefined }); }
      else { const ns = r.s(), has = r.w(); items.push({ kind, key, ns, v: has ? r.s() : undefined }); }
    }
    return items;
  };
  const readVNode = (r) => {
    const k = r.w();
    if (k === 0) return { k, text: r.s() };
    if (k === 2) { const id = r.w(); return { k, id, node: readVNode(r) }; }
    const tag = r.s(), ns = r.s(), facts = readFacts(r), n = r.w(), kids = [];
    for (let j = 0; j < n; j++) kids.push(readVNode(r));
    return { k, tag, ns, facts, kids };
  };
  const readPatches = (r, entries) => {
    const n = r.w(), ps = [];
    for (let j = 0; j < n; j++) {
      const type = r.w(), plen = r.w(), path = [];
      for (let q = 0; q < plen; q++) path.push(r.w());
      const edepth = r.w();
      const p = { $: type, path, edepth, data: undefined, domNode: undefined, eventNode: undefined };
      switch (type) {
        case 0: p.data = readVNode(r); break;
        case 1: p.data = readFacts(r); break;
        case 2: p.data = r.s(); break;
        case 3: p.data = readPatches(r, entries); break;
        case 4: p.data = r.w(); break;
        case 5: p.data = { length: r.w(), diff: r.w() }; break;
        case 6: { const length = r.w(), m = r.w(), kids = []; for (let q = 0; q < m; q++) kids.push(readVNode(r)); p.data = { length, kids }; break; }
        case 7: if (r.w()) { const entry = entries[r.w()]; p.data = { entry, patches: readPatches(r, entries) }; } break;
        case 8: {
          const patches = readPatches(r, entries), ni = r.w(), inserts = [];
          for (let q = 0; q < ni; q++) { const index = r.w(); inserts.push({ index, entry: entries[r.w()] }); }
          const hasEnd = r.w(), ne = r.w(), ends = [];
          for (let q = 0; q < ne; q++) ends.push({ entry: entries[r.w()] });
          p.data = { patches, inserts, endInserts: hasEnd ? ends : undefined };
          break;
        }
        default: throw new Error("ficus dom: unknown patch " + type);
      }
      ps.push(p);
    }
    return ps;
  };

  // ---- render and facts (_VirtualDom_render, _VirtualDom_applyFacts)
  const render = (v, eventNode) => {
    if (v.k === 0) return doc.createTextNode(v.text);
    if (v.k === 2) {
      let sub = v.node;
      while (sub.k === 2) sub = sub.node;                       // the program sends the nested taggers as one chain
      const subEventRoot = newEventNode(v.id, eventNode);
      const domNode = render(sub, subEventRoot);
      domNode.elm_event_node_ref = subEventRoot;
      return domNode;
    }
    const domNode = v.ns ? doc.createElementNS(v.ns, v.tag) : doc.createElement(v.tag);
    if (divert && v.tag == "a") domNode.addEventListener("click", divert(domNode));      // DOM-d: as _VirtualDom_render
    applyFacts(domNode, eventNode, v.facts);
    for (const kid of v.kids) domNode.appendChild(render(kid, eventNode));
    own.own(domNode);
    return domNode;
  };
  const applyFacts = (domNode, eventNode, facts) => {
    for (const f of facts) {
      switch (f.kind) {
        case 0: applyEvent(domNode, eventNode, f.key, f.h, f.id); break;
        case 1: domNode.style[f.key] = f.v; break;
        case 2: ((f.key !== "value" && f.key !== "checked") || domNode[f.key] !== f.v) && setProp(domNode, f.key, f.v); break;
        case 3: if (f.v === undefined) domNode.removeAttribute(f.key); else try { domNode.setAttribute(f.key, f.v); } catch (e) {} break;
        default: if (f.v === undefined) domNode.removeAttributeNS(f.ns, f.key); else try { domNode.setAttributeNS(f.ns, f.key, f.v); } catch (e) {} break;
      }
    }
  };
  // COMPAT-3 (#2032 #2060 #2144 #2245, as Ficus.JsDomPatch for JavaScript): a property the DOM refuses (className of an SVG element,
  // type of a textarea) is set as its attribute; an attribute name it refuses ("", "a b") is skipped (above). Elm throws.
  const setProp = (domNode, key, v) => {
    try { domNode[key] = v; }
    catch (e) {
      const name = key === "className" ? "class" : key === "htmlFor" ? "for" : key;
      try { v === null || v === undefined ? domNode.removeAttribute(name) : domNode.setAttribute(name, v); } catch (e2) {}
    }
  };
  // _VirtualDom_applyEvents for one key; h: the Handler's constructor, 255 removed; id: the handler's id
  const applyEvent = (domNode, eventNode, key, h, id) => {
    const allCallbacks = domNode.elmFs || (domNode.elmFs = {});
    let oldCallback = allCallbacks[key];
    if (h === 255) {
      domNode.removeEventListener(key, oldCallback);
      if (oldCallback) release(oldCallback.cell);
      allCallbacks[key] = undefined;
      return;
    }
    if (oldCallback) {
      if (oldCallback.handler === h) {                         // oldCallback.__handler = newHandler
        const old = oldCallback.cell.id;
        oldCallback.cell.id = id;
        if (old && host) host.release(old);
        return;
      }
      domNode.removeEventListener(key, oldCallback);
      release(oldCallback.cell);
    }
    oldCallback = makeCallback(eventNode, h, id);
    domNode.addEventListener(key, oldCallback, passiveSupported && { passive: h < 2 });
    allCallbacks[key] = oldCallback;
  };
  // _VirtualDom_makeCallback: the program decodes (and applies the mapAttribute functions), the listener stops or prevents, and
  // the message goes up the eventNode chain's taggers to sendToApp (isSync: stopPropagation)
  const makeCallback = (eventNode, h, id) => {
    const callback = function (event) {
      if (host === null) return;
      const r = host.decode(callback.cell.id, event);
      if (r <= 0) return;
      const stop = (r & 2) !== 0;
      if (stop) event.stopPropagation();
      if (r & 4) event.preventDefault();
      const chains = [];
      let en = callback.eventNode;
      while (en && en.tagger) { chains.push(en.tagger); en = en.parent; }
      if (!en) { host.drop(r >>> 3); return; }                 // Elm: a TypeError in the listener; the message is lost
      host.send(r >>> 3, chains, stop);                        // FIX-r2c (R2 #1): the decode's ticket names its message
    };
    callback.handler = h;
    callback.eventNode = eventNode;
    callback.cell = { id };
    if (registry) registry.register(callback, callback.cell);
    return callback;
  };

  // ---- the event's snapshot (runtime/fic_vdom_event.h): the fields the decoders have read (a trie per event type, grown by the
  // program's misses); an object of the host is partial: the key "\u0000" holds its path, a field it lacks is {"\u0000": null}.
  // An array (or a FileList, as elm/json's _Json_isArray) and a plain object (prototype Object.prototype or null) are sent whole; an object whose keys were asked for whole: with its own
  // enumerable keys for keyValuePairs and dict (elm/json's hasOwnProperty), with every enumerable key for Decode.value (Elm gives
  // the object itself). Not as Elm: a function, a symbol, a bigint and undefined read as an absent field; NaN and the infinities
  // as null; a value kept from Decode.value has only the fields read during the event, its nested objects none.
  const ABSENT = '{"\\u0000":null}', MARK = JSON.stringify("\u0000");
  const plain = new Set();
  const isArr = (v) => Array.isArray(v) || (doc.defaultView.FileList !== undefined && v instanceof doc.defaultView.FileList);
  const snap = (v, path, node) => {
    switch (typeof v) {
      case "string": return JSON.stringify(v);
      case "number": return Number.isFinite(v) ? JSON.stringify(v) : "null";
      case "boolean": return v ? "true" : "false";
      case "object": break;
      default: return ABSENT;
    }
    if (v === null) return "null";
    const parts = [];
    if (isArr(v)) {
      for (let i = 0; i < v.length; i++) parts.push(snap(v[i], path.concat(i), node ? node.kids.get(i) : undefined));
      return "[" + parts.join(",") + "]";
    }
    const proto = Object.getPrototypeOf(v);
    if (proto === Object.prototype || proto === null) {          // plain data (a CustomEvent's detail): whole, no marker
      if (plain.has(v)) return ABSENT;                         // a cycle
      plain.add(v);
      for (const k in v) parts.push(JSON.stringify(k) + ":" + snap(v[k], path.concat(k), node ? node.kids.get(k) : undefined));
      plain.delete(v);
      return "{" + parts.join(",") + "}";
    }
    const seen = new Set();
    let own = null, all = null;
    if (node && node.full) {                                   // the keys asked for whole: 1 own, 2 every enumerable one
      if (node.full & 1) own = [];
      if (node.full & 2) all = [];
      for (const k in v) {
        const isOwn = Object.prototype.hasOwnProperty.call(v, k);
        if (own && isOwn) own.push(k);
        if (all) all.push(k);
        if (!(all || isOwn)) continue;
        let x;
        try { x = v[k]; } catch (e) { x = undefined; }
        seen.add(k);
        parts.push(JSON.stringify(k) + ":" + snap(x, path.concat(k), node.kids.get(k)));
      }
    }
    // WEB-file: a File (runtime/fic_wasm_file.js) has its description under "\u0000f", which Decode.value keeps (File.decoder)
    const file = host && host.files ? host.files(v) : null;
    if (file !== null) { all = (all || []).concat("\u0000f"); parts.push(JSON.stringify("\u0000f") + ":" + JSON.stringify(file)); }
    parts.unshift(MARK + ":" + JSON.stringify([path, own, all]));
    if (node) for (const [k, sub] of node.kids) {
      if (typeof k !== "string" || seen.has(k)) continue;
      let has = false, x;
      try { has = k in v; if (has) x = v[k]; } catch (e) { has = false; }
      parts.push(JSON.stringify(k) + ":" + (has ? snap(x, path.concat(k), sub) : ABSENT));
    }
    return "{" + parts.join(",") + "}";
  };
  const newTrie = () => ({ kids: new Map(), full: 0 });            // full: bit 1 the own keys, bit 2 every enumerable key
  // a miss [path..., key] (key null: the own keys, true: every enumerable key); true when the trie grew
  const addPath = (trie, m) => {
    let n = trie;
    for (let i = 0; i < m.length - 1; i++) { let c = n.kids.get(m[i]); if (!c) { c = newTrie(); n.kids.set(m[i], c); } n = c; }
    const last = m[m.length - 1];
    if (last === null || last === true) {
      const f = last === true ? 2 : 1;
      if (n.full & f) return false;
      n.full |= f;
      return true;
    }
    if (n.kids.has(last)) return false;
    n.kids.set(last, newTrie());
    return true;
  };

  // ---- patches (_VirtualDom_addDomNodes by paths, _VirtualDom_applyPatchesHelp, applyPatch, applyPatchReorder)
  const nodeAt = (path) => { let d = root; for (const j of path) d = own.child(d, j); return d; };     // COMPAT-3: own children
  // the patch's eventNode, as _VirtualDom_addDomNodesHelp threads it: the program's, or the innermost tagger's DOM reference
  const eventNodeOf = (p) => {
    if (p.edepth === 0) return rootEventNode;
    let d = root;
    for (let j = 0; j < p.edepth - 1; j++) d = own.child(d, p.path[j]);
    return d.elm_event_node_ref;
  };
  // COMPAT-3: each node on a patch's way (and the node itself for a patch of its children) gets its own children back, once a frame
  const mendWay = (p, done) => {
    const last = p.$ === 5 || p.$ === 6 || p.$ === 8 ? p.path.length : p.path.length - 1;
    let d = root;
    for (let q = 0; d && q <= last; q++) {
      if (!done.has(d)) { done.add(d); own.mend(d); }
      if (q < p.path.length) d = own.child(d, p.path[q]);
    }
  };
  const mendAll = (patches, done) => {
    for (const p of patches) {
      if (p.$ === 3) { mendAll(p.data, done); continue; }
      mendWay(p, done);
      if (p.$ === 8) mendAll(p.data.patches, done);
      else if (p.$ === 7 && p.data) mendAll(p.data.patches, done);
    }
  };
  const locate = (patches) => {
    for (const p of patches) {
      // KEYED-1: the thunk patch knows its node, so the node that a redraw under Html.lazy makes reaches the caller: the entry of a
      // moved keyed child, or the program's root. Elm leaves it unset, puts the old node back and loses the new one.
      if (p.$ === 3) { p.domNode = nodeAt(p.path); locate(p.data); continue; }
      p.domNode = nodeAt(p.path);
      p.eventNode = eventNodeOf(p);
      if (p.$ === 8) locate(p.data.patches);
      else if (p.$ === 7 && p.data) { p.data.entry.data = p.domNode; locate(p.data.patches); }
    }
  };
  const applyPatchesHelp = (rootDomNode, patches) => {
    for (const patch of patches) {
      const localDomNode = patch.domNode;
      const newNode = applyPatch(localDomNode, patch);
      if (localDomNode === rootDomNode) rootDomNode = newNode;
    }
    return rootDomNode;
  };
  const applyPatch = (domNode, patch) => {
    switch (patch.$) {
      case 0: return applyPatchRedraw(domNode, patch.data, patch.eventNode);
      case 1: applyFacts(domNode, patch.eventNode, patch.data); return domNode;
      case 2: domNode.replaceData(0, domNode.length, patch.data); return domNode;
      case 3: return applyPatchesHelp(domNode, patch.data);
      case 4:
        if (domNode.elm_event_node_ref) {
          const ref = domNode.elm_event_node_ref, old = ref.cell.id;
          ref.tagger = patch.data; ref.cell.id = patch.data;
          if (old && host) host.release(old);
        } else domNode.elm_event_node_ref = newEventNode(patch.data, patch.eventNode);
        return domNode;
      case 5: {
        const data = patch.data;
        for (let i = 0; i < data.diff; i++) { const n = own.child(domNode, data.length); domNode.removeChild(n); own.detach(n); }
        return domNode;
      }
      case 6: {
        const data = patch.data, theEnd = domNode.childNodes[data.length];
        let at = data.length;
        for (const kid of data.kids) { const n = render(kid, patch.eventNode); domNode.insertBefore(n, theEnd); own.insertAt(domNode, n, at++); }
        return domNode;
      }
      case 7: {
        const data = patch.data;
        if (!data) { domNode.parentNode.removeChild(domNode); own.detach(domNode); return domNode; }
        const entry = data.entry;
        if (typeof entry.index !== "undefined") { domNode.parentNode.removeChild(domNode); own.detach(domNode); }
        entry.data = applyPatchesHelp(domNode, data.patches);
        return domNode;
      }
      case 8: return applyPatchReorder(domNode, patch);
      default: throw new Error("ficus dom: unknown patch " + patch.$);
    }
  };
  const applyPatchRedraw = (domNode, vNode, eventNode) => {
    const parentNode = domNode.parentNode, newNode = render(vNode, eventNode);
    if (!newNode.elm_event_node_ref) newNode.elm_event_node_ref = domNode.elm_event_node_ref;
    if (parentNode && newNode !== domNode) { parentNode.replaceChild(newNode, domNode); own.replace(domNode, newNode); }
    return newNode;
  };
  const applyPatchReorder = (domNode, patch) => {
    const data = patch.data;
    let frag;
    if (data.endInserts) {
      frag = doc.createDocumentFragment();
      for (const insert of data.endInserts) {
        const entry = insert.entry;
        const n = entry.tag === 1 ? entry.data : render(entry.vnode, patch.eventNode);
        own.detach(n);
        frag.appendChild(n);
      }
    }
    domNode = applyPatchesHelp(domNode, data.patches);
    for (const insert of data.inserts) {
      const entry = insert.entry;
      const node = entry.tag === 1 ? entry.data : render(entry.vnode, patch.eventNode);
      domNode.insertBefore(node, domNode.childNodes[insert.index]);
      own.insertAt(domNode, node, insert.index);
    }
    if (frag) { const ns = Array.from(frag.childNodes); domNode.appendChild(frag); for (const n of ns) own.insertAt(domNode, n, Infinity); }
    return domNode;
  };

  return {
    // the frame's buffer (a copy, taken before anything else can run)
    patch(buf) {
      if (buf.length < 8 || buf[0] !== 0x46 || buf[1] !== 0x44 || buf[2] !== 0x42 || buf[3] !== 0x31) throw new Error("ficus dom: not a patch buffer");
      const r = reader(buf);
      const ne = r.w(), entries = [];
      for (let j = 0; j < ne; j++) {
        const tag = r.w(), hasIndex = r.w(), index = r.w();
        entries.push({ tag, index: hasIndex ? index : undefined, vnode: tag === 0 ? readVNode(r) : undefined, data: undefined });
      }
      const patches = readPatches(r, entries);
      if (patches.length === 0) return;
      mendAll(patches, new Set());                               // COMPAT-3: before any node is located, as Elm finds them all first
      locate(patches);
      root = applyPatchesHelp(root, patches);
    },
    // _VirtualDom_virtualize of the root, for fic_wasm_dom_root: [nwords, words...] then the bytes
    virtualRoot() {
      const w = [0], parts = [];
      let nb = 0;
      const str = (s) => { const b = enc.encode(s); w.push(nb, b.length); parts.push(b); nb += b.length; };
      const go = (node) => {
        if (node.nodeType === 3) { w.push(0); str(node.textContent); return; }
        if (node.nodeType !== 1) { w.push(0); str(""); return; }
        w.push(1); str(node.tagName.toLowerCase());
        const attrs = node.attributes;
        w.push(attrs.length);
        for (let j = 0; j < attrs.length; j++) { str(attrs[j].name); str(attrs[j].value); }
        const kids = node.childNodes;
        w.push(kids.length);
        for (let j = 0; j < kids.length; j++) go(kids[j]);
      };
      go(root);
      w[0] = w.length;
      const out = new Uint8Array(4 * w.length + nb), dv = new DataView(out.buffer);
      w.forEach((x, j) => dv.setUint32(4 * j, x, true));
      let at = 4 * w.length;
      for (const b of parts) { out.set(b, at); at += b.length; }
      return out;
    },
    root: () => root,
    // DOM-c
    connect(h) { host = h; },
    pathOf(node) {                                             // the child positions from the root (tests)
      const path = [];
      for (let d = node; d && d !== root; d = d.parentNode) path.unshift(Array.prototype.indexOf.call(d.parentNode.childNodes, d));
      return path;
    },
    snapshot: (event, trie) => snap(event, [], trie),
    newTrie,
    addPath,
  };
}
