# hand.py [NAME...]: GG-1 hand edits of the C of countsplit built by the VEC-LOOP compiler (the GOURDON-GAP edits on today's names).
# Reads new.c from the current folder; writes v-NAME.c. Build: gcc -std=c99 -O2 -mpopcnt -ffp-contract=off v-NAME.c -o NAME -lm -lpthread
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

QUERY = ["f241_countAt", "f266_prefixAt", "f267_countInWord", "f324_countAt", "f334_countAtByBlocks"]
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
    int64_t i = v_first + v_t, st = f338_step(v_factors, i, v_prime);
    if (FIC_VECTOR_IN_RANGE(v_selected, v_found)) FIC_VECTOR_AT(v_selected, int64_t, v_found) = i;
    else v_selected = fic_vector_set(v_found, &i, v_selected, "compact4");
    v_t++; v_found += st;
  }
"""
def notest(s):
    s = body(s, "f266_prefixAt", "  return (int64_t)FIC_VECTOR_AT(v_prefixes, uint32_t, v_i);\n")
    return body(s, "f240_wordAt", "  return FIC_VECTOR_AT(v_words, int64_t, v_i);\n")
def udiv(s):
    return body(s, "f141_wheelIndex", "  uint64_t x = (uint64_t)v_x;\n  return 8 * (int64_t)(x / 30) + f76_wheelPosition((int64_t)(x % 30));\n")
V = {
  "ref": src,
  "inl": inl(src, QUERY),
  "comp4": body(src, "f331_compact", COMPACT),
  "notest": notest(src),
  "udiv": udiv(src),
  "all": udiv(notest(inl(body(src, "f331_compact", COMPACT), QUERY))),
}
for n in sys.argv[1:] or V:
    open("v-%s.c" % n, "w").write(V[n])
    print(n)
