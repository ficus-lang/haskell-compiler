#!/usr/bin/env python3
"""ITER-a (docs/ITER-DESIGN.md): the core modules Step and Iter (overlay/Step.elm, overlay/Iter.fmn) and the range operator `a .. b`.

Programs (src/*.fmn): Basic (adapters, consumers, containers, empty and reversed ranges, Step.loop), Sugar (`..` in its spellings),
Numeric (ranges over the sized types and Float, the Vector conversions). The expected outputs come from Elm 0.19.3 (--golden):
Basic.fmn's own text, elm/Sugar.elm and elm/Numeric.elm, against the Elm form of Iter derived from overlay/Iter.fmn (`elm_iter`:
the attached function constraints become `number`, the Vector conversions are left out).
Legs: --rc to C: gcc and clang -O2 -Wall -Wextra -pedantic (no diagnostics), gcc with ASan/UBSan and -DFMN_STATS (0 live
objects), gcc -DFMN_DROP_ALL (0 bad, 0 live); without --rc: gcc; JavaScript under node (--js). Outputs equal expected/NAME.out.
RANGE-2: Steps (`a .. step .. b`; elm/Steps.elm has the calls of `Iter.rangeBy`).
Rejects (reject/): `[a .. b]`, `[a .. s .. b]`, four parts, `..` next to `==`, `(..)`, a range of Strings; the .elm cases give the report of Elm 0.19.3
(--ref elm0193: equal but for the added Ficcus hint). Shadowing: a project module Iter wins and `..` is then unknown; with a
project module Vector, Iter works without its Vector conversions; a module that uses `..` needs no `import Iter`.

ITER-d: Members (qualified `List.fromIter`, ...; C and JavaScript) and Selectors (bare `toIter`/`fromIter`, `where` lines, a
custom type with the members; C only), goldens from elm/NAME.elm; the ambiguity text and two more rejects.

ITER-f: WASM leg: every program is also built with --target=wasm, with and without --rc, and run under wasmtime (--no-wasm: skip);
the output equals the C legs'. (Selectors is C only on JavaScript, not on WASM.)

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--js] [--ref ELM0193] [--golden] [--only a,b] [--no-wasm]
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
WS = os.path.abspath(os.path.join(REPO, ".."))
RT = os.path.join(REPO, "targets", "c")
PROGRAMS = ["Basic", "Sugar", "Numeric", "Members", "Selectors", "Steps"]
# ITER-d: JavaScript refuses selectors and `where` lines
C_ONLY = ["Selectors"]
# JavaScript: an Int64 is a JavaScript number there (`Int64.maxValue` itself prints rounded, ITER-a or not): these lines of
# Numeric are not compared on that leg
JS_ROUNDED = ("Int64 at maxValue:", "Int64 by 2 to maxValue:", "Int64 down to minValue:")
REJECTS = [("ListRange.fmn", "RANGE IN A LIST"), ("ListRangeTight.fmn", "RANGE IN A LIST"), ("ListRangeLater.fmn", "RANGE IN A LIST"),
           ("Chain.fmn", "INFIX PROBLEM"), ("Section.fmn", "UNKNOWN OPERATOR"), ("NotNumeric.fmn", "NO ATTACHED FUNCTION"),
           ("ElmSpaces.elm", "EXPECTING RECORD ACCESSOR"), ("ElmTight.elm", "WEIRD NUMBER"), ("ElmList.elm", "EXPECTING RECORD ACCESSOR"),
           ("ElmSection.elm", "UNKNOWN OPERATOR"), ("ElmImport.elm", "MODULE NOT FOUND"),
           # RANGE-2: `a .. step .. b`
           ("FourParts.fmn", "TOO MANY PARTS IN A RANGE"), ("ListStep.fmn", "RANGE IN A LIST"), ("ElmStep.elm", "EXPECTING RECORD ACCESSOR"),
           # ITER-d: attached members
           ("AmbiguousFrom.fmn", "I cannot tell which container `fromIter` should build"), ("NoContainer.fmn", "NO ATTACHED FUNCTION"),
           ("NoImport.fmn", "NAMING ERROR")]
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
WARN = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off", "-O2"]
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized", "-DFMN_STATS"]
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5", "120"]

HELPERS = """

