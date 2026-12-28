#!/usr/bin/env python3
"""ITER-b (docs/ITER-DESIGN.md sections 3 and 7): Iter fusion, K1 to K3 in Firmiana.Mono.Known (facts in Firmiana.Mono.KnownIter) and the
state of a fused loop unboxed (Firmiana.Mono.IterState).

Programs src/*.fmn; expected outputs from Elm 0.19.3 (--golden) against the Elm form of Iter, as in firmiana-tests/iter (elm/NAME.elm
instead of the program when it uses Vector: the same program over Array).
Legs of every program, all compiled with FIRMIANA_KNOWN_CHECK=1 (the scope checker of Known; RcCheck runs in every --rc compile):
--rc with gcc and clang -O2 -Wall -Wextra -pedantic, gcc with ASan/UBSan and -DFMN_STATS (0 live objects), gcc -DFMN_DROP_ALL
(0 bad, 0 live), --rc with FIRMIANA_NO_ITERFUSE=1 and with FIRMIANA_ITERFUSE_NO_K3=1 (the steps not inlined: the shapes of a fusion
that stops early; gcc with ASan/UBSan): the outputs equal expected/NAME.out.
ITER-fix: Capture* (a pattern variable that only a closure uses, at a site of an unboxed worker) also with --no-rc.
Must fuse (Fuse*): the Known counters show expansions, case reductions and inlined steps; no C function of module Iter calls a
closure (`fmn_ap`); built again with `size` doubled, the FMN_STATS allocation count is the same (no allocation per element), but for
FuseNested (take, indexedMap, zip: the source's state inside a tuple is a box per element).
Must not fuse (NoFuse*: Debug.log in the function, concatMap, a growing chain, an Iter in a list or through an unknown function, an
Iter consumed twice): the outputs only.

RANGE-2: FuseStep and StepEdges (`a .. step .. b`), and StepCounts (stepcounts.py: 800 generated ranges of Int and Word64, their
lengths against Python; gcc and clang with UBSan).

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--ref ELM0193] [--golden] [--only a,b]
"""
import argparse, os, re, shutil, subprocess, sys, tempfile
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
from run import CAP, REPO, RT, SAN, WARN, WS, Run, elm_iter, node, output, project      # noqa: E402

PROGRAMS = ["FuseChain", "FuseCapture", "FuseVector", "FuseNested", "FuseCollect", "NoFuse", "RangeEdges", "InPlaceMap", "CaptureStep",
            "CaptureWorker", "FuseStep", "StepEdges"]
NORC = ["CaptureStep", "CaptureWorker"]      # ITER-fix: also --no-rc (a pattern variable that only a closure uses, Firmiana.Mono.Unbox)
ALLOCATING = ["FuseNested"]      # fused, but a nested state struct is a box per element (the value model)
SIZE = "\nsize =\n    1000\n"


