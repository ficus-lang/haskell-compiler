#!/usr/bin/env python3
"""trial.py COUNTSPLIT.c OUTDIR -- PT-1 (docs/notes/PT-1.md): what-if copies of the GENERATED C of countsplit, for measuring only.

Each accepted loop gets what the slice would generate: one test before the loop and, behind it, a fast loop F, the loop's own text with
the proved tests true (in the helpers it calls too: copies named .._F). The loop as it was stays behind it. The copies:
  cull         the two marking loops of Sieve.Cull (markStride, both clones, and countedStride)
  cull-flat    the same, with the helpers and the tail temporaries written out by hand, still through v_page
  cull-ptr     the same as cull-flat, with the data pointer in a local
  cull-fresh   cull, but F's vector goes through a new local in each turn, as an update that may return another vector would
  cull-order   cull, but the counter's next value is computed at the end of the turn, not at its start (as cull-flat does)
  steps        cull, and the plain tail loops with a literal step: orWords, copyWords, sumBlocks, sumWords, sumUnset, and the reads by
               the counter in compact, querySelected, pairLoop and aLoop
  steps-ptr    steps, with cull-ptr's marking loops
  standin      no loop F: the test of every `update` clone true (what bench/prime-alg/standin.py does for a named function)
  reads        only the single reads true: wordAt, prefixAt, piAt, factorAt, primeAt (no loop F). Not sound: a ceiling
  reads-steps  reads and steps-ptr: the ceiling of both
"""
import re, sys

src, out = sys.argv[1], sys.argv[2]
s0 = open(src).read()
READ = re.compile(r"if \(INT64_C\(0\) <= (\w+)\) \{\s*int64_t (\w+) = FIC_VECTOR_LEN\((\w+)\);\s*(\w+) = \(\1 < \2\);\s*\} else \{\s*\4 = 0;\s*\}")
HEAD = ("#define RG_YES(v, i) ((void)(v), (void)(i), 1)\n"
        # the counter goes up from x to below end by step: no turn adds beyond 2^56 + 2^62
        "#define RG_UP(x, end, step) ((x) >= 0 && (x) < (end) && (end) <= (INT64_C(1) << 56) && (step) > 0 && (step) <= (INT64_C(1) << 62))\n"
        # the counter goes down by 1 from x to `low` (>= 0): the greatest index is the first
        "#define RG_DOWN(x, low) ((low) >= 0 && (x) >= (low))\n"
        # an invariant offset small enough that the index does not wrap
        "#define RG_OFF(c) ((c) >= 0 && (c) <= (INT64_C(1) << 61))\n")


def functions(text, name):
    """every clone called f<N>_name: (match, C name)"""
    return [(m, m[1]) for m in re.finditer(r"^static [\w ]+? (f\d+_%s)\([^;{]*\{\n.*?^\}\n" % re.escape(name), text, re.M | re.S)]


def free(text):   # every range test of a read or a write true
    text = READ.sub(r"\4 = 1;", text)
    return text.replace("FIC_VECTOR_IN_RANGE(", "RG_YES(")


def helper(text, cname):
    """a copy of the helper `cname` without its tests, and of the helpers it calls; returns (text, name of the copy)"""
    new = cname + "_F"
    if new + "(" in text: return text, new
    m = re.search(r"^static [\w ]+? %s\([^;{]*\{\n.*?^\}\n" % cname, text, re.M | re.S)
    body = free(m[0])
    for sub in sorted(set(re.findall(r"\b(f\d+_(?:update|wordAt|factorAt|primeAt))\(", body)) - {cname}):
        text, n = helper(text, sub)
        body = re.sub(r"\b%s\(" % sub, n + "(", body)
    m = re.search(r"^static [\w ]+? %s\([^;{]*\{\n.*?^\}\n" % cname, text, re.M | re.S)
    return text[:m.end()] + "\n" + body.replace(cname + "(", new + "(") + "\n" + text[m.end():], new


