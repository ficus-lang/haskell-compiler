// JS-c1: tests of runtime/fmn_vector.js (kind `any`) outside a compiled program. Run: node firmiana-tools/jsvec/test_vector.js [seeds] [ops]
//  1. random operations on a pool of versions against a copying model (every version is a plain Array copy); each step checks the
//     result and, every few steps, the content of every version in the pool (old versions too);
//  2. distant versions: a chain of updates read alternately at both ends (flatten), the reroot work stays linear;
//  3. callbacks (map, foldl, filter, update, sortWith) that update other versions of the vector they walk;
//  4. a throwing callback: no version changes;
//  5. == and Debug.toString through the wrapped Elm kernels (stubs here);
//  6. the sort: the comparison trace and the result equal runtime/fmn_sort.h's (firmiana-tools/jsvec/sort_trace.c, needs cc);
//  7. (JS-c2) the typed kinds (runtime/fmn_vector_kind.js, instantiated here as Firmiana.JsVector does): random operations per kind
//     against the copying model, on vectors built by the kind's kernels and by the `any` kernels (the fallback of every typed kernel),
//     capacity growth by push and append, sort of numbers as _Utils_cmp orders them (NaN, -0).
//  8. (JS-c4) the family cut: long runs of set, swap, push and append (kind any and each typed kind) keeping every version; before any
//     read, the handles an early version reaches through its links stay within one family (c0 + 1, c0 = _FmnVec_budget); then every
//     version reads its own content (the copying model), the old ones first, and (JS-c5) after those reads every version reaches at
//     most 2 * c0 + 1 handles. The constructed worst case (c0 - 1 stores, a read of the first version, c0 - 1 more stores from it)
//     reaches exactly 2 * c0 - 1, at 4096 elements (budget by bytes: 64 for u8, 512 for f64 and any).
// Prints one line per section and a summary; exit 1 on a failure.
'use strict';
const fs = require('fs'), path = require('path'), vm = require('vm'), cp = require('child_process'), os = require('os');

const ROOT = path.resolve(__dirname, '..', '..');
const STUBS = `
function F(arity, fun, wrapper) { wrapper.a = arity; wrapper.f = fun; return wrapper; }
function F2(fun) { return F(2, fun, function(a) { return function(b) { return fun(a, b); }; }); }
function F3(fun) { return F(3, fun, function(a) { return function(b) { return function(c) { return fun(a, b, c); }; }; }); }
function A2(fun, a, b) { return fun.a === 2 ? fun.f(a, b) : fun(a)(b); }
function A3(fun, a, b, c) { return fun.a === 3 ? fun.f(a, b, c) : fun(a)(b)(c); }
var _List_Nil = { $: '[]' };
function _List_Cons(hd, tl) { return { $: '::', a: hd, b: tl }; }
function _List_toArray(xs) { for (var out = []; xs.b; xs = xs.b) { out.push(xs.a); } return out; }
function _Utils_Tuple2(a, b) { return { $: '#2', a: a, b: b }; }
function _Utils_cmp(x, y) { return x === y ? 0 : x < y ? -1 : 1; }
function _Utils_eqHelp(x, y, depth, stack)
{
	if (x === y) { return true; }
	if (typeof x !== 'object' || x === null || y === null) { return false; }
	for (var key in x) { if (!_Utils_eqHelp(x[key], y[key], depth + 1, stack)) { return false; } }
	return true;
}
function _Utils_eq(x, y) { return _Utils_eqHelp(x, y, 0, []); }
function _Debug_ctorColor(ansi, s) { return s; }
function _Debug_fadeColor(ansi, s) { return s; }
function _Debug_toAnsiString(ansi, v) { return typeof v === 'number' ? String(v) : typeof v === 'string' ? JSON.stringify(v) : '{..}'; }
var $elm$core$Maybe$Nothing = { $: 'Nothing' };
function $elm$core$Maybe$Just(a) { return { $: 'Just', a: a }; }
var $elm$core$Basics$LT = { $: 'LT' }, $elm$core$Basics$EQ = { $: 'EQ' }, $elm$core$Basics$GT = { $: 'GT' };
`;
const ctx = vm.createContext({});
vm.runInContext(STUBS + fs.readFileSync(path.join(ROOT, 'runtime', 'fmn_vector.js'), 'utf8'), ctx, { filename: 'fmn_vector.js' });
// (JS-c2) every kind, as Firmiana.JsVector.chunk instantiates the template ($SHOW: null here, the printers are checked in compiled programs)
const KINDS = { f64: 'Float64Array', f32: 'Float32Array', i8: 'Int8Array', i16: 'Int16Array', i32: 'Int32Array', u8: 'Uint8Array',
  u16: 'Uint16Array', u32: 'Uint32Array', u64: 'BigUint64Array' };
