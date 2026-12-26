#!/usr/bin/env python3
"""COMPAT-1: four Elm differences, each compared with Elm 0.19.3 byte for byte.

(1) flat if/else-if chains (Firmiana.Mono.CGen.IfChain): a `case` of 8,000 Int or String branches and an 8,000-branch `if` chain
    used to give C that grew with the square of the branches (2,000: 16 MB; 8,000: the compiler past 4 GB) and that Clang
    refused from about 256 branches (bracket nesting). Checked: output, C size per branch (CBig* at 2,000 and 8,000: the
    ratio of sizes at most 4.4), compiler peak memory under 1.5 GB at 8,000 (GNU time); CBigIf runs at 1,000 branches
    (Elm's JavaScript of 8,000 nested `if` overflows node's stack), its size check at 2,000 and 8,000.
(2) Type.Readout: the result side of a function type no longer counts toward the depth limit (CArgs800: 800 arguments,
    with and without an annotation); a type nested deeper than the limit gives a clear message (CNest1600, a refusal; Elm's
    own output of it overflows node's stack).
(3) `==` on tasks compares succeed and fail by value (CTaskEq).
(4) a kernel function used as a value is one function, so `negate == negate` is True (CKernelEq).

Programs src/*.elm and generated ones (GEN); goldens expected/<name>.out from Elm 0.19.3 (--golden). Legs: --rc and --no-rc,
gcc and clang (-O2 -Wall -Wextra -pedantic; no warning allowed with --rc: with --no-rc the scheduler runtime
warns of unused variables, as before), and gcc ASan/UBSan --rc with 0 live objects for the small
programs.

usage: run.py --elm BIN --elm-home DIR [--ref ELM0193] [--golden] [--only a,b]
"""
import argparse, os, re, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
from run import CAP, RT, SAN, WARN, WS, Run, node, project      # noqa: E402

NOISE = ("FMN_STATS", "FMN_DROP_ALL", "Compiled in DEV mode")
SMALL = ["CTaskEq", "CKernelEq"]


def worker(name, defs, expr):
    return ("module %s exposing (main)\n\n\n%s\n\n\nmain : Program () () ()\nmain =\n    Platform.worker\n"
            "        { init = \\_ -> let _ = Debug.log \"r\" (%s) in ( (), Cmd.none )\n"
            "        , update = \\_ m -> ( m, Cmd.none )\n        , subscriptions = \\_ -> Sub.none\n        }\n") % (name, defs, expr)


def big_int(name, n):
    arms = "".join("        %d ->\n            %d\n\n" % (i, i * 7 + 1) for i in range(n))
    return worker(name, "f : Int -> Int\nf x =\n    case x of\n" + arms + "        _ ->\n            0",
                  "List.map f [ 0, 3, %d, %d, -1 ]" % (n - 1, n))


def big_str(name, n):
    arms = "".join("        \"s%d\" ->\n            %d\n\n" % (i, i + 1) for i in range(n))
    return worker(name, "f : String -> Int\nf x =\n    case x of\n" + arms + "        _ ->\n            0",
                  "List.map f [ \"s0\", \"s3\", \"s%d\", \"t\" ]" % (n - 1))


def big_if(name, n):
    # a chain in a non-tail position (an operand of +): Firmiana.Mono.CGen.Expr ifChain
    chain = "".join("if x == %d then\n        %d\n\n    else " % (i, i * 3) for i in range(n))
    return worker(name, "g : Int -> Int\ng x =\n    1\n        + (" + chain + "\n        -1\n        )",
                  "List.map g [ 0, 5, %d, %d ]" % (n - 1, n))


def args(name, n, annotate):
    ann = ("f : " + "Int -> " * n + "Int\n") if annotate else ""
    ps = " ".join("a%d" % i for i in range(n))
    return worker(name, ann + "f " + ps + " =\n    a0 + a%d" % (n - 1), "f " + " ".join(str(i + 1) for i in range(n)))


def nest(name, n):
    return worker(name, "v =\n    " + "[" * n + "1" + "]" * n, "List.length v")


BIG = {"CBigInt": big_int, "CBigStr": big_str, "CBigIf": big_if}
GEN = {"CArgs800": lambda nm: args(nm, 800, False), "CArgs800Ann": lambda nm: args(nm, 800, True)}
for k, g in BIG.items():
    GEN[k] = (lambda g, n: lambda nm: g(nm, n))(g, 1000 if k == "CBigIf" else 8000)   # Elm's JavaScript of 8,000 nested `if` overflows node
NAMES = SMALL + list(GEN)


def source(d, name):
    project(d, [os.path.join(HERE, "src", name + ".elm")] if name in SMALL else [])
    if name in GEN: open(os.path.join(d, "src", name + ".elm"), "w").write(GEN[name](name))


