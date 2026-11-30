// W3 (docs/WASM-DESIGN.md section 9, W3 wire format): numeric Vectors in port payloads as typed arrays, through the shim of a
// reactor build of w3/src/W3Vec.fic. Each check sends a value on an incoming port and compares what the echoing outgoing port
// delivers by a deep comparison that includes each object's prototype (so a Float64Array never equals an Int8Array or an Array).
// Record fields arrive in Elm's order (name length, then bytes), and the comparison includes the key order.
//   node run_w3.mjs NAME.mjs [DROP.wasm]
// With DROP.wasm (the same reactor built with -DFIC_STATS -DFIC_DROP_ALL) the program is ended after the checks by the test export
// fic_wasm_finish, whose report must say that nothing was left alive. Prints `ok   <check>` or `FAIL <check>  <detail>`; exit 1 on a failure.
import fs from "node:fs";
import path from "node:path";
import util from "node:util";
import { pathToFileURL } from "node:url";

const [mjs, drop] = process.argv.slice(2);
let instance = null;                                       // the instance, for the memory size and fic_wasm_finish
const instantiate = WebAssembly.instantiate;
WebAssembly.instantiate = async function (...a) {
  const r = await instantiate.apply(WebAssembly, a);
  instance = r instanceof WebAssembly.Instance ? r : r.instance;
  return r;
};
const shim = await import(pathToFileURL(path.resolve(mjs)).href);
let out = "", err = "";
const app = await shim.init({ env: {}, stdout: (t) => { out += t; }, stderr: (t) => { err += t; }, wasm: drop ? fs.readFileSync(drop) : undefined });

const got = {};
for (const [name, p] of Object.entries(app.ports)) if (p.subscribe) p.subscribe((v) => (got[name] ??= []).push(v));

let bad = 0;
const report = (ok, what, detail) => { console.log((ok ? "ok   " : "FAIL ") + what + (ok ? "" : "  " + detail)); if (!ok) bad++; };
const isTyped = (x) => ArrayBuffer.isView(x) && !(x instanceof DataView);
const same = (a, b) => {
  if (typeof a !== typeof b) return false;
  if (a === null || b === null || typeof a !== "object") return Object.is(a, b);
  if (Object.getPrototypeOf(a) !== Object.getPrototypeOf(b)) return false;
  if (isTyped(a)) return a.length === b.length && a.every((x, i) => Object.is(x, b[i]));
  const ka = Object.keys(a), kb = Object.keys(b);
  return ka.length === kb.length && ka.every((k, i) => k === kb[i] && same(a[k], b[k]));
};
const show = (v) => util.inspect(v, { depth: 6, breakLength: Infinity });
const settle = async (ok) => { for (let i = 0; i < 200 && !ok(); i++) await new Promise((r) => setTimeout(r, 0)); };

// send v on <p>In; the next value of <p>Out
const echo = async (p, v) => {
  const before = (got[p + "Out"] || []).length;
  app.ports[p + "In"].send(v);
  await settle(() => (got[p + "Out"] || []).length > before);
  return (got[p + "Out"] || [])[before];
};
const check = async (what, p, v, want) => {
  try { const r = await echo(p, v); report(same(r, want), what, "got " + show(r) + ", want " + show(want)); }
  catch (e) { report(false, what, "threw " + (e.message || e)); }
};
// the decode error of a send (without the first line, which names the port)
const refusal = (p, v) => {
  try { app.ports[p + "In"].send(v); return null; } catch (e) { return String(e.message).split("\n").slice(1).join("\n"); }
};