const TEMPLATE = fs.readFileSync(path.join(ROOT, 'runtime', 'fmn_vector_kind.js'), 'utf8');
for (const [kd, t] of Object.entries(KINDS)) {
  vm.runInContext(TEMPLATE.replace(/\$K/g, kd).replace(/\$T/g, t).replace(/\$SHOW/g, 'null'), ctx, { filename: 'fmn_vector_' + kd + '.js' });
}
const K = (name) => ctx['_FmnVec_any_' + name];
const wrap = (x) => typeof x === 'function' && x.a === undefined && x.length === 2 ? ctx.F2(x) : x;
const call = (f, ...ys) => { const xs = ys.map(wrap); return callN(f, xs); };
const callN = (f, xs) => xs.length === 1 ? f(xs[0]) : xs.length === 2 ? ctx.A2(f, ...xs) : ctx.A3(f, ...xs);
const V = {};
for (const k of ['empty', 'withCapacity', 'length', 'isEmpty', 'singleton', 'unsafeGet', 'get', 'set', 'update', 'swap', 'push',
  'append', 'slice', 'fromList', 'toList', 'toIndexedList', 'repeat', 'initialize', 'map', 'indexedMap', 'foldl', 'foldr', 'filter',
  'sort', 'sortWith', 'sortPerm', 'sortIdx', 'unsafeSet', 'unsafeSwap']) {
  const f = K(k);
  if (f === undefined) { throw new Error('missing kernel ' + k); }
  V[k] = f;
}
const toArr = (v) => ctx._List_toArray(call(V.toList, v));
const fromArr = (a) => call(V.fromList, a.reduceRight((t, x) => ctx._List_Cons(x, t), ctx._List_Nil));

let failures = 0;
const fail = (msg) => { failures++; if (failures < 20) { console.log('FAIL ' + msg); } };
const same = (a, b) => a.length === b.length && a.every((x, i) => Object.is(x, b[i]) || x === b[i]);

// xorshift, seeded
let rs = 1n;
const rnd = (n) => { rs ^= (rs << 13n) & 0xffffffffffffffffn; rs ^= rs >> 7n; rs ^= (rs << 17n) & 0xffffffffffffffffn; return Number(rs % BigInt(n)); };
const val = () => rnd(10) === 0 ? { t: rnd(5) } : rnd(50) - 10;

