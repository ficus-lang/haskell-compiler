#!/usr/bin/env python3
"""Polymorphic values evaluated more than once, from x.mono files (section program).
A value = a clone without parameters: a top-level one (kind value) or a local one (name@line:col, lifted), or a repeated right-hand side
of a let pattern (destruct@line:col). Group: same definition and same owner clone."""
import re, sys, collections
CL = re.compile(r"^clone (c\d+)\s+def: (\S+)\s+key: \((.*?)\)(?:\s+outer: (.*?))?(?:\s+name: (\S+))?\s+kind: (\w+)\s+params: ?(.*?)\s+result: (.*?)(?:\s+lifted-from: (\S+))?\s*$")
FREE = {"Lit", "List", "Tuple", "Record", "Global", "Ctor", "Local", "Let", "Lambda", "Access"}
def parse(path):
    out, cur = [], None
    for l in open(path, encoding="utf-8", errors="replace"):
        if l.startswith("clone "):
            m = CL.match(l); cur = None
            if m and "init:" not in l: cur = dict(zip("id def_ key outer name kind params result lifted".split(), m.groups())); cur["body"] = []; out.append(cur)
        elif cur is not None and l.startswith("  "): cur["body"].append(l.rstrip("\n"))
        elif not l.startswith("  "): cur = None
    return out
def cls(body):
    t = "\n".join(body)
    if "Debug.log" in t: return "log"
    # calls that are not constructor applications or partial applications of zero work
    for a, b in zip(body, body[1:] + [""]):
        n = a.split()[0]
        if n == "Call" and not b.strip().startswith("Ctor"): return "work"
        if n in ("Case", "If", "Loop"): return "work"
    return "free"
def main(paths):
    tot = collections.Counter()
    for label, path in paths:
        cs = parse(path); c = collections.Counter(); ex = []
        text = open(path, encoding="utf-8", errors="replace").read(); bound = set(re.findall(r"Let _pv(\d+) ", text))
        g = collections.defaultdict(list)
        for d in cs:
            if d["params"].strip(): continue
            local = re.search(r"@\d+:\d+$", d["def_"])
            if "lambda@" in d["def_"] : continue
            if local and d["lifted"]: g[(("pattern" if "destruct@" in d["def_"] else "let"), d["def_"], d["lifted"])].append(d)
            elif d["kind"] == "value" and not d["lifted"]: g[("top", d["def_"], None)].append(d)
        for (k, n, o), ds in g.items():
            c[k + " values"] += 1
            more = len(ds) if k == "pattern" else len(ds) - 1
            late = k == "let" and [d for d in ds if d["id"][1:] not in bound]
            if late: c["let late"] += 1; ex.append("late:" + n)
            if more:
                w = cls(ds[0]["body"]); c[k + " >1 " + w] += 1; c["extra " + w] += more
                if w != "free": ex.append("%s:%s x%d %s" % (w, n, len(ds) + (k == "pattern"), "|".join(d["key"] for d in ds)))
        c["programs"] += 1; c["clones"] += len(cs); c["programs with repeat"] += any(" >1 " in k for k in c); c["programs with work/log repeat"] += any(k.endswith(("work", "log")) and ">1" in k for k in c)
        tot += c
        if len(paths) < 25 or ex: print(label, dict(c) if len(paths) < 25 else "", *ex[:int(__import__("os").environ.get("N", 12))], sep="\n    ")
    print("TOTAL", *sorted(tot.items()), sep="\n  ")
if __name__ == "__main__": main([tuple(a.split("=", 1)) if "=" in a else (a, a) for a in sys.argv[1:]])
