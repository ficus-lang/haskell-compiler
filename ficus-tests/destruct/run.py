#!/usr/bin/env python3
"""DESTRUCT-poly: destructuring lets whose names are polymorphic (Ficus.Mono.Spec.DestructPoly, docs/DESTRUCT-POLY-NOTE.md), against Elm 0.19.3.

cases/R*.elm: the programs of ficus-planning/reviews/R2c-soundness.md for its findings 1 to 3 (and the neighbours that already worked):
a name that a let pattern binds and that is used in a local function, on the right hand side of another destructuring let, or at two
types with a local function on its right hand side. Before DESTRUCT-poly many gave wrong output, a segfault, C that gcc refuses or a
rejection. cases/S*.elm, S*.fic: more shapes.

Each case is one module with `main = .. text "done"` after Debug.log lines. expected/NAME.out (--golden): Elm 0.19.3's JavaScript under
node, then the line `done` of Ficus's static view; for a .fic file the JavaScript that this compiler makes. A case with the line
`-- PER-TYPE label`: the right hand side of a let is evaluated once per type that its names are used at (decision rev 779, Elm: once), so
repeated lines `label: ..` count once. `-- AT-USE label`: it is evaluated at each use (a worker's `update` is specialized after the let), so
these lines do not count. A case with Platform.worker has no line `done`.

cases/M*, T*, W*: the programs of ficus-planning/reviews/DESTRUCT-soundness.md (findings 1 to 3).

Legs, each with Elm's output: --rc gcc -O2 (no warning of -Wall -Wextra -pedantic), --rc gcc ASan + UBSan with 0 live objects at the end,
--no-rc gcc -O2, --no-rc clang ASan + UBSan (its memory is never freed: no leak check).

Random programs (letgen.py, --programs N from --seed S): Elm's output under node against --rc gcc ASan + UBSan 0 live and --no-rc clang ASan + UBSan.

usage: run.py --elm BIN --elm-home DIR [--ref ELM0193] [--golden] [--only a,b,random] [--programs 60] [--seed 1]
"""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
from run import RT, WARN, WS, Run      # noqa: E402
sys.path.insert(0, HERE); import letgen      # noqa: E402

CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "-k", "5", "120"]
NOISE = ("FIC_STATS", "FIC_DROP_ALL", "Compiled in DEV mode")
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5", "elm/html": "1.0.1", "elm/json": "1.1.4"}, "indirect": {"elm/virtual-dom": "1.0.5"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
CASES = sorted(os.listdir(os.path.join(HERE, "cases")))
SANITIZE = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined"]
LEGS = [("rc", "gcc", WARN + ["-Wno-stringop-overread", "-Wno-unused-parameter"], {}),      # (the PAP branch of fic_ap1_own, as in compatfix1; a `()` parameter)
        ("rc", "gcc", SANITIZE + ["-DFIC_NO_POOL", "-DFIC_CHECK", "-DFIC_STATS", "-w"], {}),
        ("no-rc", "gcc", ["-O2", "-w"], {}),
        ("no-rc", "clang", SANITIZE + ["-w"], {"ASAN_OPTIONS": "detect_leaks=0"})]


def project(d, case):
    os.makedirs(os.path.join(d, "src"), exist_ok=True)
    with open(os.path.join(d, "elm.json"), "w") as f: json.dump(ELM_JSON, f)
    main = "src/Main" + os.path.splitext(case)[1]
    shutil.copy(os.path.join(HERE, "cases", case), os.path.join(d, main))
    return main


def labels(case, kind):
    with open(os.path.join(HERE, "cases", case)) as f: return [l.split()[2].rstrip(":") for l in f if l.startswith("-- %s " % kind)]


def is_worker(case):
    with open(os.path.join(HERE, "cases", case)) as f: return "Platform.worker" in f.read()


def clean(text, once=(), never=()):
    out, seen = [], set()
    for l in text.splitlines(True):
        if l.startswith(NOISE) or any(l.startswith(label + ": ") for label in never): continue
        if any(l.startswith(label + ": ") for label in once):
            if l in seen: continue
            seen.add(l)
        out.append(l)
    return "".join(out)


