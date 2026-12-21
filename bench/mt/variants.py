#!/usr/bin/env python3
"""variants.py COUNTSPLIT.c OUTDIR -- what-if copies of the GENERATED C of countsplit (MT-MEASURE). Scratch only: neither the
compiler nor the runtime changes. The copies differ from the original only in:
  guard    the innermost marking loop (Sieve.Cull.markStride): one range test before the loop, data pointer in a local
  byte     the same with a byte OR (`p[b] |= m`) in place of a 64-bit word OR with a computed shift
  unroll8  the same, eight steps a turn, one copy for each of the 8 bits, so the mask is a literal (what H22's cull8 gives)
  nochk    every read and write of a Vector without its range test (Gourdon only: the sieve ends a loop on Nothing)
"""
import re, sys

src, out = sys.argv[1], sys.argv[2]
s = open(src).read()
# the copy of markStride whose page is known to be unique (the other one starts with fic_vector_own)
hits = list(re.finditer(r"static fic_ref f\d+_markStride\(int64_t v_byte[^;{]*\{\n(?!  v_page = fic_vector_own)", s))
if len(hits) != 1:
    sys.exit("FAIL variants.py: %d copies of markStride" % len(hits))
at = hits[0].end()
GUARD = "  if (v_byte >= 0 && v_to <= 8 * FIC_VECTOR_LEN(v_page) && v_stride > 0) {\n    int64_t b = v_byte;\n%s\n    return v_page;\n  }\n"
WORDS = "    uint64_t *d = &FIC_VECTOR_AT(v_page, uint64_t, 0);\n"
BYTES = "    uint8_t *d = (uint8_t *)&FIC_VECTOR_AT(v_page, uint64_t, 0);\n"
turn = " ".join("d[b + %d * s] |= M;" % k for k in range(8))
kernels = {
    "guard": WORDS + "    for (; b < v_to; b += v_stride) { uint64_t x = 8 * (uint64_t)b + (uint64_t)v_bit; d[x >> 6] |= (uint64_t)1 << (x & 63); }",
    "byte": BYTES + "    uint8_t m = (uint8_t)(1u << v_bit);\n    for (; b < v_to; b += v_stride) d[b] |= m;",
    "unroll8": BYTES + "    int64_t s = v_stride;\n    switch (v_bit) {\n" + "".join(
        "#define M %d\n    case %d: for (; b < v_to - 7 * s; b += 8 * s) { %s } for (; b < v_to; b += s) d[b] |= M; break;\n#undef M\n"
        % (1 << k, k, turn) for k in range(8)) + "    }",
}
for name, body in kernels.items():
    with open("%s/v-%s.c" % (out, name), "w") as f:
        f.write(s[:at] + GUARD % body + s[at:])
reads = re.compile(r"if \(INT64_C\(0\) <= (\w+)\) \{\s*int64_t (\w+) = FIC_VECTOR_LEN\((\w+)\);\s*(\w+) = \(\1 < \2\);\s*\} else \{\s*\4 = 0;\s*\}")
t, n = reads.subn(lambda m: "%s = 1;" % m[4], s)
t, k = re.subn(r"#define FIC_VECTOR_IN_RANGE\(v, i\).*", "#define FIC_VECTOR_IN_RANGE(v, i) ((void)(v), (void)(i), 1)", t)
if n == 0 or k != 1:
    sys.exit("FAIL variants.py: %d range tests of reads, %d definitions of the test of writes" % (n, k))
with open(out + "/v-nochk.c", "w") as f:
    f.write(t)