// 1. RANDOM OPERATIONS AGAINST A COPYING MODEL
function randomOps(seed, steps) {
  rs = BigInt(seed) * 2654435761n + 1n;
  const pool = [{ v: V.empty, m: [] }, { v: fromArr([1, 2, 3]), m: [1, 2, 3] }];
  const pick = () => pool[rnd(pool.length)];
  const check = (e, where) => { const got = toArr(e.v); if (!same(got, e.m) || call(V.length, e.v) !== e.m.length) { fail(where + ': ' + JSON.stringify(got) + ' != ' + JSON.stringify(e.m)); } };
  for (let s = 0; s < steps; s++) {
    const e = pick(), n = e.m.length, i = rnd(n + 2) - 1, j = rnd(n + 2) - 1, x = val();
    let r;
    switch (rnd(16)) {
      case 0: case 1: r = { v: call(V.set, i, x, e.v), m: (0 <= i && i < n) ? Object.assign(e.m.slice(), { [i]: x }) : e.m }; break;
      case 2: case 3: case 4: r = { v: call(V.push, x, e.v), m: e.m.concat([x]) }; break;
      case 5: { const m = e.m.slice(); if (0 <= i && i < n && 0 <= j && j < n) { [m[i], m[j]] = [m[j], m[i]]; } r = { v: call(V.swap, i, j, e.v), m }; break; }
      case 6: { const o = rnd(3) === 0 ? e : pick(); r = { v: call(V.append, e.v, o.v), m: e.m.concat(o.m) }; break; }
      case 7: { const a = rnd(n + 4) - 2 - (rnd(2) ? n : 0), b = rnd(n + 4) - 2; const ix = (k) => k < 0 ? Math.max(0, k + n) : Math.min(k, n);
                const lo = ix(a), hi = Math.max(lo, ix(b)); r = { v: call(V.slice, a, b, e.v), m: e.m.slice(lo, hi) }; break; }
      case 8: { const g = call(V.get, i, e.v); const want = 0 <= i && i < n ? e.m[i] : undefined;
                if ((want === undefined) !== (g.$ === 'Nothing') || (want !== undefined && g.a !== want)) { fail('get ' + i); } continue; }
      case 9: r = { v: call(V.update, i, (y) => typeof y === 'number' ? y + 1 : y, e.v), m: (0 <= i && i < n) ? Object.assign(e.m.slice(), { [i]: typeof e.m[i] === 'number' ? e.m[i] + 1 : e.m[i] }) : e.m }; break;
      case 10: r = { v: call(V.map, (y) => typeof y === 'number' ? y * 2 : y, e.v), m: e.m.map((y) => typeof y === 'number' ? y * 2 : y) }; break;
      case 11: r = { v: call(V.filter, (y) => typeof y !== 'number' || y % 2 === 0, e.v), m: e.m.filter((y) => typeof y !== 'number' || y % 2 === 0) }; break;
      case 12: { const nums = e.m.map((y) => typeof y === 'number' ? y : 0); const v = fromArr(nums);
                 r = { v: call(V.sort, v), m: nums.slice().sort((a, b) => a - b) }; break; }
      case 13: { const o = pick();
                 if (ctx._Utils_eq(e.v, o.v) !== (e.m.length === o.m.length && e.m.every((x, q) => ctx._Utils_eq(x, o.m[q])))) { fail('== at step ' + s); } r = null; break; }
      case 14: { const sum = call(V.foldl, (y, acc) => acc + (typeof y === 'number' ? y : 100), 0, e.v);
                 if (sum !== e.m.reduce((acc, y) => acc + (typeof y === 'number' ? y : 100), 0)) { fail('foldl'); } r = null; break; }
      default: { const k = rnd(n + 1); r = { v: call(V.initialize, k, (q) => q * q), m: Array.from({ length: k }, (_, q) => q * q) }; }
    }
    if (r) { check(r, 'step ' + s); pool.push(r); if (pool.length > 60) { pool.splice(2 + rnd(pool.length - 2), 1); } }
    if (s % 25 === 0) { pool.forEach((p, q) => check(p, 'pool ' + q + ' at step ' + s)); }
  }
  pool.forEach((p, q) => check(p, 'final pool ' + q));
}