def golden(a, t, env, tmp, case):
    d = os.path.join(tmp, "golden-" + case)
    main = project(d, case)
    ref = a.elm if case.endswith(".fic") else a.ref
    p = subprocess.run(CAP + [ref, "make", main, "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: t.fail("golden %s: %s" % (case, (p.stdout + p.stderr)[-1500:])); return
    r = subprocess.run(CAP + ["node", "-e", "require('./x.js')" + (".Elm.Main.init()" if is_worker(case) else "")], cwd=d, env=env, capture_output=True, text=True)
    if r.returncode: t.fail("golden %s: node: %s" % (case, r.stderr[-600:])); return
    with open(os.path.join(HERE, "expected", os.path.splitext(case)[0] + ".out"), "w") as f: f.write(clean(r.stdout, never=labels(case, "AT-USE")) + ("" if is_worker(case) else "done\n"))
    t.good("golden %s written" % case)


def program(a, t, env, tmp, case):
    name = os.path.splitext(case)[0]
    with open(os.path.join(HERE, "expected", name + ".out")) as f: want = f.read()
    d = os.path.join(tmp, name); main = project(d, case); once, never = labels(case, "PER-TYPE"), labels(case, "AT-USE")
    made = {}
    for i, (mode, cc, flags, extra) in enumerate(LEGS):
        tag = "%s --%s %s%s" % (name, mode, cc, " san" if "-g" in flags else "")
        if mode not in made:
            p = subprocess.run(CAP + [a.elm, "make", main, "--output=%s.c" % mode, "--" + mode], cwd=d, env=env, capture_output=True, text=True)
            made[mode] = p.returncode == 0
            if p.returncode: t.fail("%s --%s: compiler: %s" % (name, mode, (p.stdout + p.stderr)[-900:]))
        if not made[mode]: continue
        exe = os.path.join(d, "x%d" % i)
        b = subprocess.run(CAP + [cc, "-std=gnu99", "-ffp-contract=off", *flags, "-I", RT, mode + ".c", "-o", exe, "-lm", "-lpthread"], cwd=d, capture_output=True, text=True)
        if b.returncode or ("-Wall" in flags and b.stderr): t.fail("%s: C compiler: %s" % (tag, b.stderr[-600:])); continue
        r = subprocess.run(CAP + [exe], cwd=d, env=dict(env, **extra), capture_output=True, text=True)
        got = clean(r.stdout, once, never)
        if r.returncode: t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[:600]))
        elif got != want: t.fail("%s: output differs:\n--- got\n%s--- want\n%s" % (tag, got, want))
        elif "-DFIC_STATS" in flags and not any(l.startswith("FIC_STATS:") and " live 0 " in l for l in r.stderr.splitlines()):
            t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
        else: t.good(tag)


def random_program(a, t, env, tmp, seed):
    name = "random%d" % seed; d = os.path.join(tmp, name); os.makedirs(os.path.join(d, "src"))
    with open(os.path.join(d, "elm.json"), "w") as f: json.dump(ELM_JSON, f)
    with open(os.path.join(d, "src", "Main.elm"), "w") as f: f.write(letgen.program(seed))
    bad = []
    p = subprocess.run(CAP + [a.ref, "make", "src/Main.elm", "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
    r = subprocess.run(CAP + ["node", "-e", "require('./x.js').Elm.Main.init()"], cwd=d, env=env, capture_output=True, text=True)
    want = clean(r.stdout)
    if p.returncode or r.returncode or not want: t.fail("%s: elm: %s" % (name, (p.stdout + p.stderr + r.stderr)[-900:])); return
    for mode, cc, flags, extra in (LEGS[1], LEGS[3]):
        p = subprocess.run(CAP + [a.elm, "make", "src/Main.elm", "--output=%s.c" % mode, "--" + mode], cwd=d, env=env, capture_output=True, text=True)
        if p.returncode: bad.append("--%s: compiler: %s" % (mode, (p.stdout + p.stderr)[-900:])); continue
        b = subprocess.run(CAP + [cc, "-std=gnu99", "-ffp-contract=off", *flags, "-I", RT, mode + ".c", "-o", mode, "-lm", "-lpthread"], cwd=d, capture_output=True, text=True)
        if b.returncode: bad.append("--%s: C compiler: %s" % (mode, b.stderr[-600:])); continue
        r = subprocess.run(CAP + ["./" + mode], cwd=d, env=dict(env, **extra), capture_output=True, text=True); got = clean(r.stdout)
        if r.returncode: bad.append("--%s: exit %d: %s" % (mode, r.returncode, r.stderr[:600]))
        elif got != want: bad.append("--%s: output differs: %s" % (mode, [(x, y) for x, y in zip(got.splitlines(), want.splitlines()) if x != y][:2]))
        elif mode == "rc" and " live 0 " not in r.stderr: bad.append("--rc: not 0 live objects at the end: " + r.stderr[-300:])
    if bad: t.fail("%s: %s" % (name, " | ".join(bad)))
    else: t.ok += 1
    shutil.rmtree(d, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(WS, "bin", "elm0193"))
    ap.add_argument("--golden", action="store_true"); ap.add_argument("--only")
    ap.add_argument("--programs", type=int, default=60); ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    a.elm, a.ref = os.path.abspath(a.elm), os.path.abspath(a.ref)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home)); env.pop("FICUS_HOME", None)
    cases = [c for c in CASES if not a.only or os.path.splitext(c)[0] in a.only.split(",")]
    t = Run()
    with tempfile.TemporaryDirectory(prefix="destruct-", dir=os.environ.get("TMPDIR")) as tmp:
        for case in cases: (golden if a.golden else program)(a, t, env, tmp, case)
        seeds = [] if a.golden or a.only and "random" not in a.only.split(",") else range(a.seed, a.seed + a.programs)
        for seed in seeds: random_program(a, t, env, tmp, seed)
    print("destruct: %d cases, %d random programs, %d ok, %d failures" % (len(cases), len(seeds), t.ok, t.bad))
    return 1 if t.bad or not (cases or seeds) else 0


if __name__ == "__main__":
    sys.exit(main())