const W64 = 18446744073709551615n;
// every numeric kind, a typed array of exactly the kind (the fast path) both ways
await check("Int: Float64Array", "vi", new Float64Array([1, -2, 9007199254740991]), new Float64Array([1, -2, 9007199254740991]));
await check("Float: Float64Array", "vf", new Float64Array([0.5, -1e300, 3]), new Float64Array([0.5, -1e300, 3]));
await check("Int8: Int8Array", "vc", new Int8Array([-128, 0, 127]), new Int8Array([-128, 0, 127]));
await check("Int16: Int16Array", "vh", new Int16Array([-32768, 32767]), new Int16Array([-32768, 32767]));
await check("Int32: Int32Array", "vn", new Int32Array([-2147483648, 2147483647]), new Int32Array([-2147483648, 2147483647]));
await check("Word8: Uint8Array", "vb", new Uint8Array([0, 255, 128]), new Uint8Array([0, 255, 128]));
await check("Word16: Uint16Array", "vH", new Uint16Array([0, 65535]), new Uint16Array([0, 65535]));
await check("Word32: Uint32Array", "vN", new Uint32Array([0, 4294967295]), new Uint32Array([0, 4294967295]));
await check("Word64: BigUint64Array above 2^53", "vw", new BigUint64Array([0n, W64, 2n ** 53n + 1n]), new BigUint64Array([0n, W64, 2n ** 53n + 1n]));
await check("Float32: Float32Array", "vg", new Float32Array([0.1, -3.5]), new Float32Array([0.1, -3.5]));
// plain Arrays
await check("Int8: Array", "vc", [1, -2, 3], new Int8Array([1, -2, 3]));
await check("Int: Array", "vi", [1, 2, -4503599627370497], new Float64Array([1, 2, -4503599627370497]));
await check("Float: Array", "vf", [1, 2.5], new Float64Array([1, 2.5]));
await check("Float32: Array (rounded)", "vg", [0.1], new Float32Array([Math.fround(0.1)]));
await check("Word64: Array of BigInt and safe integers", "vw", [1, 2n ** 60n, W64], new BigUint64Array([1n, 2n ** 60n, W64]));
await check("Word8: Array (widening in, narrowing out)", "vb", [7, 255, 0], new Uint8Array([7, 255, 0]));
await check("Word32: Array", "vN", [4294967295], new Uint32Array([4294967295]));
// typed arrays of another kind (checked, converted)
await check("Int8: Int32Array", "vc", new Int32Array([1, -2, 3]), new Int8Array([1, -2, 3]));
await check("Int: Int32Array", "vi", new Int32Array([5, -6]), new Float64Array([5, -6]));
await check("Int: BigInt64Array", "vi", new BigInt64Array([-5n, 2n ** 40n]), new Float64Array([-5, 2 ** 40]));
await check("Float: Float32Array", "vf", new Float32Array([0.5]), new Float64Array([0.5]));
await check("Word64: Uint32Array", "vw", new Uint32Array([7]), new BigUint64Array([7n]));
await check("Word16: Uint8Array", "vH", new Uint8Array([200]), new Uint16Array([200]));
// Word8: the program sees the widened values
{
  const n = out.length;
  await check("Word8: Uint8Array again", "vb", new Uint8Array([255, 1, 2]), new Uint8Array([255, 1, 2]));
  const ok = got.output && got.output.at(-1) === "vb sum 258";
  report(ok, "Word8: the program's sum of [255, 1, 2] is 258", "output " + show(got.output && got.output.at(-1)) + " " + out.slice(n));
}
// empty
await check("empty Int vector", "vi", [], new Float64Array([]));
await check("empty Word8 typed array", "vb", new Uint8Array(0), new Uint8Array(0));
await check("empty Word64 typed array", "vw", new BigUint64Array(0), new BigUint64Array(0));
// positions: a record field, a list, two levels down, several in one payload, a Vector of records
await check("in a record field (typed)", "rec", { name: "r", xs: new Float64Array([1, 2]) }, { xs: new Float64Array([1, 2]), name: "r" });
await check("in a record field (Array)", "rec", { name: "s", xs: [3] }, { xs: new Float64Array([3]), name: "s" });
await check("in a list", "lst", [new Int32Array([1]), [2, 3], new Int32Array(0)], [new Int32Array([1]), new Int32Array([2, 3]), new Int32Array(0)]);
await check("two levels down (record in record, Maybe in List)", "nest", { a: { b: new Uint16Array([9]) }, c: [null, new Int8Array([-1]), [5]] },
  { a: { b: new Uint16Array([9]) }, c: [null, new Int8Array([-1]), new Int8Array([5])] });