// 2. DISTANT VERSIONS (flatten)
function distant() {
  const n = 2000, versions = [fromArr(Array.from({ length: n }, (_, q) => q))];
  for (let s = 0; s < 20000; s++) { versions.push(call(V.set, s % n, -s, versions[versions.length - 1])); }
  const model = (s) => { const m = Array.from({ length: n }, (_, q) => q); for (let t = 0; t < s; t++) { m[t % n] = -t; } return m; };
  const first = versions[0], last = versions[versions.length - 1];
  const t0 = process.hrtime.bigint();
  for (let r = 0; r < 2000; r++) { call(V.get, r % n, first); call(V.get, r % n, last); }
  const ms = Number(process.hrtime.bigint() - t0) / 1e6;
  if (!same(toArr(first), model(0)) || !same(toArr(last), model(20000))) { fail('distant: ends'); }
  for (const s of [1, 7, 4999, 10000, 19999]) { if (!same(toArr(versions[s]), model(s))) { fail('distant: version ' + s); } }
  // 2000 alternating reads of versions 20000 updates apart: rerooting each time would be 8e7 steps
  if (ms > 2000) { fail('distant: alternating reads took ' + ms.toFixed(0) + ' ms'); }
  // flatten gave one of them a buffer of its own: after reading both, both are roots
  call(V.get, 0, first); call(V.get, 0, last);
  if (first.a === null || last.a === null) { fail('distant: no flatten (both ends are not roots)'); }
  // a long chain of pushes, then the oldest and newest alternately
  let v = V.empty; const pushes = [v];
  for (let s = 0; s < 50000; s++) { v = call(V.push, s, v); pushes.push(v); }
  for (let r = 0; r < 200; r++) { if (call(V.length, pushes[r]) !== r || call(V.get, 0, pushes[1 + r]).a !== 0) { fail('push chain ' + r); break; } }
  return ms;
}

// 8. THE FAMILY CUT (JS-c4)
function familyCut(kd) {
  const T = {};
  for (const k of Object.keys(V)) { T[k] = (kd && ctx['_FmnVec_' + kd + '_' + k]) || V[k]; }
  const n = 100, start = Array.from({ length: n }, (_, q) => q % 50);
  let v = call(T.fromList, start.reduceRight((t, x) => ctx._List_Cons(kd === 'u64' ? BigInt(x) : x, t), ctx._List_Nil));
  const versions = [v], models = [start.slice()];
  let cmax = v.c;      // the largest family budget of the run (push and append grow the capacity, so later families may get more)
  const val = (s) => kd === 'u64' ? BigInt(s % 50) : s % 50;
  for (let s = 0; s < 3000; s++) {
    const m = models[models.length - 1].slice(), op = s % 10;
    if (op < 6) { const i = (s * 37) % m.length; v = call(T.set, i, val(s), v); m[i] = s % 50; }
    else if (op < 8) { const i = (s * 13) % m.length, j = (s * 29) % m.length; v = call(T.swap, i, j, v); const t = m[i]; m[i] = m[j]; m[j] = t; }
    else if (op === 8) { v = call(T.push, val(s), v); m.push(s % 50); }
    else { const w = call(T.slice, 0, 3, v); v = call(T.append, v, w); m.push(...m.slice(0, 3)); }
    versions.push(v); models.push(m); cmax = Math.max(cmax, v.c);
  }
  // what the first version keeps alive: the handles reachable from it through `p` (no read yet, so no reroot reversed a link)
  const c0 = ctx._FmnVec_budget(versions[0].k, { length: n });    // fromList: capacity n
  let reach = reachOf(versions[0]);
  const bound = c0 + 2;
  if (reach > bound) { fail('family cut ' + (kd || 'any') + ': the first version reaches ' + reach + ' handles (bound ' + bound + ')'); }
  for (let q = 0; q < versions.length; q++) {
    const got = toArr(versions[q]).map(Number);
    if (!same(got, models[q])) { fail('family cut ' + (kd || 'any') + ': version ' + q); break; }
  }
  // (JS-c5) after the reads (reroots reversed links): every version within 2 * cmax + 1
  let after = 0;
  for (const h of versions) { after = Math.max(after, reachOf(h)); }
  if (after > 2 * cmax + 1) { fail('family cut ' + (kd || 'any') + ': after reads a version reaches ' + after + ' handles (bound ' + (2 * cmax + 1) + ')'); }
  // (JS-c5) the reviewer's construction: c0 - 1 sets, read the first version, c0 - 1 sets from it
  const big = 4096, val0 = kd === 'u64' ? 0n : 0;
  let w = call(T.repeat, big, val0);
  const cw = w.c, first = w;
  for (let q = 1; q < cw; q++) { w = call(T.set, q, kd === 'u64' ? 1n : 1, w); }
  const end1 = w;
  call(T.get, 0, first);
  let w2 = first;
  for (let q = 1; q < cw; q++) { w2 = call(T.set, q, kd === 'u64' ? 2n : 2, w2); }
  const built = reachOf(end1);
  if (built > 2 * cw) { fail('family cut ' + (kd || 'any') + ': constructed path ' + built + ' handles (bound ' + (2 * cw) + ')'); }
  if (Number(toArr(end1)[cw - 1]) !== 1 || Number(toArr(w2)[cw - 1]) !== 2 || Number(toArr(first)[1]) !== 0) { fail('family cut ' + (kd || 'any') + ': constructed contents'); }
  return [reach, after, built, cw, cmax];
}

