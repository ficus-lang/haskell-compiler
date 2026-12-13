#!/usr/bin/env python3
"""erase.py SRC Module.Type ... : PERF-cps experiment. In the .fic files below SRC, the types with one constructor of one argument that are
named become aliases of the argument: what the compiler would do if it erased them. The text is edited by hand rules that fit the output of t5."""
import os, re, sys

src = sys.argv[1]
want = {}
for w in sys.argv[2:]:
    m, t = w.rsplit(".", 1); want.setdefault(m, []).append(t)
files = {os.path.relpath(os.path.join(b, f), src)[:-4].replace("/", "."): os.path.join(b, f) for b, _, fs in os.walk(src) for f in fs if f.endswith(".fic")}
ctor = {}                                           # (module, type) -> constructor
text = {m: open(p, encoding="utf-8").read() for m, p in files.items()}

for m, ts in want.items():
    for t in ts:
        r = re.compile(r"^type (%s(?: \w+)*)\n    = (\w+)" % t, re.M)
        f = r.search(text[m])
        if not f: sys.exit("no type %s in %s" % (t, m))
        ctor[m, t] = f.group(2)
        text[m] = text[m][:f.start()] + "type alias %s =\n   " % f.group(1) + text[m][f.end():]


def code_lines(s):
    """(line, is it part of a type)"""
    indent = None; header = True; out = []
    for l in s.split("\n"):
        i = len(l) - len(l.lstrip())
        if l.startswith(("type ", "module ", "import ")): indent = 0; out.append((l, True)); header = True; continue
        if indent is not None and (not l.strip() or i > indent or (header and l.strip()[:1] in "(,)=|")): out.append((l, True)); continue
        a = re.match(r"( *)(?:[{,] )?[\w']+ :(\s|$)", l)
        if a and "=" not in l: indent = len(a.group(1)); header = False; out.append((l, True)); continue
        indent = None; out.append((l, False))
    return out


for m in text:
    s = text[m]
    rules = []
    for (dm, t), c in ctor.items():
        quals = []
        if m == dm: quals.append("")
        for i in re.finditer(r"^import %s(?: as ([\w.]+))?(?: exposing \((.*)\))?$" % re.escape(dm), s, re.M):
            quals.append((i.group(1) or dm) + ".")
            if i.group(2) and t + "(..)" in i.group(2): quals.append("")
        if not quals: continue
        rules += [(q, c) for q in quals]
        s = re.sub(r"^(import %s\b.*\b%s)\(\.\.\)" % (re.escape(dm), t), r"\1", s, flags=re.M)
        if m == dm: s = re.sub(r"(\b%s)\(\.\.\)" % t, r"\1", s, count=1)
    if rules:
        out = []
        for l, is_type in code_lines(s):
            if not is_type and not l.lstrip().startswith("--"):
                for q, c in rules:
                    at = r"(?<![\w.\"])" + re.escape(q + c) + r"(?![\w.(])"
                    l = re.sub(at + r" <\|\s*", "", l)
                    l = re.sub(at + r" (?=[\w({\"\[\\])(?!in\b|of\b|then\b|else\b)", "", l)
                    l = re.sub(at, "identity", l)
            out.append(l)
        s = "\n".join(out)
    if s != open(files[m], encoding="utf-8").read(): open(files[m], "w", encoding="utf-8").write(s)
