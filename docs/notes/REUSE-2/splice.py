import sys, re
# splice.py base.c inc out.c : replace setBlack .. ins of the generated C by the hand edit; the compiler's balance1/2 go where @@BASE_BALANCE@@ is
base, inc, out = sys.argv[1:4]
L = open(base).read().split("\n")
def at(pat):
    ix = [i for i, l in enumerate(L) if re.match(pat, l)]
    assert len(ix) == 1, (pat, ix); return ix[0]
sb = at(r"/\* c\d+ author/project:RbTree\.setBlack "); b1 = at(r"/\* c\d+ author/project:RbTree\.balance1 ")
ins = at(r"/\* c\d+ author/project:RbTree\.ins "); end = at(r"/\* c\d+ author/project:RbTree\.insert ")
text = open(inc).read()
names = {}
for key, i in (("setBlack", sb), ("balance1", b1), ("ins", ins)):
    names[key] = re.match(r"static fic_ref (f\d+)_", L[i + 1]).group(1)
b2 = at(r"/\* c\d+ author/project:RbTree\.balance2 "); names["balance2"] = re.match(r"static fic_ref (f\d+)_", L[b2 + 1]).group(1)
isred = [re.match(r"static uint8_t (f\d+)_isRed", l).group(1) for l in L if re.match(r"static uint8_t f\d+_isRed\(fic_ref v_t\) \{", l)][0]
for a, b in (("f55_setBlack", names["setBlack"] + "_setBlack"), ("f62_balance1", names["balance1"] + "_balance1"), ("f63_balance2", names["balance2"] + "_balance2"), ("f56_ins", names["ins"] + "_ins"), ("f54_isRed", isred + "_isRed")):
    text = text.replace(a, b)
text = text.replace("@@BASE_BALANCE@@", "\n".join(L[b1:ins]))
open(out, "w").write("\n".join(L[:sb] + [text] + L[end:]))
