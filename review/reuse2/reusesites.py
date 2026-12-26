import re, sys
def sites(path):
    text = open(path, encoding="utf-8", errors="replace").read()
    out = {}
    for m in re.finditer(r"\n/\* (c\d+) (\S+)\s+key: \(([^)]*)\)([^\n]*)\*/\n(.*?)(?=\n/\* c\d+ |\Z)", text, re.S):
        body = m.group(5)
        out[m.group(2) + " (" + m.group(3) + ")"] = (body.count("fmn_reuse("), body.count("fmn_alloc("), body.count("fmn_dup("), body.count("fmn_drop("), m.group(4).strip())
    return out
a, b = sites(sys.argv[1]), sites(sys.argv[2])
for k in sorted(set(a) | set(b)):
    if a.get(k) != b.get(k): print("%-58s %s -> %s" % (k[:58], a.get(k), b.get(k)))
