// firmiana-tools/jsvec/bench.js -- JS-c design note (docs/JS-VECTOR-DESIGN.md): micro-benchmarks of a prototype version array
// (persistent array with rerooting, Baker / Conchon-Filliatre) against hand-written JavaScript and against copy on update.
// Run: node firmiana-tools/jsvec/bench.js   (prints one line per measurement; best of 5 runs, milliseconds)
'use strict';

// ---- prototype version array --------------------------------------------------------------------------------------------
// root: a !== null (the buffer, capacity a.length), n its length.  Other: a === null, p one step newer, (i, x): to get this
// version's content from p's, store x at index i.  Every handle keeps its own length n.
function V(a, n) { this.a = a; this.n = n; this.p = null; this.i = 0; this.x = undefined; }

function reroot(h) {
  var path = [], r = h;
  while (r.a === null) { path.push(r); r = r.p; }
  for (var j = path.length - 1; j >= 0; j--) {
    var c = path[j], a = r.a, i = c.i, old = a[i];
    a[i] = c.x;
    r.a = null; r.p = c; r.i = i; r.x = old;
    c.a = a; c.p = null; c.x = undefined;
    r = c;
  }
}
function get(i, v) { if (v.a === null) reroot(v); return v.a[i]; }
function set(i, x, v) {
  if (v.a === null) reroot(v);
  if (i < 0 || i >= v.n) return v;
  var a = v.a, h = new V(a, v.n);
  v.a = null; v.p = h; v.i = i; v.x = a[i];
  a[i] = x;
  return h;
}
function push(x, v, mk) {
  if (v.a === null) reroot(v);
  var a = v.a, n = v.n;
  if (n === a.length) {                       // full: a fresh buffer, a new independent root
    var b = mk(n < 4 ? 4 : 2 * n);
    for (var k = 0; k < n; k++) b[k] = a[k];
    b[n] = x;
    return new V(b, n + 1);
  }
  var h = new V(a, n + 1);
  v.a = null; v.p = h; v.i = n; v.x = a[n];
  a[n] = x;
  return h;
}

// ---- harness ------------------------------------------------------------------------------------------------------------
function best(name, f) {
  var t = Infinity, r;
  for (var k = 0; k < 5; k++) { var s = process.hrtime.bigint(); r = f(); var e = Number(process.hrtime.bigint() - s) / 1e6; if (e < t) t = e; }
  console.log(name.padEnd(46) + t.toFixed(2).padStart(10) + ' ms   (' + r + ')');
  return t;
}

var N = 5000000;
function sieveHand() {
  var s = new Uint8Array(N + 1), c = 0;
  for (var i = 2; i <= N; i++) { if (s[i] === 0) { c++; for (var j = i * i; j <= N; j += i) s[j] = 1; } }
  return c;
}
function sieveVA(mk) {
  return function () {
    var v = new V(mk(N + 1), N + 1), c = 0;
    for (var i = 2; i <= N; i++) { if (get(i, v) === 0) { c++; for (var j = i * i; j <= N; j += i) v = set(j, 1, v); } }
    return c;
  };
}
var mkU8 = function (n) { return new Uint8Array(n); };
var mkArr0 = function (n) { var a = new Array(n); for (var k = 0; k < n; k++) a[k] = 0; return a; };

var M = 1000000;
function pushHand() { var a = []; for (var i = 0; i < M; i++) a.push(i * 0.5); return a.length; }
function pushVA() { var mk = function (n) { return new Float64Array(n); }, v = new V(mk(0), 0); for (var i = 0; i < M; i++) v = push(i * 0.5, v, mk); return v.n; }
function pushVAarr() { var mk = function (n) { return new Array(n); }, v = new V(mk(0), 0); for (var i = 0; i < M; i++) v = push(i * 0.5, v, mk); return v.n; }

var F = new Float64Array(M); for (var q = 0; q < M; q++) F[q] = q * 0.25;
var FV = new V(F, M);
function readHand() { var s = 0; for (var r = 0; r < 20; r++) for (var i = 0; i < M; i++) s += F[i]; return s; }
function readVA() { var s = 0; for (var r = 0; r < 20; r++) for (var i = 0; i < M; i++) s += get(i, FV); return s; }

var C = 20000;
function setCopy() { var a = new Uint8Array(C); for (var i = 0; i < C; i++) { a = a.slice(); a[i] = 1; } return a.length; }
function setVAsmall() { var v = new V(new Uint8Array(C), C); for (var i = 0; i < C; i++) v = set(i, 1, v); return v.n; }

function rerootPingPong(d) {
  return function () {
    var v0 = new V(new Float64Array(1000), 1000), v = v0;
    for (var i = 0; i < d; i++) v = set(i % 1000, i, v);
    var s = 0;
    for (var k = 0; k < 1000; k++) s += get(0, v0) + get(0, v);   // 2000 reroots of distance d
    return s;
  };
}

// each case runs in its own process (node bench.js CASE), so that get/set see one buffer kind (as per-kind kernels would)
var cases = {
  sieve: function () { var h = best('sieve 5e6, hand Uint8Array', sieveHand); var a = best('sieve 5e6, version array on Uint8Array', sieveVA(mkU8)); console.log('  ratio ' + (a / h).toFixed(2) + 'x'); },
  sievePlain: function () { var h = best('sieve 5e6, hand Uint8Array', sieveHand); var b = best('sieve 5e6, version array on plain Array', sieveVA(mkArr0)); console.log('  ratio ' + (b / h).toFixed(2) + 'x'); },
  push: function () { var ph = best('push 1e6 Float, hand Array.push', pushHand); var pv = best('push 1e6 Float, version array Float64Array', pushVA); console.log('  ratio ' + (pv / ph).toFixed(2) + 'x'); },
  pushPlain: function () { var ph = best('push 1e6 Float, hand Array.push', pushHand); var pa = best('push 1e6 Float, version array plain Array', pushVAarr); console.log('  ratio ' + (pa / ph).toFixed(2) + 'x'); },
  read: function () { var rh = best('read 2e7 Float64, hand', readHand); var rv = best('read 2e7 Float64, version array get', readVA); console.log('  ratio ' + (rv / rh).toFixed(2) + 'x'); },
  copy: function () { var sc = best('set loop 2e4, copy on update (slice)', setCopy); var sv = best('set loop 2e4, version array', setVAsmall); console.log('  ratio copy/VA ' + (sc / sv).toFixed(0) + 'x'); },
  reroot: function () { [10, 100, 1000].forEach(function (d) { var t = best('reroot ping-pong, distance ' + d + ', 2000 reads', rerootPingPong(d)); console.log('  per reroot step ' + (t * 1e6 / (2000 * d)).toFixed(1) + ' ns'); }); }
};
if (process.argv[2]) { cases[process.argv[2]](); }
else {
  console.log('node ' + process.version);
  var cp = require('child_process');
  Object.keys(cases).forEach(function (k) { process.stdout.write(cp.execFileSync(process.execPath, [__filename, k]).toString()); });
}
