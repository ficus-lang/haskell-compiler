import re, sys
# every volatile pattern load: is the variable named again before the next declaration of the same name (or the end of the function)?
tot = unused = 0; kinds = {}
for path in sys.argv[1:]:
    text = open(path, encoding="utf-8", errors="replace").read()
    funcs = re.split(r"\n(?=static [^\n;]*\) \{\n)", text)
    for f in funcs:
        for m in re.finditer(r"^\s*(\w+) (v_\w+) = \(\*\((\w+) volatile \*\)&([^;]*)\);\n\s*\(void\)\2;\n", f, re.M):
            tot += 1; kinds[m.group(1)] = kinds.get(m.group(1), 0) + 1
            rest = f[m.end():]
            nxt = re.search(r"^\s*\w+ " + re.escape(m.group(2)) + r" = ", rest, re.M)
            if nxt: rest = rest[:nxt.start()]
            if not re.search(r"\b" + re.escape(m.group(2)) + r"\b", rest):
                unused += 1
                if unused <= 8: print("UNUSED %s: %s in %s" % (path.split("/")[-1], m.group(2), f.split("\n")[0][:80]))
    odd = [l for l in text.splitlines() if " volatile *)&" in l and not re.match(r"^\s*\w+ v_\w+ = \(\*\(\w+ volatile \*\)&.*\);$", l)]
    if odd: print("ODD volatile line in %s: %s" % (path, odd[0][:160]))
print("volatile loads %d (%s), never named again: %d" % (tot, kinds, unused))
