#!/usr/bin/env python3
"""gen_programs.py -- PG-5b: programs.json, the one small program of each curated package: {name: [module, value]}. The
value is the first function (else the first value) of the first exposed module that has one, from the package's docs.json,
or from the source's type annotations when there is no docs.json. run.py makes the program from it."""
import json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(HERE))), "firmiana-tools", "pg"))
import pg_pkgsrc


def exposed(outline):
    m = outline["exposed-modules"]
    return [x for part in m.values() for x in part] if isinstance(m, dict) else m


def values(src, module):
    """[(name, type)] of the module's exposed values"""
    docs = os.path.join(src, "docs.json")
    if os.path.isfile(docs):
        with open(docs) as f:
            for d in json.load(f):
                if d["name"] == module:
                    return [(v["name"], v["type"]) for v in d["values"]]
    with open(os.path.join(src, "src", *module.split(".")) + ".elm") as f:
        text = f.read()
    head = re.match(r"(?s)\s*(?:port |effect )?module\s+\S+(?:\s+where\s*\{[^}]*\})?\s+exposing\s*\((.*?)\)\s*\n(?=\s*(?:\{-|--|import|\n|\w))", text)
    listed = None if not head or head.group(1).strip() == ".." else set(re.findall(r"(?<![\w.])([a-z]\w*)", head.group(1)))
    return [(n, t) for n, t in re.findall(r"^([a-z]\w*)\s*:(.*)$", text, re.M) if listed is None or n in listed]


def pick(src, modules):
    rest = None
    for module in modules:
        found = [(n, t) for n, t in values(src, module) if re.match(r"[a-z]", n)]
        for n, t in found:
            if "->" in t:
                return [module, n]
        if found and rest is None:
            rest = [module, found[0][0]]
    return rest


def main():
    rel = pg_pkgsrc.releases()
    out, none = {}, []
    for name in sorted(rel, key=str.lower):
        src = pg_pkgsrc.find(name, rel[name]["version"])
        with open(os.path.join(src, "elm.json")) as f:
            got = pick(src, exposed(json.load(f)))
        if got:
            out[name] = got
        else:
            none.append(name)
    with open(os.path.join(HERE, "programs.json"), "w") as f:
        f.write("{\n" + ",\n".join("  %s: %s" % (json.dumps(n), json.dumps(v)) for n, v in out.items()) + "\n}\n")
    print("gen_programs: %d programs, no value in: %s" % (len(out), ", ".join(none) or "-"))


if __name__ == "__main__":
    main()
