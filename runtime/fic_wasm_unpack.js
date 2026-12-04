// ---- WEB-size2: the .wasm of the embedded page (terminal/src/WebHtml.hs) is gzipped. ficUnpack(packed) gives its bytes: with the
// browser's DecompressionStream, and where there is none (before Chrome 80, Firefox 113, Safari 16.4) with ficGunzip below, a small
// inflater (RFC 1951, RFC 1952) written for this page. ficGunzip reads only what the compiler writes: one gzip member without
// optional header fields. It checks the length of the result, not the CRC; a damaged text throws.
async function ficUnpack(packed) {
  if (typeof DecompressionStream !== "function") return ficGunzip(packed);
  const plain = new Response(packed).body.pipeThrough(new DecompressionStream("gzip"));
  return new Uint8Array(await new Response(plain).arrayBuffer());
}

function ficGunzip(src) {
  const bad = () => { throw new Error("the page's compressed WebAssembly is damaged"); };
  const end = src.length - 8;                                // the deflate data ends here: CRC-32 and the length follow
  if (end < 10 || src[0] !== 31 || src[1] !== 139 || src[2] !== 8 || src[3] !== 0) bad();
  const size = (src[end + 4] | src[end + 5] << 8 | src[end + 6] << 16 | src[end + 7] << 24) >>> 0;
  const out = new Uint8Array(size);
  let at = 10, hold = 0, held = 0, o = 0;
  const bits = (k) => {                                      // k <= 16 bits, the lowest first
    while (held < k) {
      if (at >= end) bad();
      hold |= src[at++] << held;
      held += 8;
    }
    const v = hold & ((1 << k) - 1);
    hold >>>= k;
    held -= k;
    return v;
  };
  // a canonical Huffman code from the code lengths: count[l] codes of length l, and the symbols in the order of their codes
  const table = (lengths) => {
    const count = new Uint16Array(16), next = new Uint16Array(16), symbol = new Uint16Array(lengths.length);
    for (let s = 0; s < lengths.length; s++) count[lengths[s]]++;
    count[0] = 0;
    for (let l = 1; l < 15; l++) next[l + 1] = next[l] + count[l];
    for (let s = 0; s < lengths.length; s++) if (lengths[s] !== 0) symbol[next[lengths[s]]++] = s;
    return { count, symbol };
  };
  const decode = (t) => {
    let code = 0, first = 0, index = 0;
    for (let l = 1; l <= 15; l++) {
      code |= bits(1);
      const c = t.count[l];
      if (code - first < c) return t.symbol[index + code - first];
      index += c;
      first = (first + c) << 1;
      code <<= 1;
    }
    return bad();
  };
  // the base values and extra bits of the length symbols 257..285 and of the distance symbols 0..29
  const lbase = [], lextra = [], dbase = [], dextra = [];
  for (let i = 0, b = 3; i < 28; i++) {
    const e = i < 8 ? 0 : (i >> 2) - 1;
    lbase.push(b);
    lextra.push(e);
    b += 1 << e;
  }
  lbase.push(258);
  lextra.push(0);
  for (let i = 0, b = 1; i < 30; i++) {
    const e = i < 4 ? 0 : (i >> 1) - 1;
    dbase.push(b);
    dextra.push(e);
    b += 1 << e;
  }
  const fixed = () => {
    const l = new Uint8Array(288).fill(8);
    l.fill(9, 144, 256);
    l.fill(7, 256, 280);
    return [table(l), table(new Uint8Array(30).fill(5))];
  };
  const dynamic = () => {
    const nlit = bits(5) + 257, ndist = bits(5) + 1, ncode = bits(4) + 4;
    const order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];
    const of = new Uint8Array(19);
    for (let i = 0; i < ncode; i++) of[order[i]] = bits(3);
    const codes = table(of), l = new Uint8Array(nlit + ndist);
    for (let i = 0; i < l.length;) {
      const s = decode(codes);
      if (s < 16) { l[i++] = s; continue; }
      if (s === 16 && i === 0) bad();
      const v = s === 16 ? l[i - 1] : 0;
      const run = s === 16 ? 3 + bits(2) : s === 17 ? 3 + bits(3) : 11 + bits(7);
      if (i + run > l.length) bad();
      l.fill(v, i, i + run);
      i += run;
    }
    return [table(l.subarray(0, nlit)), table(l.subarray(nlit))];
  };
  let last = 0;
  while (last === 0) {
    last = bits(1);
    const type = bits(2);
    if (type === 0) {                                        // stored: from the next byte on
      hold = 0;
      held = 0;
      const n = src[at] | src[at + 1] << 8;
      at += 4;
      if (at + n > end || o + n > size) bad();
      out.set(src.subarray(at, at + n), o);
      at += n;
      o += n;
    } else if (type < 3) {
      const [lit, dist] = type === 1 ? fixed() : dynamic();
      for (let s = decode(lit); s !== 256; s = decode(lit)) {
        if (s < 256) {
          if (o >= size) bad();
          out[o++] = s;
          continue;
        }
        if (s > 285) bad();
        const n = lbase[s - 257] + bits(lextra[s - 257]);
        const d = decode(dist);
        if (d > 29) bad();
        const back = dbase[d] + bits(dextra[d]);
        if (back > o || o + n > size) bad();
        for (let i = 0; i < n; i++, o++) out[o] = out[o - back];
      }
    } else bad();
  }
  if (o !== size) bad();
  return out;
}