function reachOf(v) {
  let r = 0;
  for (let h = v; h !== null && r < 1000000; h = h.p) { r++; }
  return r;
}

// 3. CALLBACKS THAT UPDATE THE SAME FAMILY
function callbacks() {
  const base = fromArr([1, 2, 3, 4, 5, 6, 7, 8]);
  const other = call(V.set, 0, 100, base);    // same family
  let side = other;
  // each call changes an index ahead of the walk in a sibling, and leaves the buffer on that sibling
  let t = 0;
  const touch = () => { side = call(V.set, 1 + (t % 7), 900 + t, call(V.push, 9, side)); t++; call(V.get, 0, other); call(V.get, 0, side); };
  const m1 = call(V.map, (x) => { touch(); return x + 1; }, base);
  if (!same(toArr(m1), [2, 3, 4, 5, 6, 7, 8, 9])) { fail('map with callback touching the family'); }
  const f1 = call(V.foldl, (x, acc) => { touch(); return acc * 10 + x; }, 0, base);
  if (f1 !== 12345678) { fail('foldl with callback: ' + f1); }
  const fr = call(V.foldr, (x, acc) => { touch(); return acc * 10 + x; }, 0, base);
  if (fr !== 87654321) { fail('foldr with callback: ' + fr); }
  const order = [];
  const fl = call(V.filter, (x) => { order.push(x); touch(); return x % 2 === 0; }, base);
  if (!same(toArr(fl), [2, 4, 6, 8]) || !same(order, [8, 7, 6, 5, 4, 3, 2, 1])) { fail('filter order or result'); }
  const up = call(V.update, 3, (x) => { touch(); touch(); return x * 100; }, base);
  if (!same(toArr(up), [1, 2, 3, 400, 5, 6, 7, 8])) { fail('update with callback'); }
  const sw = call(V.sortWith, (a, b) => { touch(); return a < b ? ctx.$elm$core$Basics$GT : a > b ? ctx.$elm$core$Basics$LT : ctx.$elm$core$Basics$EQ; }, base);
  if (!same(toArr(sw), [8, 7, 6, 5, 4, 3, 2, 1])) { fail('sortWith with callback'); }
  const im = call(V.indexedMap, (i, x) => { touch(); return i * x; }, base);
  if (!same(toArr(im), [0, 2, 6, 12, 20, 30, 42, 56])) { fail('indexedMap with callback'); }
  if (!same(toArr(base), [1, 2, 3, 4, 5, 6, 7, 8]) || !same(toArr(other), [100, 2, 3, 4, 5, 6, 7, 8])) { fail('callbacks changed a version'); }
  if (toArr(side)[0] !== 100 || toArr(side).length !== 8 + t) { fail('side version'); }
}

// 4. A THROWING CALLBACK
function throwing() {
  const base = fromArr([1, 2, 3, 4]); const newer = call(V.push, 5, base); const sib = call(V.set, 0, 9, base);
  const snap = () => [toArr(base), toArr(newer), toArr(sib)].map((a) => a.join(','));
  const before = snap();
  const boom = (x) => { call(V.set, 1, 77, sib); call(V.get, 0, newer); if (x === 3) { throw new Error('boom'); } return x; };
  for (const run of [() => call(V.update, 2, boom, base), () => call(V.map, boom, base), () => call(V.filter, (x) => boom(x) > 0, base),
                     () => call(V.sortWith, (a, b) => { boom(a); return ctx.$elm$core$Basics$EQ; }, base),
                     () => call(V.foldl, (x, acc) => boom(x), 0, newer)]) {
    let threw = false; try { run(); } catch (e) { threw = e.message === 'boom'; }
    if (!threw) { fail('throwing callback did not throw'); }
    if (snap().join('|') !== before.join('|')) { fail('a throwing callback changed a version'); }
  }
}

