#!/usr/bin/env python3
"""VEC-LOOP step 1: hand edit of the Cull8 loops in countsplit.c (guarded fast loops before the generated ones).
usage: hand.py IN.c OUT.c [kinds: turns,stride,counted,cstride]"""
import re, sys
src, dst = sys.argv[1], sys.argv[2]
kinds = set((sys.argv[3] if len(sys.argv) > 3 else "turns,stride,counted,cstride,compact").split(","))
s = open(src).read()
P62, E56 = "(INT64_C(1) << 62)", "(INT64_C(1) << 56)"
BASE = "v_p > 0 && v_p <= %s && v_to <= %s" % (P62, E56)
def LEN(v): return "FIC_VECTOR_LEN(%s)" % v
def D8(v): return "((uint8_t *)(void *)FIC_VECTOR(%s)->data)" % v
def D16(v): return "((uint16_t *)(void *)FIC_VECTOR(%s)->data)" % v
MASKS = [1 << k for k in range(8)]
STEP = re.search(r"int64_t v__pv\d+ = (f\d+_step)\(v_factors", s).group(1)
def fast(name, args):
    if name == "stride" and "stride" in kinds:
        return ("  if (v_c >= 0 && %s && v_to <= %s) {\n    uint8_t *vl_d = %s; uint8_t vl_m = (uint8_t)v_m;\n"
                "    while (v_c < v_to) { vl_d[v_c] |= vl_m; v_c += v_p; }\n  }\n") % (BASE, LEN("v_bytes"), D8("v_bytes"))
    if name == "turns" and "turns" in kinds:
        cs = ["v_c%d" % k for k in range(8)]
        g = " && ".join("%s >= 0 && %s <= v_hi" % (c, c) for c in cs)
        body = " ".join("vl_d[%s] |= %d;" % (c, m) for c, m in zip(cs, MASKS))
        adv = " ".join("%s += v_p;" % c for c in cs)
        return ("  if (%s && v_to <= %s && %s) {\n    uint8_t *vl_d = %s;\n"
                "    while (v_hi < v_to) { %s %s v_hi += v_p; }\n  }\n") % (BASE, LEN("v_bytes"), g, D8("v_bytes"), body, adv)
    if name in ("countedLo", "countedHi") and "counted" in kinds:
        ks = range(4) if name == "countedLo" else range(4, 8)
        cs = ["v_c%d" % k for k in ks]
        g = " && ".join("%s >= 0 && %s <= v_hi" % (c, c) for c in cs)
        body = " ".join("{ uint8_t o = vl_d[%s]; int64_t e = (o & %d) == 0; vl_d[%s] = (uint8_t)(o | %d); vl_k[%s >> 6] = (uint16_t)(vl_k[%s >> 6] - e); v_removed += e; }"
                        % (c, MASKS[k], c, MASKS[k], c, c) for c, k in zip(cs, ks))
        adv = " ".join("%s += v_p;" % c for c in cs)
        return ("  if (%s && v_to >= 1 && v_to <= %s && ((v_to - 1) >> 6) < %s && %s) {\n    uint8_t *vl_d = %s; uint16_t *vl_k = %s;\n"
                "    while (v_hi < v_to) { %s %s v_hi += v_p; }\n  }\n") % (BASE, LEN("v_bytes"), LEN("v_blocks"), g, D8("v_bytes"), D16("v_blocks"), body, adv)
    if name == "countedStride" and "cstride" in kinds:
        return ("  if (v_c >= 0 && %s && v_to >= 1 && v_to <= %s && ((v_to - 1) >> 6) < %s) {\n    uint8_t *vl_d = %s; uint16_t *vl_k = %s; uint8_t vl_m = (uint8_t)v_m;\n"
                "    while (v_c < v_to) { uint8_t o = vl_d[v_c]; int64_t e = (o & vl_m) == 0; vl_d[v_c] = (uint8_t)(o | vl_m); vl_k[v_c >> 6] = (uint16_t)(vl_k[v_c >> 6] - e); v_removed += e; v_c += v_p; }\n  }\n") % (BASE, LEN("v_bytes"), LEN("v_blocks"), D8("v_bytes"), D16("v_blocks"))
    if name == "compact" and "compact" in kinds:
        # found grows by 0 or 1 a turn: found + (length - t) <= len(selected) bounds every store
        return ("  if (v_t >= 0 && v_found >= 0 && v_length <= (INT64_C(1) << 40) && v_t <= v_length && v_found <= (INT64_C(1) << 40)"
                " && v_found + (v_length - v_t) <= %s) {\n    int64_t *vl_s = (int64_t *)(void *)FIC_VECTOR(v_selected)->data;\n"
                "    while (v_t < v_length) { int64_t vl_i = v_first + v_t; vl_s[v_found] = vl_i; v_found += %s(v_factors, vl_i, v_prime); v_t += 1; }\n  }\n") % (LEN("v_selected"), STEP)
    return None
out, n, i = [], 0, 0
lines = s.split("\n")
pend = None
for l in lines:
    m = re.match(r"^static [a-z_]+ f\d+_(turns|stride|countedLo|countedHi|countedStride|compact)\((.*)\) \{$", l)
    if m: pend = m.group(1)
    if pend and l == "  for (;;) {":
        t = fast(pend, None)
        if t: out.append(t.rstrip("\n")); n += 1
        pend = None
    out.append(l)
open(dst, "w").write("\n".join(out))
print("hand.py: %d loops edited (%s)" % (n, ",".join(sorted(kinds))))
