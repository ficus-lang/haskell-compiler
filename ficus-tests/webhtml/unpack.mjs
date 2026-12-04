// WEB-size2: runtime/fic_wasm_unpack.js (the embedded page's ficUnpack and its inflater ficGunzip) against node's zlib:
//   node unpack.mjs <fic_wasm_unpack.js> [more files to round trip]
// Inputs of several shapes, each gzipped at levels 0 (stored blocks), 1, 6, 9 and with the fixed Huffman code; both routes of
// ficUnpack (DecompressionStream, and with it removed) give the input back. Truncated and altered texts throw (or, for an altered
// byte that the length check cannot see, give some result) and never run on. Prints one line; exit 1 on a failure.
import fs from "node:fs";
import zlib from "node:zlib";

const { ficUnpack, ficGunzip } = new Function(fs.readFileSync(process.argv[2], "utf8") + "\nreturn { ficUnpack, ficGunzip };")();
let seed = 12345;
const rnd = (n) => { seed = (Math.imul(seed, 1103515245) + 12345) >>> 0; return (seed >>> 8) % n; };
const make = (n, f) => Buffer.from(Uint8Array.from({ length: n }, (_, i) => f(i)));
const inputs = [make(0, () => 0), make(1, () => 65), make(300, () => 0), make(100000, () => 7),
                make(70000, () => rnd(256)), make(200000, () => rnd(4)), make(150000, (i) => (i % 40000 < 20000 ? rnd(256) : i % 251)),
                Buffer.from("abcabcabcabc hello hello ".repeat(2000)), ...process.argv.slice(3).map((f) => fs.readFileSync(f))];
for (let k = 0; k < 40; k++) { const m = 1 + rnd(40); inputs.push(make(rnd(3000), () => rnd(m))); }
const native = globalThis.DecompressionStream;
let checks = 0, failed = 0;
const check = (ok, what) => { checks++; if (!ok) { failed++; console.log("FAIL " + what); } };
const throws = (f) => { try { f(); return false; } catch { return true; } };
for (const [i, plain] of inputs.entries()) {
  for (const opts of [{ level: 0 }, { level: 1 }, { level: 6 }, { level: 9 }, { strategy: zlib.constants.Z_FIXED }]) {
    const packed = new Uint8Array(zlib.gzipSync(plain, opts));
    const what = `input ${i} (${plain.length} bytes) ${JSON.stringify(opts)}`;
    check(Buffer.compare(plain, Buffer.from(ficGunzip(packed))) === 0, "ficGunzip, " + what);
    if (opts.level !== 9) continue;
    check(Buffer.compare(plain, Buffer.from(await ficUnpack(packed))) === 0, "ficUnpack with DecompressionStream, " + what);
    delete globalThis.DecompressionStream;
    check(Buffer.compare(plain, Buffer.from(await ficUnpack(packed))) === 0, "ficUnpack without DecompressionStream, " + what);
    globalThis.DecompressionStream = native;
    for (const cut of [0, 5, 17, packed.length >> 1, packed.length - 1])
      if (cut < packed.length && plain.length > 0) check(throws(() => ficGunzip(packed.subarray(0, cut))), `truncated at ${cut}, ${what}`);
    for (let t = 0; t < 20; t++) {
      const other = packed.slice();
      other[10 + rnd(Math.max(1, other.length - 18))] ^= 1 << rnd(8);
      try { check(ficGunzip(other).length === plain.length, "altered, " + what); } catch { checks++; }
    }
  }
}
console.log(`unpack: ${checks} checks, ${failed} failed`);
process.exit(failed ? 1 : 0);