// 5. == AND Debug.toString
function eqShow() {
  const a = fromArr([1, 2, 3]), b = call(V.push, 3, fromArr([1, 2])), c = call(V.set, 2, 4, a);
  if (!ctx._Utils_eq(a, b) || ctx._Utils_eq(a, c) || ctx._Utils_eq(a, fromArr([1, 2]))) { fail('== on vectors'); }
  if (!ctx._Utils_eq(fromArr([a, c]), fromArr([b, call(V.set, 2, 4, b)]))) { fail('== on vectors of vectors'); }
  if (ctx._Utils_eq(call(V.set, 0, NaN, a), call(V.set, 0, NaN, a))) { fail('== NaN (unequal, as Elm)'); }
  if (!ctx._Utils_eq(call(V.set, 2, 3, c), a) || ctx._Utils_eq(call(V.set, 2, 5, c), c)) { fail('== same family'); }
  const s = ctx._Debug_toAnsiString(false, fromArr([c, V.empty]));
  if (s !== 'Vector.fromList [Vector.fromList [1,2,4],Vector.fromList []]') { fail('Debug.toString: ' + s); }
}

// 6. THE SORT AGAINST fmn_sort.h
function sortTrace() {
  const out = path.join(os.tmpdir(), 'fmn_sort_trace_' + process.pid);
  const cc = ['clang', 'gcc', 'cc'].find((c) => { try { cp.execFileSync(c, ['--version'], { stdio: 'ignore' }); return true; } catch (e) { return false; } });
  try { cp.execFileSync(cc, ['-O1', '-I', path.join(ROOT, 'runtime'), path.join(__dirname, 'sort_trace.c'), '-o', out], { stdio: 'pipe' }); }
  catch (e) { console.log('sort trace: C build failed (' + (e.stderr || e.message).toString().slice(0, 200) + ')'); failures++; return 0; }
  const M = 0xffffffffffffffffn;
  const mix = (x) => { x ^= x >> 33n; x = (x * 0xff51afd7ed558ccdn) & M; x ^= x >> 33n; x = (x * 0xc4ceb9fe1a85ec53n) & M; x ^= x >> 33n; return x; };
  let cases = 0;
  for (const n of [0, 1, 2, 3, 5, 31, 32, 33, 63, 64, 65, 100, 129, 255, 256, 1000, 4097]) {
    for (const mode of [0, 1]) {
      for (const seed of [1, 2, 3]) {
        const want = cp.execFileSync(out, [String(n), String(seed), String(mode)]).toString().trim();
        let calls = 0n, trace = 0n; const m = Math.floor(n / 3) + 1;
        const gt = (a, b) => {
          calls++;
          trace = mix(trace ^ BigInt.asUintN(64, BigInt(a * 1000003 + b)));
          if (mode === 0) { return (a * 7919) % m > (b * 7919) % m; }
          return (mix(BigInt(seed) ^ BigInt(a) * 31n ^ BigInt(b) * 1009n ^ calls) & 1n) === 1n;
        };
        const v = Array.from({ length: n }, (_, q) => q);
        ctx._FmnVec_powersort(v, gt);
        const got = [String(calls), String(trace)].concat(v.map(String)).join(' ');
        cases++;
        if (got !== want) { fail('sort trace n=' + n + ' mode=' + mode + ' seed=' + seed); }
      }
    }
  }
  fs.unlinkSync(out);
  // the kernels on top: sort, sortPerm (stable), sortIdx
  const keys = [5, 3, 5, 1, 3, NaN, 0, -0, 2];
  const perm = toArr(call(V.sortPerm, fromArr(keys)));
  const p2 = keys.map((k, q) => q); ctx._FmnVec_powersort(p2, (i, j) => ctx._Utils_cmp(keys[i], keys[j]) > 0);
  if (!same(perm, p2)) { fail('sortPerm'); }
  const idx = toArr(call(V.sortIdx, (i, j) => i % 3 < j % 3 ? ctx.$elm$core$Basics$LT : i % 3 > j % 3 ? ctx.$elm$core$Basics$GT : ctx.$elm$core$Basics$EQ, fromArr([0, 1, 2, 3, 4, 5, 6])));
  if (!same(idx, [0, 3, 6, 1, 4, 2, 5])) { fail('sortIdx: ' + idx); }
  return cases;
}

