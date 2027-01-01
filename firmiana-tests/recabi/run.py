#!/usr/bin/env python3
"""PERF-recabi (Firmiana.Mono.RecAbi): a record or tuple accumulator of a known-function loop outside module Iter (List.foldl, Array.foldr,
Dict.foldl, Vector.foldl, a user's polymorphic loop) carried as a C struct, not a box per element.

Programs src/*.elm and src/*.fmn; expected outputs from Elm 0.19.3 (--golden; elm/NAME.elm instead of a program that uses Vector: the
same program over Array). Legs of every program: --rc with gcc and clang -O2 -Wall -Wextra -pedantic, gcc with ASan/UBSan and
-DFMN_STATS (0 live objects), gcc -DFMN_DROP_ALL (0 bad, 0 live), --no-rc, and --rc with FIRMIANA_NO_RECABI=1 (the boxed form): the
outputs equal expected/NAME.out.
Must unbox: the Known counters (FIRMIANA_KNOWN_STATS) show recabi-params; RecVector: built again with `size` doubled, the FMN_STATS
allocation count is the same (no allocation per element); RecFold: at least MIN_SAVED * size fewer allocations than with FIRMIANA_NO_RECABI=1.
FIX-FIELDS: also the records whose field names are not ASCII (fieldnames.py, programs Field*), with WebAssembly and JavaScript legs.

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--ref ELM0193] [--golden] [--only a,b] [--no-wasm]
"""
import argparse, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
sys.path.append(HERE)      # fieldnames.py, also when goldens.py loads this file
from run import CAP, RT, SAN, WARN, WS, Run, node, output, project      # noqa: E402
import fieldnames      # noqa: E402

PROGRAMS = ["RecFold", "RecVector"]
NO_GROWTH = ["RecVector"]      # the data is one vector: no allocation per element at all
MIN_SAVED = {"RecFold": 12}    # folds over the `size` elements whose box per element must be gone
SIZE = "\nsize =\n    1000\n"
ALLOCS = re.compile(r"FMN_STATS: allocs (\d+)")


def source(name):
    for ext in (".fmn", ".elm"):
        f = os.path.join(HERE, "src", name + ext)
        if os.path.exists(f): return f
    raise FileNotFoundError(name)


def golden(a, t, env, tmp, name):
    d = os.path.join(tmp, "golden-" + name)
    src = os.path.join(HERE, "elm", name + ".elm")
    if not os.path.exists(src): src = source(name)
    project(d, [])
    shutil.copy(src, os.path.join(d, "src", name + ".elm"))
    p = subprocess.run([a.ref, "make", "src/%s.elm" % name, "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: t.fail("golden %s: elm: %s" % (name, (p.stdout + p.stderr)[-1500:])); return
    r = node(d, "x.js", name, env)
    if r.returncode: t.fail("golden %s: node: %s" % (name, r.stderr[-600:])); return
    open(os.path.join(getattr(a, "golden_dir", None) or os.path.join(HERE, "expected"), name + ".out"), "w").write(output(r))
    t.good("golden %s written" % name)


def compile_(a, t, d, src, out, flags, env, tag):
    p = subprocess.run([a.safe, a.elm, "make", src, "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: t.fail("%s: compiler %s" % (tag, (p.stdout + p.stderr)[-1500:])); return None
    return p


def allocs(t, d, c, tag, env):
    exe = os.path.join(d, c[:-2] + "_stats")
    b = subprocess.run(["gcc", *WARN, "-DFMN_STATS", "-I", RT, os.path.join(d, c), "-o", exe, "-lm"], capture_output=True, text=True)
    if b.returncode: t.fail("%s: %s" % (tag, b.stderr[-600:])); return None
    r = subprocess.run(CAP + [exe], capture_output=True, text=True, env=env, cwd=d)
    m = ALLOCS.search(r.stderr)
    if r.returncode or not m: t.fail("%s: no FMN_STATS line (exit %d)" % (tag, r.returncode)); return None
    return int(m.group(1))


def program(a, t, env, tmp, name):
    want = open(os.path.join(HERE, "expected", name + ".out")).read()
    path = source(name)
    fname = os.path.basename(path)
    d = os.path.join(tmp, name); project(d, [path]); src = "src/" + fname
    off = dict(env, FIRMIANA_NO_RECABI="1")
    built = set()
    for out, flags, e in [("rc.c", ["--rc"], dict(env, FIRMIANA_KNOWN_STATS="1")), ("norc.c", [], env), ("off.c", ["--rc"], off)]:
        p = compile_(a, t, d, src, out, flags, e, "%s %s" % (name, out))
        if p is None: continue
        built.add(out)
        if out == "rc.c":
            m = re.search(r"\(\"recabi-params\",(\d+)\)", p.stdout + p.stderr)
            if m and int(m.group(1)) > 0: t.good("%s: recabi-params %s" % (name, m.group(1)))
            else: t.fail("%s: no recabi-params in FIRMIANA_KNOWN_STATS: %s" % (name, (p.stdout + p.stderr)[-400:]))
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
    if "rc.c" not in built: return
    n_on = allocs(t, d, "rc.c", name + " allocs", env)
    if name in NO_GROWTH:
        d2 = os.path.join(tmp, name + "-x2"); project(d2, [path])
        text = open(path).read()
        if SIZE not in text: t.fail("%s: no `size = 1000` to double" % name); return
        open(os.path.join(d2, "src", fname), "w").write(text.replace(SIZE, SIZE.replace("1000", "2000")))
        if compile_(a, t, d2, src, "rc.c", ["--rc"], env, name + " x2") is None: return
        n2 = allocs(t, d2, "rc.c", name + " x2 allocs", env)
        if n_on is not None and n2 is not None:
            if n_on == n2: t.good("%s: no allocation per element (%d at size and twice the size)" % (name, n_on))
            else: t.fail("%s: allocations grow with the size: %d, doubled %d" % (name, n_on, n2))
    if name in MIN_SAVED and "off.c" in built:
        n_off = allocs(t, d, "off.c", name + " off allocs", env)
        if n_on is not None and n_off is not None:
            need = MIN_SAVED[name] * 1000
            if n_off - n_on >= need: t.good("%s: %d allocations, %d with FIRMIANA_NO_RECABI=1" % (name, n_on, n_off))
            else: t.fail("%s: %d allocations, %d with FIRMIANA_NO_RECABI=1 (want %d fewer)" % (name, n_on, n_off, need))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(WS, "bin", "elm0193"))
    ap.add_argument("--golden", action="store_true"); ap.add_argument("--only"); ap.add_argument("--no-wasm", action="store_true")
    a = ap.parse_args()
    a.elm, a.safe = os.path.abspath(a.elm), os.path.abspath(a.safe)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    only = a.only.split(",") if a.only else None
    t = Run()
    with tempfile.TemporaryDirectory(prefix="recabi-") as tmp:
        for name in PROGRAMS:
            if only and name not in only: continue
            if a.golden: golden(a, t, env, tmp, name)
            else: program(a, t, env, tmp, name)
        for name in fieldnames.PROGRAMS:
            if only and name not in only: continue
            (fieldnames.golden if a.golden else fieldnames.program)(a, t, env, tmp, name)
    print("recabi: %d ok, %d failures" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__":
    sys.exit(main())