add : number -> number -> number
add a b =
    a + b


mul : number -> number -> number
mul a b =
    a * b


fromInt : Int -> number
fromInt n =
    if n < 0 then
        negate (fromInt (negate n))

    else if n == 0 then
        0

    else
        let
            half =
                fromInt (n // 2)
        in
        if modBy 2 n == 0 then
            half + half

        else
            half + half + 1
"""


def elm_iter():
    """the Elm form of overlay/Iter.fmn"""
    text = open(os.path.join(REPO, "overlay", "Iter.fmn")).read()
    text = re.sub(r"\n[ ]*--\{VECTOR.*?--\}VECTOR[^\n]*", "", text, flags=re.S)
    def number(m):      # a signature with a `where` block: the variable `a` is `number`
        return re.sub(r"\ba\b", "number", m.group(2)).join([m.group(1), ""]) + "\n"
    text, n = re.subn(r"^(\w+ : )(.*)\n    where\n(?:        a has .*\n)+", number, text, flags=re.M)
    assert n == 7, n      # range, rangeBy, until, sum; ITER-c: rangeCounted, untilCounted; RANGE-2: rangeByCounted
    return text + HELPERS


def project(d, files, elm_json=ELM_JSON):
    os.makedirs(os.path.join(d, "src"), exist_ok=True)
    with open(os.path.join(d, "elm.json"), "w") as f: json.dump(elm_json, f, indent=4)
    for f in files: shutil.copy(f, os.path.join(d, "src", os.path.basename(f)))


class Run:
    def __init__(self): self.ok = self.bad = 0
    def fail(self, msg): print("FAIL " + msg.replace("\n", " | ")); self.bad += 1     # one line: gates.sh keeps only FAIL lines
    def good(self, msg): print("ok   " + msg); self.ok += 1


def output(r):
    return "".join(l for l in r.stdout.splitlines(True) + r.stderr.splitlines(True)
                   if not l.startswith(("FMN_STATS", "FMN_DROP_ALL", "Compiled in DEV mode")))


def node(d, js, name, env):
    runner = os.path.join(d, "run.js")
    open(runner, "w").write("require('./%s').Elm.%s.init();\n" % (js, name))
    return subprocess.run(CAP + ["node", runner], capture_output=True, text=True, env=env, cwd=d)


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


def program(a, t, env, tmp, name):
    want = open(os.path.join(HERE, "expected", name + ".out")).read()
    d = os.path.join(tmp, name); project(d, [os.path.join(HERE, "src", name + ".fmn")]); src = "src/%s.fmn" % name
    outs = [("rc.c", ["--rc"]), ("norc.c", [])] + ([("x.js", [])] if a.js and name not in C_ONLY else [])
    outs += [] if a.no_wasm else [("rc.wasm", ["--rc", "--target=wasm"]), ("norc.wasm", ["--target=wasm"])]     # ITER-f: the WASM leg
    built = set()
    for out, flags in outs:
        p = subprocess.run([a.safe, a.elm, "make", src, "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True)
        if p.returncode: t.fail("%s %s: compiler %s" % (name, out, (p.stdout + p.stderr)[-1500:])); continue
        built.add(out)
    legs = [("rc.c", "gcc", WARN), ("rc.c", "clang", WARN), ("rc.c", "gcc", WARN + SAN), ("rc.c", "gcc", WARN + ["-DFMN_DROP_ALL"]), ("norc.c", "gcc", WARN)]
    runs = []
    for c, cc, flags in legs:
        if c not in built: continue
        kind = "san" if "-DFMN_STATS" in flags else "dropall" if "-DFMN_DROP_ALL" in flags else ""
        exe = os.path.join(d, "%s_%s%s" % (c[:-2], cc, "_" + kind if kind else ""))
        b = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, c), "-o", exe, "-lm"], capture_output=True, text=True, env=env)
        tag = "%s %s %s%s" % (name, c, cc, " " + kind if kind else "")
        if b.returncode or b.stderr: t.fail("%s: %s" % (tag, b.stderr[-600:])); continue
        runs.append((tag, subprocess.run(CAP + [exe], capture_output=True, text=True, env=env, cwd=d), kind))
    if a.js and name in C_ONLY:
        # ITER-de: the JS refusal of `where` lines over toIter/fromIter is a normal error, not a bug-report request
        p = subprocess.run([a.safe, a.elm, "make", src, "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
        text = p.stdout + p.stderr
        if p.returncode and "NOT AVAILABLE IN JAVASCRIPT YET" in text and "compiler bug" not in text and "`toIter` or `fromIter`" in text:
            t.good("%s x.js: refused with the where-line text" % name)
        else: t.fail("%s x.js: not the expected refusal: %s" % (name, text[-900:]))
    for w in ("rc.wasm", "norc.wasm"):     # ITER-f: wasmtime (WASMTIME names the binary); the output equals the C legs'
        if w in built:
            runs.append(("%s %s wasmtime" % (name, w), subprocess.run(CAP + [os.environ.get("WASMTIME", "wasmtime"), "run", os.path.join(d, w)],
                                                                      capture_output=True, text=True, env=env, cwd=d), "wasm"))
    if "x.js" in built: runs.append(("%s x.js node" % name, node(d, "x.js", name, env), "js"))
    for tag, r, kind in runs:
        got = output(r)
        expect = want
        if kind == "js":
            got, expect = ["".join(l for l in x.splitlines(True) if not l.startswith(JS_ROUNDED)) for x in (got, want)]
        if r.returncode: t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[-600:]))
        elif got != expect:
            diff = [(x, y) for x, y in zip(got.splitlines(), expect.splitlines()) if x != y]
            t.fail("%s: output differs (%d/%d lines): %s" % (tag, len(got.splitlines()), len(expect.splitlines()), diff[:4]))
        elif kind == "san" and not any(l.startswith("FMN_STATS:") and " live 0 " in l for l in r.stderr.splitlines()):
            t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
        elif kind == "dropall" and not any(l.startswith("FMN_DROP_ALL:") and " 0 bad, 0 live " in l for l in r.stderr.splitlines()):
            t.fail("%s: the FMN_DROP_ALL check: %s" % (tag, r.stderr[-300:]))
        else: t.good(tag)


def report(binary, d, fname, env, flags):
    p = subprocess.run([binary, "make", "src/" + fname, *flags], cwd=d, env=env, capture_output=True, text=True)
    text = p.stdout + p.stderr
    if not text.strip():     # a crash prints nothing; a negative code is the signal that killed the compiler
        return p.returncode, "(no output, return code %d)" % p.returncode
    at = text.find("-- ")
    return p.returncode, text[at:] if at >= 0 else text


def reject(a, t, env, tmp, fname, title):
    name = os.path.splitext(fname)[0]
    d = os.path.join(tmp, "reject-" + name); project(d, [os.path.join(HERE, "reject", fname)])
    for flags in (["--output=x.c", "--rc"], ["--output=x.js"]):
        tag = "reject %s %s" % (fname, flags[0][len("--output=x"):])
        code, text = report(a.elm, d, fname, env, flags)
        if code == 0: t.fail(tag + ": compiled")
        elif title not in text: t.fail("%s: not %s: %s" % (tag, title, text[-900:]))
        else: t.good("%s: %s" % (tag, title))
    if fname.endswith(".elm") and a.ref and title != "MODULE NOT FOUND":
        d2 = os.path.join(tmp, "ref-" + name); project(d2, [os.path.join(HERE, "reject", fname)])
        _, want = report(a.ref, d2, fname, env, ["--output=x.js"])
        code, got = report(a.elm, d, fname, env, ["--output=x.js"])
        plain = lambda s: [l.rstrip() for l in s.splitlines() if l.strip()]
        w, g = plain(want), plain(got)
        extra = [l for l in g if l not in w]
        if [l for l in w if l not in g] or any(".fmn" not in l and "Ficc" not in l and "Firmiana" not in l for l in extra):
            t.fail("reject %s: not Elm's report (return code %d):\n%s" % (fname, code, got[-900:]))
        else: t.good("reject %s: Elm's report%s" % (fname, " and the Firmiana hint" if extra else ""))


def shadow(a, t, env, tmp):
    d = os.path.join(tmp, "shadow-iter")
    project(d, [os.path.join(HERE, "shadow", "iter", "src", f) for f in ("Iter.elm", "Main.fmn")])
    code, text = report(a.elm, d, "Main.fmn", env, ["--output=x.c", "--rc"])
    if code != 0 and "UNKNOWN OPERATOR" in text: t.good("shadow iter: the project's Iter wins, `..` is unknown")
    else: t.fail("shadow iter: %d %s" % (code, text[-900:]))
    runs_as(a, t, env, tmp, "vector", ("Vector.elm", "Main.fmn"), "own Vector: [1,2,3]\n")
    runs_as(a, t, env, tmp, "noimport", ("Ranges.fmn", "Main.fmn"), "no import: [1,2,3]\n")


def runs_as(a, t, env, tmp, which, files, want):
    d = os.path.join(tmp, "shadow-" + which)
    project(d, [os.path.join(HERE, "shadow", which, "src", f) for f in files])
    for out, flags in (("x.c", ["--rc"]), ("x.js", [])):
        if out == "x.js" and not a.js: continue
        code, text = report(a.elm, d, "Main.fmn", env, ["--output=" + out, *flags])
        if code != 0: t.fail("%s %s: %s" % (which, out, text[-900:])); continue
        if out == "x.c":
            b = subprocess.run(["gcc", *WARN, "-I", RT, "x.c", "-o", "x", "-lm"], cwd=d, capture_output=True, text=True, env=env)
            if b.returncode: t.fail(which + " gcc: " + b.stderr[-600:]); continue
            r = subprocess.run(CAP + ["./x"], capture_output=True, text=True, env=env, cwd=d)
        else:
            r = node(d, "x.js", "Main", env)
        got = output(r)
        if got == want: t.good("%s %s" % (which, out))
        else: t.fail("%s %s: %r %s" % (which, out, got, r.stderr[-300:]))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--js", action="store_true"); ap.add_argument("--ref", default=os.path.join(WS, "bin", "elm0193"))
    ap.add_argument("--golden", action="store_true"); ap.add_argument("--only")
    ap.add_argument("--no-wasm", action="store_true")     # ITER-f: skip the WASM leg (no wasi-sdk or wasmtime)
    a = ap.parse_args()
    a.elm, a.safe = os.path.abspath(a.elm), os.path.abspath(a.safe)
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)
    env = dict(os.environ, PATH=path, ELM_HOME=os.path.abspath(a.elm_home))
    only = a.only.split(",") if a.only else None
    t = Run()
    with tempfile.TemporaryDirectory(prefix="iter-") as tmp:
        for name in PROGRAMS:
            if only and name not in only: continue
            if a.golden: golden(a, t, env, tmp, name)
            else: program(a, t, env, tmp, name)
        if not a.golden:
            for fname, title in REJECTS:
                if only and os.path.splitext(fname)[0] not in only: continue
                reject(a, t, env, tmp, fname, title)
            if not only or "shadow" in only: shadow(a, t, env, tmp)
    print("iter: %d ok, %d failures" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__":
    sys.exit(main())