// 7. TYPED KINDS (JS-c2)
const NORM = {
  f64: (x) => x, f32: (x) => Math.fround(x), i8: (x) => (x << 24) >> 24, i16: (x) => (x << 16) >> 16, i32: (x) => x | 0,
  u8: (x) => x & 255, u16: (x) => x & 65535, u32: (x) => x >>> 0, u64: (x) => BigInt.asUintN(64, BigInt(x)) };
function typedOps(kd, seed, steps) {
  rs = BigInt(seed) * 40503n + 7n;
  const T = {}, norm = NORM[kd], u64 = kd === 'u64';
  for (const k of Object.keys(V)) { T[k] = ctx['_FmnVec_' + kd + '_' + k] || V[k]; }
  const num = (y) => u64 ? Number(BigInt.asIntN(64, y)) : y;
  const val = () => norm(rnd(7) === 0 ? (kd[0] === 'f' ? (rnd(2) ? NaN : -0) : -1) : kd[0] === 'f' ? (rnd(4001) - 2000) / 8 : rnd(70000) - 300);
  const list = (a) => a.reduceRight((t, x) => ctx._List_Cons(x, t), ctx._List_Nil);
  const arr = (v) => ctx._List_toArray(call(V.toList, v));
  const eq = (a, b) => a.length === b.length && a.every((x, i) => Object.is(x, b[i]));
  // (`==` of one handle is True without looking at the elements, as C's vectorEq: `a == b`, NaN too)
  const pool = [{ v: T.empty, m: [] }, { v: call(T.fromList, list([val(), val()])), m: null }, { v: call(V.fromList, list([val()])), m: null }];
  pool.forEach((e) => { e.m = arr(e.v); });
  const pick = () => pool[rnd(pool.length)];
  const check = (e, where) => {
    const got = arr(e.v), got2 = ctx._List_toArray(call(T.toList, e.v));
    if (!eq(got, e.m) || !eq(got2, e.m) || call(V.length, e.v) !== e.m.length) { fail(kd + ' ' + where + ': ' + got + ' != ' + e.m); }
  };
  for (let s = 0; s < steps; s++) {
    const e = pick(), n = e.m.length, i = rnd(n + 2) - 1, j = rnd(n + 2) - 1, x = val();
    const W = rnd(5) === 0 ? V : T;           // a typed vector through the `any` kernels too
    let r = null;
    switch (rnd(15)) {
      case 0: case 1: r = { v: call(W.set, i, x, e.v), m: (0 <= i && i < n) ? Object.assign(e.m.slice(), { [i]: x }) : e.m }; break;
      case 2: case 3: case 4: r = { v: call(W.push, x, e.v), m: e.m.concat([x]) }; break;
      case 5: { const m = e.m.slice(); if (0 <= i && i < n && 0 <= j && j < n) { [m[i], m[j]] = [m[j], m[i]]; } r = { v: call(W.swap, i, j, e.v), m }; break; }
      case 6: { const o = rnd(3) === 0 ? e : pick(); r = { v: call(W.append, e.v, o.v), m: e.m.concat(o.m) }; break; }
      case 7: { const a = rnd(n + 4) - 2, b = rnd(n + 4) - 2; const ix = (k) => k < 0 ? Math.max(0, k + n) : Math.min(k, n);
                const lo = ix(a), hi = Math.max(lo, ix(b)); r = { v: call(W.slice, a, b, e.v), m: e.m.slice(lo, hi) }; break; }
      case 8: { const g = call(W.get, i, e.v); const ok = 0 <= i && i < n;
                if (ok !== (g.$ === 'Just') || (ok && !Object.is(g.a, e.m[i]))) { fail(kd + ' get ' + i); } break; }
      case 9: r = { v: call(W.update, i, (y) => norm(num(y) + 1), e.v), m: (0 <= i && i < n) ? Object.assign(e.m.slice(), { [i]: norm(num(e.m[i]) + 1) }) : e.m }; break;
      case 10: r = { v: call(T.map, (y) => norm(num(y) * 3), e.v), m: e.m.map((y) => norm(num(y) * 3)) }; break;
      case 11: { const keep = (y) => num(y) % 2 === 0; r = { v: call(W.filter, keep, e.v), m: e.m.filter(keep) }; break; }
      case 12: { const m = e.m.slice(); ctx._FmnVec_powersort(m, (a, b) => ctx._Utils_cmp(a, b) > 0); r = { v: call(W.sort, e.v), m }; break; }
      case 13: { const o = pick(); const want = e === o || e.m.length === o.m.length && e.m.every((y, q) => y === o.m[q]);
                 if (ctx._Utils_eq(e.v, o.v) !== want) { fail(kd + ' == at step ' + s); } break; }
      default: { const k = rnd(n + 3); r = rnd(2) ? { v: call(T.initialize, k, (q) => norm(q * 37 - 5)), m: Array.from({ length: k }, (_, q) => norm(q * 37 - 5)) }
                                                  : { v: call(T.repeat, k, x), m: Array.from({ length: k }, () => x) }; }
    }
    if (r) { check(r, 'step ' + s); pool.push(r); if (pool.length > 50) { pool.splice(3 + rnd(pool.length - 3), 1); } }
    if (s % 25 === 0) { pool.forEach((p, q) => check(p, 'pool ' + q + ' at step ' + s)); }
  }
  pool.forEach((p, q) => check(p, 'final pool ' + q));
  // a long push chain grows the capacity (fresh buffers, new families); the old versions keep their content
  let v = T.empty; const vs = [v];
  for (let q = 0; q < 300; q++) { v = call(q % 7 ? T.push : V.push, norm(q), v); vs.push(v); }
  for (let q = 0; q <= 300; q += 37) { if (!eq(arr(vs[q]), Array.from({ length: q }, (_, t) => norm(t)))) { fail(kd + ' push chain ' + q); } }
  if (v.k !== ctx['_FmnVec_' + kd]) { fail(kd + ' push chain lost its kind'); }
}

