
// ---- DOM-b (docs/DOM-DESIGN.md section 6): the DOM side of a browser program (Browser.sandbox, Browser.element). Appended to the
// shim (WasmReactor). The program draws in C (view, then elm/virtual-dom's diff, runtime/fic_vdom_diff.h) and hands over one patch
// buffer per frame through the import ficus.dom_patch; this applies it as _VirtualDom_applyPatches does (render, applyFacts,
// applyPatch, applyPatchReorder ported from elm/virtual-dom 1.0.5). Elm finds each patch's DOM node by walking the old virtual tree
// (addDomNodes); the buffer gives the path of child positions instead, resolved for every patch before any is applied (as Elm does).
// Events (DOM-c): a listener is registered as Elm registers it (one per node and event, passive for Normal and MayStopPropagation
// handlers), but it does nothing yet; taggers are kept as Elm keeps them (elm_event_node_ref) with no function.
function ficDom(rootNode) {
  const doc = rootNode.ownerDocument;
  const dec = new TextDecoder(), enc = new TextEncoder();
  let root = rootNode;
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
      if (kind === 0) items.push({ kind, key, h: r.w() });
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
    if (k === 2) return { k, node: readVNode(r) };
    const tag = r.s(), ns = r.s(), facts = readFacts(r), n = r.w(), kids = [];
    for (let j = 0; j < n; j++) kids.push(readVNode(r));
    return { k, tag, ns, facts, kids };
  };
  const readPatches = (r, entries) => {
    const n = r.w(), ps = [];
    for (let j = 0; j < n; j++) {
      const type = r.w(), plen = r.w(), path = [];
      for (let q = 0; q < plen; q++) path.push(r.w());
      const p = { $: type, path, data: undefined, domNode: undefined, eventNode: undefined };
      switch (type) {
        case 0: p.data = readVNode(r); break;
        case 1: p.data = readFacts(r); break;
        case 2: p.data = r.s(); break;
        case 3: p.data = readPatches(r, entries); break;
        case 4: break;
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
      while (sub.k === 2) sub = sub.node;
      const subEventRoot = { tagger: undefined, parent: eventNode };
      const domNode = render(sub, subEventRoot);
      domNode.elm_event_node_ref = subEventRoot;
      return domNode;
    }
    const domNode = v.ns ? doc.createElementNS(v.ns, v.tag) : doc.createElement(v.tag);
    applyFacts(domNode, eventNode, v.facts);
    for (const kid of v.kids) domNode.appendChild(render(kid, eventNode));
    return domNode;
  };
  const applyFacts = (domNode, eventNode, facts) => {
    for (const f of facts) {
      switch (f.kind) {
        case 0: applyEvent(domNode, eventNode, f.key, f.h); break;
        case 1: domNode.style[f.key] = f.v; break;
        case 2: ((f.key !== "value" && f.key !== "checked") || domNode[f.key] !== f.v) && (domNode[f.key] = f.v); break;
        case 3: f.v !== undefined ? domNode.setAttribute(f.key, f.v) : domNode.removeAttribute(f.key); break;
        default: f.v !== undefined ? domNode.setAttributeNS(f.ns, f.key, f.v) : domNode.removeAttributeNS(f.ns, f.key); break;
      }
    }
  };
  // _VirtualDom_applyEvents for one key; h: the Handler's constructor, 255 removed. The callback runs nothing until DOM-c.
  const applyEvent = (domNode, eventNode, key, h) => {
    const allCallbacks = domNode.elmFs || (domNode.elmFs = {});
    let oldCallback = allCallbacks[key];
    if (h === 255) {
      domNode.removeEventListener(key, oldCallback);
      allCallbacks[key] = undefined;
      return;
    }
    if (oldCallback) {
      if (oldCallback.handler === h) return;
      domNode.removeEventListener(key, oldCallback);
    }
    oldCallback = function callback() {};
    oldCallback.handler = h;
    oldCallback.eventNode = eventNode;
    domNode.addEventListener(key, oldCallback, passiveSupported && { passive: h < 2 });
    allCallbacks[key] = oldCallback;
  };

  // ---- patches (_VirtualDom_addDomNodes by paths, _VirtualDom_applyPatchesHelp, applyPatch, applyPatchReorder)
  const nodeAt = (path) => { let d = root; for (const j of path) d = d.childNodes[j]; return d; };
  const locate = (patches) => {
    for (const p of patches) {
      if (p.$ === 3) { locate(p.data); continue; }                // Elm leaves a thunk patch's own domNode unset
      p.domNode = nodeAt(p.path);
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
        if (domNode.elm_event_node_ref) domNode.elm_event_node_ref.tagger = patch.data;
        else domNode.elm_event_node_ref = { tagger: patch.data, parent: patch.eventNode };
        return domNode;
      case 5: {
        const data = patch.data;
        for (let i = 0; i < data.diff; i++) domNode.removeChild(domNode.childNodes[data.length]);
        return domNode;
      }
      case 6: {
        const data = patch.data, theEnd = domNode.childNodes[data.length];
        for (const kid of data.kids) domNode.insertBefore(render(kid, patch.eventNode), theEnd);
        return domNode;
      }
      case 7: {
        const data = patch.data;
        if (!data) { domNode.parentNode.removeChild(domNode); return domNode; }
        const entry = data.entry;
        if (typeof entry.index !== "undefined") domNode.parentNode.removeChild(domNode);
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
    if (parentNode && newNode !== domNode) parentNode.replaceChild(newNode, domNode);
    return newNode;
  };
  const applyPatchReorder = (domNode, patch) => {
    const data = patch.data;
    let frag;
    if (data.endInserts) {
      frag = doc.createDocumentFragment();
      for (const insert of data.endInserts) {
        const entry = insert.entry;
        frag.appendChild(entry.tag === 1 ? entry.data : render(entry.vnode, patch.eventNode));
      }
    }
    domNode = applyPatchesHelp(domNode, data.patches);
    for (const insert of data.inserts) {
      const entry = insert.entry;
      const node = entry.tag === 1 ? entry.data : render(entry.vnode, patch.eventNode);
      domNode.insertBefore(node, domNode.childNodes[insert.index]);
    }
    if (frag) domNode.appendChild(frag);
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
  };
}
