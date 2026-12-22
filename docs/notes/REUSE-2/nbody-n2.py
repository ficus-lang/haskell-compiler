import sys, re
# nbody-n2.py in.c out.c : a record read from a vector is loaded field by field with 8-byte volatile reads (no 16-byte chunks)
pat = re.compile(r"^(\s+)fic_s_ddddddd (vg\d+) = (FIC_VECTOR_GET\(.+\));$")
n = 0; out = []
for l in open(sys.argv[1]).read().split("\n"):
    m = pat.match(l)
    if m:
        n += 1; ind, v, e = m.groups()
        l = "%sfic_s_ddddddd %s; { fic_s_ddddddd *p_ = &%s; %s }" % (ind, v, e, " ".join("%s.f%d = *(double volatile *)&p_->f%d;" % (v, i, i) for i in range(7)))
    out.append(l)
open(sys.argv[2], "w").write("\n".join(out)); print("field-wise loads:", n)
