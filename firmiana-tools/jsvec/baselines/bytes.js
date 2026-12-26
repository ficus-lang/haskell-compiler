// JS-c3 baseline of firmiana-tests/jsvec-bench/bytes.fmn: 1e6 pushes into a growing Uint8Array, a checksum, chunks re-joined
'use strict';
const size = 1000000, chunk = 4096;
let buf = new Uint8Array(16), n = 0;
for (let i = 0; i < size; i++) {
  if (n === buf.length) { const b = new Uint8Array(buf.length * 2); b.set(buf); buf = b; }
  buf[n++] = (i * 7 + Math.floor(i / 3)) & 255;
}
const checksum = (a, len) => { let acc = 0; for (let i = 0; i < len; i++) acc = (acc * 31 + a[i]) % 1000000007; return acc; };
let w = new Uint8Array(16), m = 0;
for (let s = 0; s < n; s += chunk) {
  const part = buf.slice(s, Math.min(n, s + chunk));
  if (m + part.length > w.length) { let c = w.length; while (c < m + part.length) c *= 2; const b = new Uint8Array(c); b.set(w.subarray(0, m)); w = b; }
  w.set(part, m); m += part.length;
}
console.log(m + ' ' + checksum(buf, n) + ' ' + checksum(w, m));
