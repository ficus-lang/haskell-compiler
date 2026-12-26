// ---- COMPAT-3: DOM changes made outside the program (browser extensions: translators, password managers), on WebAssembly. Used by
// fmnDom (runtime/fmn_wasm_dom.js), which is appended after this file. fmnDom keeps, for every element that it rendered or found
// (the program's node at the start), the list of its own children, changed by every patch that changes children; a patch finds its
// node through these lists, not through childNodes. Before a frame's patches are applied, each node on their way gets its own
// children back in order when its childNodes differ: foreign nodes go, own nodes that were moved or removed come back (the program's
// root keeps foreign nodes, after its own). JavaScript has the same rule (Firmiana.JsDomPatch), but renders the children again from the
// old virtual node, as the WebAssembly side has no virtual tree: the DOM is the program's again in both.
// COMPAT-3 bench (firmiana-tests/compat3/bench): the record and the check cost about 9% of a DOM-heavy frame, so `fmn make
// --dom-recover=off` builds this constant false (WasmReactor) and fmnDom runs as before COMPAT-3. On by default for WebAssembly.
const FMN_DOM_RECOVER = true;
function fmnDomMend() {
  if (!FMN_DOM_RECOVER) {
    const none = () => false;
    return { own: none, ownTree: none, child: (el, j) => el.childNodes[j], detach: none, insertAt: none, replace: none, mend: none, setRoot: none };
  }
  const kidsOf = new WeakMap(), parentOf = new WeakMap();
  // an element rendered (its children all new) or found
  const own = (el) => {
    const kids = Array.from(el.childNodes);
    kidsOf.set(el, kids);
    for (const c of kids) parentOf.set(c, el);
  };
  const ownTree = (el) => {
    if (el.nodeType !== 1) return;
    own(el);
    for (const c of el.childNodes) ownTree(c);
  };
  // the j-th own child (an element without a list: childNodes, as before)
  const child = (el, j) => {
    const kids = kidsOf.get(el);
    return kids ? kids[j] : el.childNodes[j];
  };
  // the list changes that go with the DOM changes of a patch
  const detach = (n) => {
    const p = parentOf.get(n);
    if (!p) return;
    const kids = kidsOf.get(p), i = kids.indexOf(n);
    if (i >= 0) kids.splice(i, 1);
    parentOf.delete(n);
  };
  const insertAt = (el, n, j) => {
    detach(n);
    const kids = kidsOf.get(el);
    if (!kids) return;
    kids.splice(Math.min(j, kids.length), 0, n);
    parentOf.set(n, el);
  };
  const replace = (oldNode, newNode) => {
    const p = parentOf.get(oldNode);
    if (!p) return;
    const kids = kidsOf.get(p), i = kids.indexOf(oldNode);
    if (i >= 0) kids[i] = newNode;
    parentOf.delete(oldNode);
    parentOf.set(newNode, p);
  };
  // el's own children in order; the root (setRoot) keeps foreign nodes after its own. A node of another of the program's
  // elements found here goes back to that one. True when something changed.
  let root = null;
  const setRoot = (r) => { root = r; };
  const mend = (el) => {
    const kids = kidsOf.get(el);
    if (!kids) return false;
    const top = el === root, c = el.childNodes;
    let same = top ? c.length >= kids.length : c.length === kids.length;
    for (let j = 0; same && j < kids.length; j++) same = c[j] === kids[j];
    if (same) return false;
    const others = new Set();
    for (const n of Array.from(c)) {
      const p = parentOf.get(n);
      if (p === el) continue;
      if (p) others.add(p);
      else if (top) continue;
      el.removeChild(n);
    }
    for (let j = 0; j < kids.length; j++) if (c[j] !== kids[j]) el.insertBefore(kids[j], c[j] || null);
    for (const p of others) mend(p);
    return true;
  };
  return { own, ownTree, child, detach, insertAt, replace, mend, setRoot };
}