def fast(text, name, cond, only=None, kernel=None, fresh=False, params=None):
    """give every clone of loop `name` a fast loop. only: the vectors whose tests go (None: all). kernel: F written by hand"""
    done = 0
    for cname in [c for m, c in functions(text, name) if params is None or params in m[0].split("{")[0]]:
        m = next(m for m, c in functions(text, name) if c == cname)
        head, loop = m[0].split("  for (;;) {\n", 1)
        loop = "  for (;;) {\n" + loop.rsplit("}\n", 1)[0]
        if kernel: f = kernel
        else:
            f = READ.sub(lambda r: r[4] + " = 1;" if only is None or r[3] in only else r[0], loop)
            if only is None: f = f.replace("FIC_VECTOR_IN_RANGE(", "RG_YES(")
            for sub in sorted(set(re.findall(r"\b(f\d+_(?:markBit|update|wordAt|factorAt|primeAt|step))\(", f))):
                if name == "querySelected": continue            # factorAt: an index read from memory
                text, n = helper(text, sub)
                f = re.sub(r"\b%s\(" % sub, n + "(", f)
            if fresh: f = re.sub(r"v_page = (tail\d+);", r"{ fic_ref volatile_page = \1; __asm__(\"\" : \"+r\"(volatile_page)); v_page = volatile_page; }", f).replace('\\"', '"')
        m = next(m for m, c in functions(text, name) if c == cname)
        text = text[:m.start()] + head + "  if (__builtin_expect(%s, 1)) {\n%s  }\n" % (cond, f) + loop + "}\n" + text[m.end():]
        done += 1
    if not done: sys.exit("FAIL trial.py: no loop " + name)
    print("  %-14s %d clones" % (name, done))
    return text


MARK = "RG_UP(v_byte, v_to, v_stride) && RG_OFF(v_bit) && ((8 * (v_to - 1) + v_bit) >> 6) < FIC_VECTOR_LEN(v_page)"
COUNT = MARK + " && ((v_to - 1) >> 6) < FIC_VECTOR_LEN(v_blocks)"
PAGE, BLOCK = "FIC_VECTOR_AT(v_page, int64_t, %s)", "FIC_VECTOR_AT(v_blocks, uint16_t, %s)"
MARK_K = """%s    for (;;) {
      if (v_byte >= v_to) return v_page;
      int64_t x = 8 * v_byte + v_bit, i = x >> 6;
      %s = %s | (int64_t)((uint64_t)1 << (x & 63));
      v_byte += v_stride;
    }
"""
COUNT_K = """%s    for (;;) {
      if (v_byte >= v_to) return (fic_s_ppi){ v_page, v_blocks, v_removed };
      int64_t x = 8 * v_byte + v_bit, i = x >> 6, old = %s, e = (int64_t)((~(uint64_t)old >> (x & 63)) & 1), k = v_byte >> 6;
      %s = old | (int64_t)((uint64_t)1 << (x & 63));
      %s = (uint16_t)(%s - e);
      v_removed += e; v_byte += v_stride;
    }
"""
P1 = "    int64_t *rg_p = &FIC_VECTOR_AT(v_page, int64_t, 0);\n"
P2 = P1 + "    uint16_t *rg_b = &FIC_VECTOR_AT(v_blocks, uint16_t, 0);\n"
OWN = "fic_ref v_page)"       # Sieve.Cull's, not Sieve.Kept's (its vector is v_words)


def cull(t, form):
    mk = ck = None
    if form == "flat":
        mk = MARK_K % ("", PAGE % "i", PAGE % "i"); ck = COUNT_K % ("", PAGE % "i", PAGE % "i", BLOCK % "k", BLOCK % "k")
    if form == "ptr":
        mk = MARK_K % (P1, "rg_p[i]", "rg_p[i]"); ck = COUNT_K % (P2, "rg_p[i]", "rg_p[i]", "rg_b[k]", "rg_b[k]")
    t = fast(t, "markStride", MARK, kernel=mk, fresh=form == "fresh", params=OWN)
    return fast(t, "countedStride", COUNT, kernel=ck, fresh=form == "fresh")