def golden(a, t, env, tmp, name):
    d = os.path.join(tmp, "golden-" + name)
    source(d, name)
    p = subprocess.run([a.ref, "make", "src/%s.elm" % name, "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: t.fail("golden %s: elm: %s" % (name, (p.stdout + p.stderr)[-1500:])); return
    r = node(d, "x.js", name, env)
    if r.returncode: t.fail("golden %s: node: %s" % (name, r.stderr[-600:])); return
    out = "".join(l for l in r.stdout.splitlines(True) if not l.startswith(NOISE))
    open(os.path.join(HERE, "expected", name + ".out"), "w").write(out)
    t.good("golden %s written" % name)


def check(t, tag, r, want, san=False):
    got = "".join(l for l in r.stdout.splitlines(True) if not l.startswith(NOISE))
    if r.returncode: t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[-600:]))
    elif got != want: t.fail("%s: output differs:\n--- got\n%s--- want\n%s" % (tag, got, want))
    elif san and not any(l.startswith("FMN_STATS:") and " live 0 " in l for l in r.stderr.splitlines()):
        t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
    else: t.good(tag)


def compile_c(a, env, d, name, c, mode):
    """the compiler under GNU time: (process, peak KB)"""
    tf = c + ".time"
    p = subprocess.run(CAP + ["/usr/bin/time", "-f", "%M", "-o", tf, a.elm, "make", "src/%s.elm" % name, "--output=" + c, mode],
                       cwd=d, env=env, capture_output=True, text=True)
    try: kb = int(open(tf).read().split()[-1])
    except (OSError, ValueError, IndexError): kb = -1
    return p, kb


def program(a, t, env, tmp, name):
    want = open(os.path.join(HERE, "expected", name + ".out")).read()
    d = os.path.join(tmp, name)
    source(d, name)
    for mode in ("--rc", "--no-rc"):
        c = os.path.join(d, name + mode + ".c")
        p, kb = compile_c(a, env, d, name, c, mode)
        if p.returncode: t.fail("%s %s: compiler: %s" % (name, mode, (p.stdout + p.stderr)[-1500:])); continue
        if name in BIG:
            if kb > 1500 * 1024: t.fail("%s %s: compiler peak %d MB (limit 1500)" % (name, mode, kb // 1024))
            else: t.good("%s %s: compiler peak %d MB" % (name, mode, kb // 1024))
        legs = [("gcc", ""), ("clang", "")] + ([("gcc", "san")] if mode == "--rc" and name in SMALL else [])
        for cc, kind in legs:
            tag = "%s %s %s%s" % (name, mode, cc, " " + kind if kind else "")
            exe = c[:-2] + "-" + cc + kind
            flags = WARN + (SAN if kind else [])
            b = subprocess.run(CAP + [cc, *flags, "-I", RT, c, "-o", exe, "-lm"], capture_output=True, text=True)
            # --no-rc: the scheduler runtime warns of unused variables (its drop macros are empty; base ficus 73d68362 too)
            if b.returncode or (b.stderr and mode == "--rc"): t.fail("%s: %s" % (tag, b.stderr[-600:])); continue
            check(t, tag, subprocess.run(CAP + [exe], capture_output=True, text=True, cwd=d), want, kind == "san")


def linear(a, t, env, tmp):
    """(1) the C text per branch does not grow with the branches: size(8,000) / size(2,000) at most 4.4"""
    for name, g in BIG.items():
        sizes = []
        for n in (2000, 8000):
            d = os.path.join(tmp, "lin-%s-%d" % (name, n))
            project(d, [])
            open(os.path.join(d, "src", name + ".elm"), "w").write(g(name, n))
            c = os.path.join(d, "x.c")
            p, _ = compile_c(a, env, d, name, c, "--rc")
            if p.returncode: t.fail("%s %d: compiler: %s" % (name, n, (p.stdout + p.stderr)[-800:])); break
            sizes.append(os.path.getsize(c))
        else:
            r = sizes[1] / sizes[0]
            msg = "%s C size 2,000 -> 8,000 branches: %d -> %d bytes (x%.2f)" % (name, sizes[0], sizes[1], r)
            (t.good if r <= 4.4 else t.fail)(msg)


def refusal(a, t, env, tmp):
    """(2) a type nested deeper than Type.Readout's limit: a clear message, not an internal error"""
    d = os.path.join(tmp, "CNest1600")
    project(d, [])
    open(os.path.join(d, "src", "CNest1600.elm"), "w").write(nest("CNest1600", 1600))
    p = subprocess.run(CAP + [a.elm, "make", "src/CNest1600.elm", "--output=x.c"], cwd=d, env=env, capture_output=True, text=True)
    out = p.stdout + p.stderr
    if p.returncode and "levels deep" in out and "internal" not in out: t.good("CNest1600 refused with the depth message")
    else: t.fail("CNest1600: exit %d: %s" % (p.returncode, out[-800:]))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--ref", default=os.path.join(WS, "bin", "elm0193"))
    ap.add_argument("--golden", action="store_true"); ap.add_argument("--only")
    a = ap.parse_args()
    a.elm, a.ref = os.path.abspath(a.elm), os.path.abspath(a.ref)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home))
    env.pop("FIRMIANA_HOME", None)
    names = a.only.split(",") if a.only else NAMES
    t = Run()
    with tempfile.TemporaryDirectory(prefix="compat1-", dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        for name in names:
            if a.golden: golden(a, t, env, tmp, name)
            else: program(a, t, env, tmp, name)
        if not a.golden and not a.only:
            linear(a, t, env, tmp)
            refusal(a, t, env, tmp)
    print("compat1: %d ok, %d failures" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__":
    sys.exit(main())
