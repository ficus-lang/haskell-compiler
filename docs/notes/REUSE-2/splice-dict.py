import sys, re
# splice-dict.py base.c inc out.c : the compiler's Dict functions are renamed orig_*, the hand edit takes their names
base, inc, out = sys.argv[1:4]
L = open(base).read().split("\n")
repl = ["balance", "insertHelp", "insert", "moveRedLeft", "moveRedRight", "removeHelpPrepEQGT", "removeHelpEQGT", "removeHelp", "remove"]
keep = ["getMin", "removeMin"]
defs, first = [], None
for name in repl + keep:
    ix = [i for i, l in enumerate(L) if re.match(r"/\* c\d+ elm/core:Dict\.%s " % name, l)]
    if not ix: continue
    assert len(ix) == 1, name
    i = ix[0]; m = re.match(r"static fic_ref (f\d+_%s)\(" % name, L[i + 1]); assert m, L[i + 1]
    defs.append("#define F_%s %s" % (name, m.group(1)))
    if name in repl:
        L[i + 1] = L[i + 1].replace("static fic_ref " + m.group(1), "static FIC_UNUSED fic_ref orig_" + name)
        first = i if first is None else min(first, i)
    if name == "removeHelp": defs.append("#define HAVE_REMOVE 1")
open(out, "w").write("\n".join(L[:first] + defs + [open(inc).read()] + L[first:]))
