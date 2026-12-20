#!/usr/bin/env python3
"""pg_pkglist.py PG-PACKAGES.md [-o page/packages.json] -- PG-5b: the picker's package list from the planner's curated set.

Reads the tables of the plan (name, version; the section "Dependencies only" is not offered by the search) and each package's
elm.json (summary, dependencies), and writes format 1: {"format": 1, "packages": [what search shows], "releases": {name:
{version, deps}}}. Fails when a source is missing, a dependency is not listed or a listed version is outside a constraint."""
import argparse, json, os, re, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pg_pkgsrc

ROW = re.compile(r"^\| ([\w.-]+/[\w.-]+) \| (\d+\.\d+\.\d+) \|", re.M)


def rows(text):
    """[(name, version, offered)]"""
    chosen = text.split("## Left out")[0]
    main, _, deps = chosen.partition("## Dependencies only")
    return [(n, v, True) for n, v in ROW.findall(main)] + [(n, v, False) for n, v in ROW.findall(deps)]


def admits(constraint, version):
    lo, op1, _, op2, hi = constraint.split()
    t = lambda s: tuple(int(x) for x in s.split("."))
    v = t(version)
    return (t(lo) < v or (op1 == "<=" and t(lo) == v)) and (v < t(hi) or (op2 == "<=" and v == t(hi)))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("plan")
    ap.add_argument("-o", default=pg_pkgsrc.LIST)
    a = ap.parse_args()
    with open(a.plan) as f:
        listed = rows(f.read())
    have = {n: v for n, v, _ in listed}
    if len(have) != len(listed):
        raise SystemExit("pg_pkglist: a package is listed twice")
    packages, releases, bad = [], {}, []
    for name, version, offered in listed:
        src = pg_pkgsrc.find(name, version)
        if src is None:
            bad.append("%s %s: no sources" % (name, version))
            continue
        with open(os.path.join(src, "elm.json")) as f:
            outline = json.load(f)
        for dep, c in sorted(outline["dependencies"].items()):
            if dep not in have or not admits(c, have[dep]):
                bad.append("%s %s needs %s %s: %s" % (name, version, dep, c, have.get(dep, "not listed")))
        releases[name] = {"version": version, "deps": sorted(outline["dependencies"])}
        if offered:
            packages.append({"name": name, "version": version, "summary": outline["summary"]})
    if bad:
        raise SystemExit("pg_pkglist:\n  " + "\n  ".join(bad))
    line = lambda x: json.dumps(x, ensure_ascii=False)
    out = ['{', '  "format": 1,', '  "packages": [',
           ",\n".join("    " + line(p) for p in sorted(packages, key=lambda p: p["name"].lower())), '  ],', '  "releases": {',
           ",\n".join("    %s: %s" % (line(n), line(releases[n])) for n in sorted(releases, key=str.lower)), '  }', '}']
    with open(a.o, "w") as f:
        f.write("\n".join(out) + "\n")
    print("pg_pkglist: %d packages offered, %d releases -> %s" % (len(packages), len(releases), a.o))


if __name__ == "__main__":
    main()