await check("several in one payload", "multi", [new Float32Array([1.5]), [3n, 4], new Float64Array([7])],
  [new Float32Array([1.5]), new BigUint64Array([3n, 4n]), new Float64Array([7])]);
await check("numeric Vectors inside a Vector of records", "vrec", [{ v: [1] }, { v: new Float64Array([2]) }],
  [{ v: new Float64Array([1]) }, { v: new Float64Array([2]) }]);
await check("Vector String stays a plain Array", "vs", ["a", "b"], ["a", "b"]);
// Json.Value: plain JSON both ways; a typed array inside one becomes an array of its numbers (as the C host interface)
await check("Json.Value unchanged", "json", { a: [1, 2], b: "x", c: null }, { a: [1, 2], b: "x", c: null });
await check("Json.Value: a Float64Array inside is an array", "json", { t: new Float64Array([1, 2]) }, { t: [1, 2] });
await check("Json.Value: an Int8Array inside is an array", "json", [new Int8Array([-1])], [[-1]]);
// placeholders cannot be forged
await check("a user string like an outgoing placeholder", "rec", { name: "\udfff0", xs: [1] }, { xs: new Float64Array([1]), name: "\ufffd0" });
{
  const r = refusal("vi", W64);
  report(r !== null && /Expecting/.test(r), "a BigInt equal to an incoming placeholder at a Vector position is refused", "got " + show(r));
}
// out of range elements: the error text of the List decoder (List Int8 port lc)
{
  const want = refusal("lc", [1, 300]);
  for (const [what, v] of [["Array", [1, 300]], ["Int16Array", new Int16Array([1, 300])], ["BigInt64Array", new BigInt64Array([1n, 300n])]]) {
    const r = refusal("vc", v);
    report(want !== null && r === want, "Int8 out of range (" + what + "): the List Int8 text", "got " + show(r) + ", want " + show(want));
  }
  const w2 = refusal("lc", [1.5]), r2 = refusal("vc", new Float64Array([1.5]));
  report(w2 !== null && r2 === w2, "Int8 not an integer (Float64Array): the List Int8 text", "got " + show(r2) + ", want " + show(w2));
  const r3 = refusal("vb", [-1]);
  report(r3 !== null && /json\[0\]/.test(r3), "Word8 -1: refused at json[0]", "got " + show(r3));
  const r4 = refusal("vw", [-1n]);
  report(r4 !== null && /json\[0\]/.test(r4), "Word64 -1n: refused at json[0]", "got " + show(r4));
  const r5 = refusal("rec", { name: "q", xs: ["a"] });
  report(r5 !== null && /json\.xs\[0\]/.test(r5), "a String in a Float vector field: refused at json.xs[0]", "got " + show(r5));
}
// a failure of the encoder after vectors were allocated (they are released: see the FIC_DROP_ALL report)
{
  let threw = false;
  try { app.ports.multiIn.send([new Float32Array([1]), [1n], { toJSON() { throw new Error("boom"); } }]); } catch (e) { threw = e.message === "boom"; }
  report(threw, "an exception of the value's toJSON is the send's exception", "");
}
// memory growth between two sends: the first typed array is a copy, unchanged and not detached
{
  const first = await echo("vf", new Float64Array([1, 2, 3]));
  const size0 = instance.exports.memory.buffer.byteLength;
  const big = new Float64Array(3000000).map((_, i) => i * 0.5);
  const second = await echo("vf", big);
  const grew = instance.exports.memory.buffer.byteLength > size0;
  report(grew && same(first, new Float64Array([1, 2, 3])) && first.buffer.byteLength === 24 && same(second, big),
    "memory growth between two sends", "grew " + grew + ", first " + show(first));
}
// unsubscribe still works and nothing more arrives
report(err === "", "nothing on stderr", show(err));

if (drop) {
  err = "";
  const rc = instance.exports.fic_wasm_finish();
  const ok = rc === 0 && /FIC_DROP_ALL: 0 objects checked, 0 bad, 0 live after the free/.test(err);
  report(ok, "FIC_DROP_ALL: nothing alive at the end", "finish " + rc + ": " + err.trim());
}
console.log("w3: " + bad + " failed");
process.exit(bad ? 1 : 0);
