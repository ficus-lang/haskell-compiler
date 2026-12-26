// firmiana-tools/jsvec/feedback.js -- JS-c design note: do kernels made by one factory share V8's type feedback?  The same read loop over
// a Float64Array, (1) through a factory's closure while a second closure of the same factory has read a Uint8Array and a plain
// Array, (2) through a copy of the kernel made from its own source text (new Function), which has its own feedback.
'use strict';
var src = 'return function (v, i) { return v.a[i]; };';
function factory() { return function (v, i) { return v.a[i]; }; }
var M = 1000000, F = new Float64Array(M); for (var q = 0; q < M; q++) F[q] = q * 0.25;
var runSrc = 'var s = 0; for (var r = 0; r < 20; r++) for (var i = 0; i < M; i++) s += get(v, i); return s;';
// each loop has its own source text (as each call site of the generated program does)
function mkRun() { return new Function('get', 'v', 'M', runSrc); }
var runF = mkRun(), runO = mkRun();
function run(get, v) { return (get === gF ? runF : runO)(get, v, M); }
function best(name, f) { var t = Infinity; for (var k = 0; k < 5; k++) { var s = process.hrtime.bigint(); f(); var e = Number(process.hrtime.bigint() - s) / 1e6; if (e < t) t = e; } console.log(name.padEnd(46) + t.toFixed(2).padStart(10) + ' ms'); }
var mode = process.argv[2];
var gF = mode === 'text' ? new Function(src)() : factory();
var gO = mode === 'text' ? new Function(src)() : factory();
run(gO, { a: new Uint8Array(M) }); run(gO, { a: new Array(M).fill(0) }); run(gO, { a: F });
if (!mode) { ['closure', 'text'].forEach(function (m) { process.stdout.write(require('child_process').execFileSync(process.execPath, [__filename, m]).toString()); }); }
else { best('read 2e7 Float64 via ' + (mode === 'text' ? 'own source text' : 'factory closure'), function () { run(gF, { a: F }); }); }