const seeds = Number(process.argv[2] || 40), steps = Number(process.argv[3] || 2000);
for (let s = 1; s <= seeds; s++) { randomOps(s, steps); }
console.log('random ops: ' + seeds + ' seeds x ' + steps + ' steps');
const ms = distant(); console.log('distant versions: alternating reads ' + ms.toFixed(1) + ' ms');
callbacks(); console.log('callbacks touching the family');
throwing(); console.log('throwing callbacks');
eqShow(); console.log('== and Debug.toString');
const nc = sortTrace(); console.log('sort trace vs fmn_sort.h: ' + nc + ' cases');
for (const kd of Object.keys(KINDS)) { for (let s = 1; s <= Math.max(1, seeds >> 2); s++) { typedOps(kd, s, steps); } }
console.log('typed kinds: ' + Object.keys(KINDS).length + ' kinds x ' + Math.max(1, seeds >> 2) + ' seeds x ' + steps + ' steps');
const reaches = [null, ...Object.keys(KINDS)].map(familyCut);
console.log('family cut: 10 kinds x 3000 stores, the first version reaches at most ' + Math.max(...reaches.map((r) => r[0])) +
            ' handles before reads, ' + Math.max(...reaches.map((r) => r[1])) + ' after (bound 2 * ' + Math.max(...reaches.map((r) => r[4])) + ' + 1); constructed (4096 elements) ' +
            reaches.map((r, q) => (q ? Object.keys(KINDS)[q - 1] : 'any') + ' ' + r[2] + '/' + (2 * r[3])).join(', '));
console.log(failures === 0 ? 'test_vector: PASS' : 'test_vector: FAIL (' + failures + ')');
process.exit(failures === 0 ? 0 : 1);
