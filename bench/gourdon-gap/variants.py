# variants.py [NAME...]: hand edits of the C of countsplit (GOURDON-GAP, docs/notes/GOURDON-GAP.md). Reads new.c from the current folder:
# bin/elmficPT1 make bench/gourdon/src/CountSplit.fic --output=new.c; writes v-NAME.c; build each as gcc -std=c99 -O2 -g -mpopcnt -ffp-contract=off v-NAME.c -o gcc-NAME -lm -lpthread
import re, sys
src = open("new.c").read()

def inl(s, names):
    for n in names:
        pat = re.compile(r"^static ([^;\n]*\b%s\([^;\n]*\)) \{" % re.escape(n), re.M)
        s, k = pat.subn(r"static inline __attribute__((always_inline)) \1 {", s)
        assert k == 1, n
    return s

def body(s, name, new):
    a = re.search(r"^static [^;\n]*\b%s\([^;\n]*\) \{\n" % re.escape(name), s, re.M)
    b = s.index("\n}\n", a.end())
    return s[:a.end()] + new + s[b + 1:]

# one pass over the page: the 8 planes of a wheel turn in one loop (as the Haskell's counted kernels); WORD = the same word
# read-modify-write as countedStride; BYTE = byte read, or and write. Culls commute, so page, blocks and removed are equal.
ONEPASS = r"""
  int64_t b[8], bit[8];
  for (int k = 0; k < 8; k++) {
    int64_t ix = f142_wheelIndex(v_value);
    b[k] = v_from + (ix >> 3); bit[k] = ix & 7;
    v_value += v_prime * f297_residueGap(v_position); v_position++;
  }
  int ok = v_to <= INT64_C(72057594037927936) && v_prime > 0 && v_prime <= INT64_C(1) << 40
           && ((v_to - 1) >> 3) < FIC_VECTOR_LEN(v_page) && ((v_to - 1) >> 6) < FIC_VECTOR_LEN(v_blocks);
  for (int k = 0; k < 8; k++) ok = ok && b[k] >= 0;
  if (!ok) {
    for (int k = 0; k < 8; k++) {
      fic_s_ppi r = f333_countedStride(b[k], v_to, v_prime, bit[k], v_page, v_blocks, v_removed);
      v_page = r.f0; v_blocks = r.f1; v_removed = r.f2;
    }
    return (fic_s_ppi){ v_page, v_blocks, v_removed };
  }
  v_page = fic_vector_own(v_page, "onepass"); v_blocks = fic_vector_own(v_blocks, "onepass");
  uint16_t *blk = (uint16_t *)(void *)FIC_VECTOR(v_blocks)->data;
#if ONEPASS_BYTE
  uint8_t *pg = (uint8_t *)FIC_VECTOR(v_page)->data;
#define CULL(k) { int64_t y = b[k]; uint8_t m = (uint8_t)(1u << bit[k]); uint8_t o = pg[y]; int64_t e = !(o & m); pg[y] = o | m; blk[y >> 6] -= (uint16_t)e; v_removed += e; b[k] = y + v_prime; }
#else
  uint64_t *pg = (uint64_t *)(void *)FIC_VECTOR(v_page)->data;
#define CULL(k) { int64_t y = b[k]; int64_t ix = 8 * y + bit[k]; uint64_t o = pg[ix >> 6]; int64_t e = (int64_t)((~o >> (ix & 63)) & 1); pg[ix >> 6] = o | ((uint64_t)1 << (ix & 63)); blk[y >> 6] -= (uint16_t)e; v_removed += e; b[k] = y + v_prime; }
#endif
  int64_t hi = b[0]; for (int k = 1; k < 8; k++) if (b[k] > hi) hi = b[k];
  while (hi < v_to) { CULL(0) CULL(1) CULL(2) CULL(3) CULL(4) CULL(5) CULL(6) CULL(7) hi += v_prime; }
  for (int k = 0; k < 8; k++) while (b[k] < v_to) CULL(k)
#undef CULL
  return (fic_s_ppi){ v_page, v_blocks, v_removed };
"""
QUERY = ["f246_countAt", "f270_prefixAt", "f271_countInWord", "f322_countAt", "f329_countAtByBlocks"]
COMPACT = r"""
  v_selected = fic_vector_own(v_selected, "compact4");
  if (v_first >= 0 && v_t >= 0 && v_found >= 0 && v_length <= 4096 && v_first + v_length <= FIC_VECTOR_LEN(v_factors)
      && v_found + (v_length - v_t) <= FIC_VECTOR_LEN(v_selected)) {
    const uint16_t *f = (const uint16_t *)(const void *)FIC_VECTOR(v_factors)->data;
    int64_t *sel = (int64_t *)(void *)FIC_VECTOR(v_selected)->data;
#define ONE { int64_t i = v_first + v_t; sel[v_found] = i; v_found += (int64_t)f[i] > v_prime; v_t++; }
    while (v_t + 4 <= v_length) { ONE ONE ONE ONE }
    while (v_t < v_length) ONE
#undef ONE
    return (fic_s_ip){ v_found, v_selected };
  }
  for (;;) {
    if (v_t >= v_length) return (fic_s_ip){ v_found, v_selected };
    int64_t i = v_first + v_t, st = f331_step(v_factors, i, v_prime);
    if (FIC_VECTOR_IN_RANGE(v_selected, v_found)) FIC_VECTOR_AT(v_selected, int64_t, v_found) = i;
    else v_selected = fic_vector_set(v_found, &i, v_selected, "compact4");
    v_t++; v_found += st;
  }
"""
ONEPASS2 = ONEPASS.split("  v_page = fic_vector_own")[0] + r"""
  v_page = fic_vector_own(v_page, "onepass"); v_blocks = fic_vector_own(v_blocks, "onepass");
  {
  uint16_t *restrict blk = (uint16_t *)(void *)FIC_VECTOR(v_blocks)->data;
  uint8_t *restrict pg = (uint8_t *)FIC_VECTOR(v_page)->data;
  const int64_t p = v_prime, to = v_to;
  int64_t y0 = b[0], y1 = b[1], y2 = b[2], y3 = b[3], y4 = b[4], y5 = b[5], y6 = b[6], y7 = b[7];
  const uint8_t m0 = 1u << bit[0], m1 = 1u << bit[1], m2 = 1u << bit[2], m3 = 1u << bit[3], m4 = 1u << bit[4], m5 = 1u << bit[5], m6 = 1u << bit[6], m7 = 1u << bit[7];
  int64_t rem = 0;
#define C(y, m) { uint8_t o = pg[y]; uint32_t e = !(o & m); pg[y] = o | m; blk[(y) >> 6] -= (uint16_t)e; rem += e; y += p; }
  int64_t hi = y0; hi = y1 > hi ? y1 : hi; hi = y2 > hi ? y2 : hi; hi = y3 > hi ? y3 : hi; hi = y4 > hi ? y4 : hi; hi = y5 > hi ? y5 : hi; hi = y6 > hi ? y6 : hi; hi = y7 > hi ? y7 : hi;
  for (; hi < to; hi += p) { C(y0, m0) C(y1, m1) C(y2, m2) C(y3, m3) C(y4, m4) C(y5, m5) C(y6, m6) C(y7, m7) }
  while (y0 < to) C(y0, m0)
  while (y1 < to) C(y1, m1)
  while (y2 < to) C(y2, m2)
  while (y3 < to) C(y3, m3)
  while (y4 < to) C(y4, m4)
  while (y5 < to) C(y5, m5)
  while (y6 < to) C(y6, m6)
  while (y7 < to) C(y7, m7)
#undef C
  v_removed += rem;
  }
  return (fic_s_ppi){ v_page, v_blocks, v_removed };
"""
def notest(s):
    s = body(s, "f270_prefixAt", "  return (int64_t)FIC_VECTOR_AT(v_prefixes, uint32_t, v_i);\n")
    return body(s, "f245_wordAt", "  return FIC_VECTOR_AT(v_words, int64_t, v_i);\n")