def golden(a, t, env, tmp, name):
    d = os.path.join(tmp, "golden-" + name)
    source = os.path.join(HERE, "elm", name + ".elm")
    if not os.path.exists(source): source = os.path.join(HERE, "src", name + ".fmn")
    project(d, [os.path.join(REPO, "overlay", "Step.elm")])
    shutil.copy(source, os.path.join(d, "src", name + ".elm"))
    open(os.path.join(d, "src", "Iter.elm"), "w").write(elm_iter())
    p = subprocess.run([a.ref, "make", "src/%s.elm" % name, "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: t.fail("golden %s: elm: %s" % (name, (p.stdout + p.stderr)[-1500:])); return
    r = node(d, "x.js", name, env)
    if r.returncode: t.fail("golden %s: node: %s" % (name, r.stderr[-600:])); return
    open(os.path.join(getattr(a, "golden_dir", None) or os.path.join(HERE, "expected"), name + ".out"), "w").write(output(r))
    t.good("golden %s written" % name)


def compile_c(a, d, name, env, out, extra_env=None, mode="--rc"):
    e = dict(env, FIRMIANA_KNOWN_CHECK="1", FIRMIANA_KNOWN_STATS="1", **(extra_env or {}))
    p = subprocess.run([a.safe, a.elm, "make", "src/%s.fmn" % name, "--output=" + out, mode], cwd=d, env=e, capture_output=True, text=True)
    m = re.search(r"FIRMIANA_KNOWN_STATS: (\[.*\])", p.stdout + p.stderr)
    return p, dict(eval(m.group(1))) if m else {}


def only_nul_free(err):
    """ITER-c: gcc's -Wfree-nonheap-object on a static nullary object (`fmn_nul<k>`, immortal: its count never reaches 0, so the free
    is never run) after constant propagation into an unfused loop that drops a `Next` (RangeEdges' Word64 `take`); the only warning
    the build may give"""
    warns = [l for l in err.splitlines() if "warning:" in l]
    return bool(warns) and all("[-Wfree-nonheap-object]" in l and "fmn_nul" in l for l in warns)


def build_run(t, d, c, cc, flags, env, tag):
    exe = os.path.join(d, tag.replace(" ", "_"))
    b = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, c), "-o", exe, "-lm"], capture_output=True, text=True, env=env)
    if b.returncode or (b.stderr and not only_nul_free(b.stderr)): t.fail("%s: %s" % (tag, b.stderr[-600:])); return None
    return subprocess.run(CAP + [exe], capture_output=True, text=True, env=env, cwd=d)


def iter_functions(ctext):
    """the C functions of module Iter: (comment, body)"""
    out = []
    for m in re.finditer(r"^/\* c\d+ (\S*:Iter\.\S+)[^\n]*\*/\n(.*?)^\}\n", ctext, flags=re.M | re.S):
        out.append((m.group(1), m.group(2)))
    return out


def allocs(r):
    for l in r.stderr.splitlines():
        m = re.match(r"FMN_STATS: allocs (\d+) ", l)
        if m: return int(m.group(1))
    return None


def program(a, t, env, tmp, name):
    want = open(os.path.join(HERE, "expected", name + ".out")).read()
    d = os.path.join(tmp, name); project(d, [os.path.join(HERE, "src", name + ".fmn")])
    p, stats = compile_c(a, d, name, env, "rc.c")
    if p.returncode: t.fail("%s: compiler (FIRMIANA_KNOWN_CHECK=1): %s" % (name, (p.stdout + p.stderr)[-1500:])); return
    p2, _ = compile_c(a, d, name, env, "off.c", {"FIRMIANA_NO_ITERFUSE": "1"})
    if p2.returncode: t.fail("%s: compiler (FIRMIANA_NO_ITERFUSE=1): %s" % (name, (p2.stdout + p2.stderr)[-1500:]))
    p3, _ = compile_c(a, d, name, env, "nok3.c", {"FIRMIANA_ITERFUSE_NO_K3": "1"})
    if p3.returncode: t.fail("%s: compiler (FIRMIANA_ITERFUSE_NO_K3=1): %s" % (name, (p3.stdout + p3.stderr)[-1500:]))
    legs = [("rc.c", "gcc", WARN, ""), ("rc.c", "clang", WARN, ""), ("rc.c", "gcc", WARN + SAN, "san"),
            ("rc.c", "gcc", WARN + ["-DFMN_DROP_ALL"], "dropall")] + ([("off.c", "gcc", WARN, "")] if not p2.returncode else []) \
        + ([("nok3.c", "gcc", WARN + SAN, "san")] if not p3.returncode else [])
    if name in NORC:
        p4, _ = compile_c(a, d, name, env, "norc.c", mode="--no-rc")
        if p4.returncode: t.fail("%s: compiler (--no-rc): %s" % (name, (p4.stdout + p4.stderr)[-1500:]))
        else: legs.append(("norc.c", "gcc", WARN, ""))
    for c, cc, flags, kind in legs:
        tag = "%s %s %s%s" % (name, c, cc, " " + kind if kind else "")
        r = build_run(t, d, c, cc, flags, env, tag)
        if r is None: continue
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
    if name == "InPlaceMap":      # ITER-c: the chains at f : a -> a are the in place loop (2 of them: doubled, fresh; logged is a -> a too)
        n = len(re.findall(r"^/\* c\d+ \S*:Iter\.fmnMapInPlaceHelp ", open(os.path.join(d, "rc.c")).read(), re.M))
        if n == 0: t.fail("%s: no in place loop (Iter.fmnMapInPlaceHelp) in the C" % name)
        else: t.good("%s: %d clones of the in place loop" % (name, n))
    if not name.startswith("Fuse"): return
    counters = {k: stats.get(k, 0) for k in ("iter-expansions", "iter-case-reductions", "iter-inlined-once", "iter-state-params")}
    if min(counters["iter-expansions"], counters["iter-case-reductions"], counters["iter-inlined-once"]) == 0:
        t.fail("%s: not fused: %s" % (name, counters))
    else: t.good("%s fused: %s" % (name, " ".join("%s %d" % kv for kv in counters.items())))
    calls = [fn for fn, body in iter_functions(open(os.path.join(d, "rc.c")).read()) if "fmn_ap" in body]
    if calls: t.fail("%s: fmn_ap in %s" % (name, " ".join(calls)))
    else: t.good("%s: no fmn_ap in the functions of module Iter" % name)
    if name in ALLOCATING: return
    # no allocation per element: the count does not grow with `size`
    src = os.path.join(d, "src", name + ".fmn")
    text = open(src).read()
    assert SIZE in text, name
    counts = []
    for k in (1, 2):
        open(src, "w").write(text.replace(SIZE, "\nsize =\n    %d\n" % (1000 * k), 1))
        pk, _ = compile_c(a, d, name, env, "s%d.c" % k)
        r = None if pk.returncode else build_run(t, d, "s%d.c" % k, "gcc", WARN + ["-DFMN_STATS"], env, "%s stats %d" % (name, k))
        counts.append(allocs(r) if r is not None and r.returncode == 0 else None)
    open(src, "w").write(text)
    if None in counts or counts[0] != counts[1]: t.fail("%s: allocations at size 1000 and 2000: %s" % (name, counts))
    else: t.good("%s: %d allocations at size 1000 and at 2000" % (name, counts[0]))


