#!/usr/bin/env python3
"""K4, known alternatives (Firmiana.Mono.KnownAlt): a loop over a function that is an `if` or `case` of a few known functions is
unswitched, so that every branch calls a known function.

Programs src/*.elm and src/*.fmn; expected outputs from Elm 0.19.3 (--golden; elm/NAME.elm instead of a program that uses Vector and
Iter: the same program over Array and List). Legs of every program: --rc with gcc and clang -O2 -Wall -Wextra -pedantic, gcc with
ASan/UBSan and -DFMN_STATS (0 live objects), gcc -DFMN_DROP_ALL (0 bad, 0 live), --no-rc, and --rc with FIRMIANA_NO_K4=1: the outputs
equal expected/NAME.out. The compile of the --rc leg runs with FIRMIANA_KNOWN_CHECK=1 (the scope and closedness checks of Known's input
and output) and must report at least MIN_SITES unswitched calls.

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--ref ELM0193] [--golden] [--only a,b]
"""
import argparse, os, re, subprocess, sys, tempfile
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
from run import CAP, RT, SAN, WARN, WS, Run, node, output, project      # noqa: E402

MIN_SITES = {"K4List": 22, "K4Vector": 7}


def source(name):
    for ext in (".fmn", ".elm"):
        f = os.path.join(HERE, "src", name + ext)
        if os.path.exists(f): return f
    raise FileNotFoundError(name)


def golden(a, t, env, tmp, name):
    d = os.path.join(tmp, "golden-" + name)
    src = os.path.join(HERE, "elm", name + ".elm")
    if not os.path.exists(src): src = source(name)
    project(d, [src])
    p = subprocess.run([a.ref, "make", "src/%s.elm" % name, "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: t.fail("golden %s: elm: %s" % (name, (p.stdout + p.stderr)[-1500:])); return
    r = node(d, "x.js", name, env)
    if r.returncode: t.fail("golden %s: node: %s" % (name, r.stderr[-600:])); return
    open(os.path.join(getattr(a, "golden_dir", None) or os.path.join(HERE, "expected"), name + ".out"), "w").write(output(r))
    t.good("golden %s written" % name)


def program(a, t, env, tmp, name):
    want = open(os.path.join(HERE, "expected", name + ".out")).read()
    path = source(name)
    d = os.path.join(tmp, name); project(d, [path]); src = "src/" + os.path.basename(path)
    built = set()
    on = dict(env, FIRMIANA_KNOWN_STATS="1", FIRMIANA_KNOWN_CHECK="1")
    for out, flags, e in [("rc.c", ["--rc"], on), ("norc.c", [], env), ("off.c", ["--rc"], dict(env, FIRMIANA_NO_K4="1"))]:
        p = subprocess.run([a.safe, a.elm, "make", src, "--output=" + out, *flags], cwd=d, env=e, capture_output=True, text=True)
        if p.returncode: t.fail("%s %s: compiler %s" % (name, out, (p.stdout + p.stderr)[-1500:])); continue
        built.add(out)
        if out == "rc.c":
            m = re.search(r"\(\"k4-sites\",(\d+)\)", p.stdout + p.stderr)
            n = int(m.group(1)) if m else 0
            if n >= MIN_SITES[name]: t.good("%s: k4-sites %d" % (name, n))
            else: t.fail("%s: k4-sites %d, want at least %d: %s" % (name, n, MIN_SITES[name], (p.stdout + p.stderr)[-600:]))
    legs = [("rc.c", "gcc", WARN), ("rc.c", "clang", WARN), ("rc.c", "gcc", WARN + SAN), ("rc.c", "gcc", WARN + ["-DFMN_DROP_ALL"]),
            ("norc.c", "gcc", WARN), ("off.c", "gcc", WARN)]
    for c, cc, flags in legs:
        if c not in built: continue
        kind = "san" if "-DFMN_STATS" in flags else "dropall" if "-DFMN_DROP_ALL" in flags else ""
        exe = os.path.join(d, "%s_%s%s" % (c[:-2], cc, "_" + kind if kind else ""))
        tag = "%s %s %s%s" % (name, c, cc, " " + kind if kind else "")
        b = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, c), "-o", exe, "-lm"], capture_output=True, text=True, env=env)
        if b.returncode or b.stderr: t.fail("%s: %s" % (tag, b.stderr[-600:])); continue
        r = subprocess.run(CAP + [exe], capture_output=True, text=True, env=env, cwd=d)
        got = output(r)
        if r.returncode: t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[-600:]))
        elif got != want:
            diff = [(x, y) for x, y in zip(got.splitlines(), want.splitlines()) if x != y]
            t.fail("%s: output differs (%d/%d lines): %s" % (tag, len(got.splitlines()), len(want.splitlines()), diff[:4]))
        elif kind == "san" and not any(l.startswith("FMN_STATS:") and " live 0 " in l for l in r.stderr.splitlines()):
            t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
        elif kind == "dropall" and not any(l.startswith("FMN_DROP_ALL:") and " 0 bad, 0 live " in l for l in r.stderr.splitlines()):
            t.fail("%s: the FMN_DROP_ALL check: %s" % (tag, r.stderr[-300:]))
        else: t.good(tag)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(WS, "bin", "elm0193"))
    ap.add_argument("--golden", action="store_true"); ap.add_argument("--only")
    a = ap.parse_args()
    a.elm, a.safe = os.path.abspath(a.elm), os.path.abspath(a.safe)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    only = a.only.split(",") if a.only else None
    t = Run()
    with tempfile.TemporaryDirectory(prefix="k4-") as tmp:
        for name in ["K4List", "K4Vector"]:
            if only and name not in only: continue
            if a.golden: golden(a, t, env, tmp, name)
            else: program(a, t, env, tmp, name)
    print("k4: %d ok, %d failures" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__":
    sys.exit(main())