def udiv(s):
    a = "static int64_t fic_idiv(int64_t a, int64_t b) {"
    assert s.count(a) == 1
    return s.replace(a, a + "\n  if (__builtin_expect(a >= 0 && b > 0, 1)) return (int64_t)((uint64_t)a / (uint64_t)b);")
ONEPASSW = ONEPASS2.replace("uint8_t *restrict pg = (uint8_t *)FIC_VECTOR(v_page)->data;", "uint64_t *restrict pg = (uint64_t *)(void *)FIC_VECTOR(v_page)->data;").replace(
  "#define C(y, m) { uint8_t o = pg[y]; uint32_t e = !(o & m); pg[y] = o | m;",
  "#define C(y, m) { uint64_t mm = (uint64_t)m << (8 * ((y) & 7)); uint64_t o = pg[(y) >> 3]; uint32_t e = !(o & mm); pg[(y) >> 3] = o | mm;")
EIGHT = ONEPASS2.split("  int64_t hi = y0;")[0] + r"""
  while (y0 < to) C(y0, m0)
  while (y1 < to) C(y1, m1)
  while (y2 < to) C(y2, m2)
  while (y3 < to) C(y3, m3)
  while (y4 < to) C(y4, m4)
  while (y5 < to) C(y5, m5)
  while (y6 < to) C(y6, m6)
  while (y7 < to) C(y7, m7)
#undef C
  v_removed += rem;
  }
  return (fic_s_ppi){ v_page, v_blocks, v_removed };
"""
V = {
  "ref": src,
  "inl": inl(src, QUERY),
  "cull1": body(src, "f332_countedPlanes", "#define ONEPASS_BYTE 0\n" + ONEPASS),
  "cull1b": body(src, "f332_countedPlanes", "#define ONEPASS_BYTE 1\n" + ONEPASS),
  "cull1c": body(src, "f332_countedPlanes", ONEPASS2),
  "all2": inl(body(body(src, "f332_countedPlanes", ONEPASS2), "f326_compact", COMPACT), QUERY),
  "all2q": notest(inl(body(body(src, "f332_countedPlanes", ONEPASS2), "f326_compact", COMPACT), QUERY)),
  "all2u": udiv(inl(body(body(src, "f332_countedPlanes", ONEPASS2), "f326_compact", COMPACT), QUERY)),
  "all3": udiv(notest(inl(body(body(src, "f332_countedPlanes", ONEPASS2), "f326_compact", COMPACT), QUERY))),
  "cull1w": body(src, "f332_countedPlanes", ONEPASSW),
  "cull8b": body(src, "f332_countedPlanes", EIGHT),
  "comp4": body(src, "f326_compact", COMPACT),
  "all": inl(body(body(src, "f332_countedPlanes", "#define ONEPASS_BYTE 1\n" + ONEPASS), "f326_compact", COMPACT), QUERY),
}
for n in sys.argv[1:] or V:
    open("v-%s.c" % n, "w").write(V[n])
    print(n)
