#!/usr/bin/env python3
"""COMPAT-fix1: native failures of the COMPAT-eco suite (docs/compat-eco/FOLLOWUP.md), each compared with Elm 0.19.3.

N1  a destructuring let whose names are used at two instances of a `number` (or comparable, appendable, plain, row) variable:
    Elm generalizes them; Ficus binds the pattern once per instance (Spec.DestructPoly, Spec.Expr specDestructPoly; more in
    ficus-tests/destruct). N1Function, N1InTuple, N1Lambda are the suite's A99 tests; N1Mixed: a tuple, a record field, a
    captured use in a lambda, `(<)` at Int/String/Float, `(++)` at String/List.
G3  the same for plain and row variables at one instance: `( getter, setter ) = case .. of .. -> ( .a, .. )` (a segfault:
    the accessor took a record of references); G3TwoRecords at two record types.
C4  the initialisation order of a cycle of values through functions (Spec.Keys eagerRefs: a top level function only made
    into a closure is no dependency): C4DecoderCycle (the suite's, two values), C4ThreeValues (three values).
M5  only a root module's `main` is the program (Spec.Main.specialize): M5RootMain, M5ImportedMain.

Each case is cases/<Name>/*.elm with Main.elm the root and `main = text "done"` after Debug.log lines. Golden
expected/<Name>.out (--golden): Elm 0.19.3's JavaScript loaded by node (a top level `main` is evaluated when the module is
loaded, so its logs need no DOM), then the line `done` that Ficus's static view prints. Legs: --rc and --no-rc, gcc and
clang (-O2 -Wall -Wextra -pedantic, no warning with --rc; gcc with -Wno-stringop-overread, see program()), gcc ASan/UBSan
--rc with 0 live objects.

usage: run.py --elm BIN --elm-home DIR [--ref ELM0193] [--golden] [--only a,b]
"""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
from run import CAP, RT, SAN, WARN, WS, Run      # noqa: E402

NOISE = ("FIC_STATS", "FIC_DROP_ALL", "Compiled in DEV mode")
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/bytes": "1.0.8", "elm/core": "1.0.5", "elm/html": "1.0.1"},
                             "indirect": {"elm/json": "1.1.4", "elm/virtual-dom": "1.0.5"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
NAMES = sorted(os.listdir(os.path.join(HERE, "cases")))


def project(d, name):
    os.makedirs(os.path.join(d, "src"), exist_ok=True)
    with open(os.path.join(d, "elm.json"), "w") as f: json.dump(ELM_JSON, f, indent=4)
    for f in os.listdir(os.path.join(HERE, "cases", name)):
        shutil.copy(os.path.join(HERE, "cases", name, f), os.path.join(d, "src", f))


def clean(text):
    return "".join(l for l in text.splitlines(True) if not l.startswith(NOISE))


def golden(a, t, env, tmp, name):
    d = os.path.join(tmp, "golden-" + name)
    project(d, name)
    p = subprocess.run([a.ref, "make", "src/Main.elm", "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: t.fail("golden %s: elm: %s" % (name, (p.stdout + p.stderr)[-1500:])); return
    r = subprocess.run(CAP + ["node", "-e", "require('./x.js')"], cwd=d, env=env, capture_output=True, text=True)
    if r.returncode: t.fail("golden %s: node: %s" % (name, r.stderr[-600:])); return
    open(os.path.join(HERE, "expected", name + ".out"), "w").write(clean(r.stdout) + "done\n")
    t.good("golden %s written" % name)


def check(t, tag, r, want, san=False):
    got = clean(r.stdout)
    if r.returncode: t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[-600:]))
    elif got != want: t.fail("%s: output differs:\n--- got\n%s--- want\n%s" % (tag, got, want))
    elif san and not any(l.startswith("FIC_STATS:") and " live 0 " in l for l in r.stderr.splitlines()):
        t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
    else: t.good(tag)


def program(a, t, env, tmp, name):
    want = open(os.path.join(HERE, "expected", name + ".out")).read()
    d = os.path.join(tmp, name)
    project(d, name)
    for mode in ("--rc", "--no-rc"):
        c = os.path.join(d, name + mode + ".c")
        p = subprocess.run(CAP + [a.elm, "make", "src/Main.elm", "--output=" + c, mode], cwd=d, env=env, capture_output=True, text=True)
        if p.returncode: t.fail("%s %s: compiler: %s" % (name, mode, (p.stdout + p.stderr)[-1500:])); continue
        legs = [("gcc", ""), ("clang", "")] + ([("gcc", "san")] if mode == "--rc" else [])
        for cc, kind in legs:
            tag = "%s %s %s%s" % (name, mode, cc, " " + kind if kind else "")
            exe = c[:-2] + "-" + cc + kind
            # gcc 16 -O2 warns -Wstringop-overread in the runtime's fic_ap1_own (the PAP branch, dead for a static closure that
            # inlining makes visible); also with elmficINTEG12 on a program without a destructuring let: not this branch's
            flags = WARN + (SAN if kind else []) + (["-Wno-stringop-overread"] if cc == "gcc" else [])
            b = subprocess.run(CAP + [cc, *flags, "-I", RT, c, "-o", exe, "-lm"], capture_output=True, text=True)
            # --no-rc: the scheduler runtime warns of unused variables (its drop macros are empty), as in compat1
            if b.returncode or (b.stderr and mode == "--rc"): t.fail("%s: %s" % (tag, b.stderr[-600:])); continue
            check(t, tag, subprocess.run(CAP + [exe], capture_output=True, text=True, cwd=d), want, kind == "san")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(WS, "bin", "elm0193"))
    ap.add_argument("--golden", action="store_true"); ap.add_argument("--only")
    a = ap.parse_args()
    a.elm, a.ref = os.path.abspath(a.elm), os.path.abspath(a.ref)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    env.pop("FICUS_HOME", None)
    names = a.only.split(",") if a.only else NAMES
    t = Run()
    with tempfile.TemporaryDirectory(prefix="compatfix1-", dir=os.environ.get("TMPDIR")) as tmp:
        for name in names:
            if a.golden: golden(a, t, env, tmp, name)
            else: program(a, t, env, tmp, name)
    print("compatfix1: %d ok, %d failures" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__":
    sys.exit(main())