def step_counts(a, t, env, tmp):
    import stepcounts
    source, want = stepcounts.program()
    d = os.path.join(tmp, "StepCounts"); project(d, [])
    open(os.path.join(d, "src", "StepCounts.fmn"), "w").write(source)
    p, _ = compile_c(a, d, "StepCounts", env, "rc.c")
    if p.returncode: t.fail("StepCounts: compiler: %s" % (p.stdout + p.stderr)[-1500:]); return
    for cc, flags in (("gcc", WARN), ("clang", WARN), ("gcc", WARN + SAN + ["-fno-var-tracking"])):
        tag = "StepCounts %s%s" % (cc, " san" if flags != WARN else "")
        r = build_run(t, d, "rc.c", cc, flags, env, tag)
        if r is None: continue
        bad = [(x, y) for x, y in zip(output(r).splitlines(), want.splitlines()) if x != y]
        if r.returncode: t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[-600:]))
        elif output(r) != want: t.fail("%s: %d lines differ: %s" % (tag, len(bad), bad[:4]))
        else: t.good("%s: %d lengths" % (tag, len(want.splitlines())))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(WS, "bin", "elm0193"))
    ap.add_argument("--golden", action="store_true"); ap.add_argument("--only")
    a = ap.parse_args()
    a.elm, a.safe = os.path.abspath(a.elm), os.path.abspath(a.safe)
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)
    env = dict(os.environ, PATH=path, ELM_HOME=os.path.abspath(a.elm_home))
    only = a.only.split(",") if a.only else None
    t = Run()
    with tempfile.TemporaryDirectory(prefix="iterfuse-", dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        for name in PROGRAMS:
            if only and name not in only: continue
            if a.golden: golden(a, t, env, tmp, name)
            else: program(a, t, env, tmp, name)
        if not a.golden and (not only or "StepCounts" in only): step_counts(a, t, env, tmp)
    print("iterfuse: %d ok, %d failures" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__":
    sys.exit(main())