def order(t):
    """in every F of the marking loops: move `tailN = v_byte + v_stride` down to the assignment of v_byte"""
    def one(m):
        f = m[0]; d = re.search(r"\n *int64_t (tail\d+) = (FIC_ADD64\(v_byte, v_stride\));", f)
        f = f.replace(d[0], "", 1).replace("      v_byte = %s;\n" % d[1], "", 1)
        return f.replace("      continue;", "      v_byte = %s;\n      continue;" % d[2], 1)
    t, n = re.subn(r"  if \(__builtin_expect\(RG_UP\(v_byte, v_to, v_stride\).*?      continue;", one, t, flags=re.S)
    assert n == 3
    return t


def steps(t):
    up = "RG_UP(%s, %s, 1)"
    words = (up % ("v_i", "v_count")) + (" && RG_OFF(v_source) && RG_OFF(v_first) && v_source + v_count - 1 + (v_shift != 0) < FIC_VECTOR_LEN(v_words)"
                                         " && v_first + v_count - 1 < FIC_VECTOR_LEN(v_page)")
    t = fast(t, "orWords", words)
    t = fast(t, "copyWords", words)
    t = fast(t, "sumBlocks", up % ("v_b", "v_end") + " && v_end - 1 < FIC_VECTOR_LEN(v_blocks) && v_end < FIC_VECTOR_LEN(v_prefixes)")
    t = fast(t, "sumWords", up % ("v_i", "v_end") + " && v_end - 1 < FIC_VECTOR_LEN(v_words) && v_end < FIC_VECTOR_LEN(v_prefixes)")
    t = fast(t, "sumUnset", up % ("v_i", "v_end") + " && v_end - 1 < FIC_VECTOR_LEN(v_words)")
    t = fast(t, "compact", up % ("v_t", "v_length") + " && RG_OFF(v_first) && v_first + v_length - 1 < FIC_VECTOR_LEN(v_factors)", only=[])
    t = fast(t, "querySelected", up % ("v_j", "v_end") + " && v_end - 1 < FIC_VECTOR_LEN(v_selected)", only=["v_selected"])
    down = "RG_DOWN(v_i, v_low) && v_i < FIC_VECTOR_LEN(v_primes)"
    t = fast(t, "pairLoop", down)
    return fast(t, "aLoop", down)


def everywhere(t, names):
    for name in names:
        for cname in [c for _, c in functions(t, name)]:
            m = next(m for m, c in functions(t, name) if c == cname)
            t = t[:m.start()] + free(m[0]) + t[m.end():]
    return t


READS = ["wordAt", "prefixAt", "piAt", "factorAt", "primeAt"]
variants = {
    "cull": lambda t: cull(t, "gen"), "cull-flat": lambda t: cull(t, "flat"), "cull-ptr": lambda t: cull(t, "ptr"),
    "cull-fresh": lambda t: cull(t, "fresh"),
    "cull-order": lambda t: order(cull(t, "gen")), "steps-order": lambda t: steps(order(cull(t, "gen"))),
    "steps": lambda t: steps(cull(t, "gen")), "steps-ptr": lambda t: steps(cull(t, "ptr")),
    "standin": lambda t: everywhere(t, ["update"]), "reads": lambda t: everywhere(t, READS),
    "reads-steps": lambda t: steps(cull(everywhere(t, READS), "ptr")),
}
anchor = "#define FIC_VECTOR_IN_RANGE("
assert s0.count(anchor) == 1
for name, f in variants.items():
    print(name)
    text = f(s0.replace(anchor, HEAD + anchor))
    open("%s/%s.c" % (out, name), "w").write(text)
