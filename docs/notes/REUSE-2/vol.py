import sys, re
# vol.py in.c out.c : every pattern load of an 8-byte field of a heap object becomes a volatile read (what CGen would emit); prints the count
pat = re.compile(r"^(\s+)(fic_ref|int64_t|uint64_t|double) (v_\w+) = (\(\(fic_o_\w+ \*\)\(.+\)\)->[rs]\d+);$")
n = 0; out = []
for l in open(sys.argv[1]).read().split("\n"):
    m = pat.match(l)
    if m:
        n += 1; l = "%s%s %s = *(%s volatile *)&%s;" % (m.group(1), m.group(2), m.group(3), m.group(2), m.group(4))
    out.append(l)
open(sys.argv[2], "w").write("\n".join(out)); print(sys.argv[1], "volatile loads:", n)
