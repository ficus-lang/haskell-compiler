#!/usr/bin/env python3
"""pgsmall_count.py --bundle BUNDLE --work DIR NAME=FMN.WASM... -- PG-SMALL: instructions of one compile by the page's WASM
compiler under node (firmiana-tests/pg/pkgs/wasm_make.mjs: the page's prebuilt home and package store).

The programs are the page's starter project (BUNDLE/app.tar) and elm-geometry's test program of pgpkgs (programs.json). Every
module gets the same BUNDLE, so the inputs are the same. `perf stat -e instructions:u` of the whole node process (node's start,
reading the bundle, V8's own compiling of the module, the compile), node --single-threaded, the median of 3; "none" is the same
run without a program. Prints a table, the exit codes, and whether the modules wrote the same main.js."""
import argparse, json, os, statistics, subprocess, sys, tarfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(ROOT, "firmiana-tools", "pg"))
sys.path.insert(0, os.path.join(HERE, "pkgs"))
import pg_pkgsrc
import run as pkgs

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]


def cases(bundle):
    with tarfile.open(os.path.join(bundle, "app.tar")) as t:
        files = {m.name.lstrip("./"): t.extractfile(m).read().decode() for m in t.getmembers() if m.isfile()}
    starter = {"id": "starter", "elmjson": files["elm.json"], "main": files["src/Main.elm"]}
    name = "ianmackenzie/elm-geometry"
    module, value = json.load(open(os.path.join(HERE, "pkgs", "programs.json")))[name]
    elmjson = json.dumps(pg_pkgsrc.application(pg_pkgsrc.releases(), {name, "elm/html"}), indent=4) + "\n"
    return {"none": [], "starter": [starter], "geometry": [{"id": "geometry", "elmjson": elmjson, "main": pkgs.program(name, module, value)}]}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bundle", required=True); ap.add_argument("--work", required=True)
    ap.add_argument("modules", nargs="+", metavar="NAME=FMN.WASM")
    a = ap.parse_args()
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    todo, outputs, bad = cases(a.bundle), {}, []
    print("%-12s %16s %16s %16s" % ("module", "none", "starter", "geometry"))
    for spec in a.modules:
        name, wasm = spec.split("=", 1)
        row = []
        for program, cs in todo.items():
            where = os.path.join(work, "%s-%s" % (name, program)); os.makedirs(where, exist_ok=True)
            with open(os.path.join(where, "cases.json"), "w") as f:
                json.dump(cs, f)
            counts = []
            for _ in range(3):
                stat = os.path.join(where, "perf.csv")
                p = subprocess.run(CAP + ["timeout", "600", "perf", "stat", "-x,", "-e", "instructions:u", "-o", stat, "--",
                                          "node", "--single-threaded", os.path.join(HERE, "pkgs", "wasm_make.mjs"), "--wasm", wasm,
                                          "--bundle", a.bundle, "--cases", os.path.join(where, "cases.json"), "--out", where],
                                   capture_output=True, text=True, errors="replace")
                said = [json.loads(l) for l in p.stdout.splitlines() if l.startswith("{")]
                if p.returncode != 0 or len(said) != len(cs) or any(r["exit"] != 0 for r in said):
                    bad.append("%s %s: node exit %d: %s" % (name, program, p.returncode, (p.stdout + p.stderr)[-600:]))
                    break
                counts += [int(l.split(",")[0]) for l in open(stat) if "instructions" in l]
            row.append("{:,}".format(int(statistics.median(counts))) if len(counts) == 3 else "failed")
            js = os.path.join(where, program + ".js")
            if cs and os.path.isfile(js):
                outputs.setdefault(program, {})[name] = open(js, "rb").read()
        print("%-12s %16s %16s %16s" % (name, *row))
    for program, by in outputs.items():
        print("main.js of %s: %s (%s)" % (program, "the same" if len(set(by.values())) == 1 and len(by) == len(a.modules) else "DIFFERENT",
                                         ", ".join("%s %d bytes" % (n, len(b)) for n, b in by.items())))
    for line in bad:
        print("FAIL " + line)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
