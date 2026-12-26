#!/usr/bin/env python3
"""run.py --elm FIRMIANA --self FIRMIANA-E1 --wasm FIRMIANA.WASM --bundle BUNDLE --work DIR [--only a/b,c/d] [--stack BYTES] [--report FILE]

PG-5b acceptance: for every curated package (firmiana-tools/pg/page/packages.json) one small program that imports it and uses one
function (programs.json), built three ways: by the native Haskell fmn, by the native self-hosted compiler (both offline, with
an ELM_HOME of the packages' sources), and by the self-hosted compiler as WASM under node with the page's bundles (BUNDLE,
pg_pkgs.py, made by the same WASM; wasm_make.mjs). A package passes when the three exit 0 and write the same main.js.
Prints one line per package and `pgpkgs: N packages, N same, F failed`; --report writes the failures (and the summary) too.
Exit 1 when a package failed."""
import argparse, concurrent.futures, json, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
sys.path.insert(0, os.path.join(ROOT, "firmiana-tools", "pg"))
import pg_pkgsrc

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]


def program(name, module, value):
    # elm/html is direct in every case: the program's main is a text
    return "module Main exposing (main)\n\nimport Html\nimport %s\n\n\nmain =\n    always (Html.text \"%s\") %s.%s\n" % (module, name, module, value)


def native(exe, cases, work):
    """{id: (ok, js bytes or what it said)}: one ELM_HOME for all the cases (a package is built once)"""
    home = pg_pkgsrc.make_home(os.path.join(work, "home"), pg_pkgsrc.releases())
    env = dict(os.environ, ELM_HOME=home)
    env.pop("FIRMIANA_HOME", None)
    out = {}
    for c in cases:
        proj = os.path.join(work, c["id"])
        shutil.rmtree(proj, ignore_errors=True)
        os.makedirs(os.path.join(proj, "src"))
        for path, text in (("elm.json", c["elmjson"]), ("src/Main.elm", c["main"])):
            with open(os.path.join(proj, path), "w") as f:
                f.write(text)
        p = subprocess.run(CAP + ["timeout", "600", "unshare", "-rn", exe, "make", "src/Main.elm", "--output=main.js"], cwd=proj, env=env,
                           capture_output=True, text=True, errors="replace")
        js = os.path.join(proj, "main.js")
        if p.returncode == 0 and os.path.exists(js):
            with open(js, "rb") as f:
                out[c["id"]] = (True, f.read())
        else:
            out[c["id"]] = (False, "exit %d: %s" % (p.returncode, (p.stdout + p.stderr)[-600:]))
    return out


def wasm(path, bundle, cases, work, stack):
    os.makedirs(work, exist_ok=True)
    with open(os.path.join(work, "cases.json"), "w") as f:
        json.dump(cases, f)
    p = subprocess.run(CAP + ["timeout", "3600", "sh", "-c", "ulimit -s 65536; exec node --stack-size=60000 \"$@\"", "sh",
                              os.path.join(HERE, "wasm_make.mjs"), "--wasm", path, "--bundle", bundle, "--cases",
                              os.path.join(work, "cases.json"), "--out", os.path.join(work, "js"), "--stack", str(stack)],
                       capture_output=True, text=True, errors="replace")
    said = {r["id"]: r for r in (json.loads(l) for l in p.stdout.splitlines() if l.startswith("{"))}
    out, deepest = {}, 0
    for c in cases:
        r = said.get(c["id"])
        if r and r["exit"] == 0:
            deepest = max(deepest, r["stack"] or 0)
            with open(os.path.join(work, "js", c["id"] + ".js"), "rb") as f:
                out[c["id"]] = (True, f.read())
        else:
            out[c["id"]] = (False, "exit %s: %s" % (r["exit"], r["said"][-600:]) if r else "node exit %d: %s" % (p.returncode, p.stderr[-600:]))
    return out, deepest


def main():
    ap = argparse.ArgumentParser()
    for name in ("elm", "self", "wasm", "bundle", "work"):
        ap.add_argument("--" + name, required=True)
    ap.add_argument("--only")
    ap.add_argument("--stack", type=int, default=4194304)
    ap.add_argument("--report")
    a = ap.parse_args()
    work = os.path.abspath(a.work)
    os.makedirs(work, exist_ok=True)
    rel = pg_pkgsrc.releases()
    with open(os.path.join(HERE, "programs.json")) as f:
        programs = json.load(f)
    names = a.only.split(",") if a.only else sorted(rel, key=str.lower)
    cases, missing = [], []
    for n in names:
        if n not in programs:
            missing.append(n)
            continue
        module, value = programs[n]
        elmjson = json.dumps(pg_pkgsrc.application(rel, {n, "elm/html"}), indent=4) + "\n"
        cases.append({"id": n.replace("/", "--"), "name": n, "elmjson": elmjson, "main": program(n, module, value)})

    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        hs = pool.submit(native, os.path.abspath(a.elm), cases, os.path.join(work, "elm"))
        se = pool.submit(native, os.path.abspath(a.self), cases, os.path.join(work, "self"))
        runs = {"haskell": hs.result(), "self": se.result()}
    runs["wasm"], deepest = wasm(os.path.abspath(a.wasm), os.path.abspath(a.bundle), cases, os.path.join(work, "wasm"), a.stack)

    failures = ["%s: no program" % n for n in missing]
    for c in cases:
        got = {k: v[c["id"]] for k, v in runs.items()}
        bad = ["%s %s" % (k, v[1].strip()) for k, v in got.items() if not v[0]]
        if bad:
            why = "; ".join(bad)
        elif len({v[1] for v in got.values()}) != 1:
            why = "main.js differs: " + ", ".join("%s %d bytes" % (k, len(v[1])) for k, v in got.items())
        else:
            print("ok   %s: main.js %d bytes" % (c["name"], len(got["wasm"][1])))
            continue
        print("FAIL %s: %s" % (c["name"], why))
        failures.append("%s %s: %s" % (c["name"], rel[c["name"]]["version"], " ".join(why.split())[:500]))
    total = "pgpkgs: %d packages, %d same, %d failed; deepest WASM stack %d" % (len(names), len(names) - len(failures), len(failures), deepest)
    print(total)
    if a.report:
        os.makedirs(os.path.dirname(os.path.abspath(a.report)), exist_ok=True)
        with open(a.report, "w") as f:
            f.write("\n".join([total] + failures) + "\n")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
