// JS-c3 baseline of firmiana-tests/jsvec-bench/sieve.fmn: the same sieve by hand on a Uint8Array, n = 5e6
'use strict';
const limit = 5000000;
const v = new Uint8Array(limit + 1).fill(1);
v[0] = 0; v[1] = 0;
for (let i = 2; i * i <= limit; i++) {
  if (v[i] === 1) { for (let j = i * i; j <= limit; j += i) v[j] = 0; }
}
let n = 0;
for (let i = 0; i <= limit; i++) n += v[i];
console.log(String(n));
