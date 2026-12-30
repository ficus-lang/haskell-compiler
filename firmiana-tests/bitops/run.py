#!/usr/bin/env python3
"""BITOPS (packages planner rev 899/900): the bitwise operators `&&&`, `|||`, `^^^`, `<<<`, `>>>` of .fmn modules (overlay/Bits.elm).

Programs (src/*.fmn; expected/NAME.out):
  Ops      every operator on Int, Int64, Int8 to Int32 and Word8 to Word64, with shift counts at and above the width (the
           expected values are computed from Python's integers; Int stays within 2^53, exact on JavaScript)
  Groups   every grouping of rev 899: the levels and associativities, against comparisons and arithmetic, the operators as
           values (sections, folds) and in top level constants
  Members  a type with its own `and or xor shiftLeftBy shiftRightBy` (a bit set); generic functions, written and inferred, at it,
           at Int and at sized types; `n <<< 8` on Int8
  Where    `Int` has the attached functions where no module of the program writes an operator (module Generic)
Legs: --rc to C: gcc and clang -O2 -Wall -Wextra -pedantic (no diagnostics), gcc with ASan/UBSan and -DFMN_STATS (0 live objects);
without --rc: gcc; --target=wasm with and without --rc under wasmtime (--no-wasm: none); JavaScript under node. Each leg's output
must equal expected/NAME.out.
Rejects (reject/): each mixing error of rev 899 (INFIX PROBLEM), the missing attached function on Float and String, a `++` at the
level of `|||`, sizes that differ, and .elm modules (the operators are unknown to them, `import Bits` is not found).
Shadowing (shadow/): a module `Bits` of the project wins: its names are there (local, on C, WASM, JavaScript) and the operators
are not (clash).
Repl (REPL-BITS): `fmn repl` has the operators without an import, as a .fmn module: the expressions of src/Repl.fmn, a definition
that uses them and is called on a later line, and the same with `import Bits exposing (..)`, give the values of the compiled program
(expected/Repl.out); elm/core's `Bitwise` stays on 32 bits. In a project and outside one.
Programs run in a 4 GB cgroup, one at a time.

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--no-wasm] [--only a,b]
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
WS = os.path.abspath(os.path.join(REPO, ".."))
RT = os.path.join(REPO, "targets", "c")
PROGRAMS = ["Ops", "Groups", "Members", "Where", "Repl"]
REPL_EXPRS = ["6 &&& 3", "6 ||| 3", "6 ^^^ 3", "6 <<< 3", "48 >>> 3", "12884901900 &&& 12884901898", "6000000000 ||| 5",
              "6000000000 ^^^ 5000000001", "5 <<< 40", "6000000000000 >>> 8"]
REPL_DEF = ["mix a b = (a &&& b) ||| (a <<< 4)", "mix 6000000000 5000000001"]
REPL_BITWISE = ["import Bitwise", "Bitwise.and 6 3", "Bitwise.or 6000000000 5", "Bitwise.shiftLeftBy 40 5"]
BITWISE_WANT = [2, 1705032709, 1280]
HELPERS = {"Where": ["Generic"]}
REJECTS = [
    ("MixMulAnd.fmn", "You cannot mix (*) and (&&&) without parentheses"),
    ("MixAndMul.fmn", "You cannot mix (&&&) and (*) without parentheses"),
    ("MixIdivAnd.fmn", "You cannot mix (//) and (&&&) without parentheses"),
    ("MixAddXor.fmn", "You cannot mix (+) and (^^^) without parentheses"),
    ("MixXorSub.fmn", "You cannot mix (^^^) and (-) without parentheses"),
    ("MixPowShl.fmn", "You cannot mix (^) and (<<<) without parentheses"),
    ("MixShrPow.fmn", "You cannot mix (>>>) and (^) without parentheses"),
    ("FloatAnd.fmn", "The (&&&) operator needs a type that has an attached `and` function, and `Float` does not have one"),
    ("FloatShl.fmn", "The (<<<) operator needs a type that has an attached `shiftLeftBy` function, and `Float` does not have one"),
    ("StringOr.fmn", "The (|||) operator needs a type that has an attached `or` function, and `String` does not have one"),
    ("OrAppend.fmn", "TYPE MISMATCH"),
    ("Sizes.fmn", "The 2nd argument to (&&&) is not what I expect"),
    ("ElmAnd.elm", "I do not recognize the (&&&) operator"),
    ("ElmShl.elm", "I do not recognize the (<<<) operator"),
    ("ElmImport.elm", "MODULE NOT FOUND"),
]
CLASH = "I do not recognize the (&&&) operator"
LOCAL_OUT = 'project Bits: "42"\nInt and: "2"\nr: "42"\nr: "2"\n'
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
WARN = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off", "-O2"]
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized", "-DFMN_STATS"]
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5", "120"]


class Run:
    def __init__(self): self.ok = self.bad = 0
    def fail(self, msg): print("FAIL " + msg); self.bad += 1
    def good(self, msg): print("ok   " + msg); self.ok += 1


def project(d, files):
    os.makedirs(os.path.join(d, "src"), exist_ok=True)
    with open(os.path.join(d, "elm.json"), "w") as f: json.dump(ELM_JSON, f, indent=4)
    for f in files: shutil.copy(f, os.path.join(d, "src", os.path.basename(f)))


def compile_(a, env, d, src, out, flags=()):
    p = subprocess.run([a.safe, a.elm, "make", src, "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr


def output(r):
    lines = r.stdout.splitlines(True) + r.stderr.splitlines(True)     # (Elm's DEV mode notice of JavaScript is on stderr)
    return "".join(l for l in lines if not l.startswith(("FMN_STATS", "Compiled in DEV mode")))


def build_outputs(a, t, env, d, name, main, legs_c):
    """compile `main` to the C, WASM and JavaScript outputs and return the commands to run: (tag, command, needs stats)"""
    outs = [("rc.c", ["--rc"])] + ([("norc.c", [])] if legs_c else [])
    outs += [] if a.no_wasm else [("rc.wasm", ["--rc", "--target=wasm"])] + ([("norc.wasm", ["--target=wasm"])] if legs_c else [])
    outs += [("x.js", [])]
    built = set()
    for out, flags in outs:
        rc, text = compile_(a, env, d, "src/%s.fmn" % main, out, flags)
        if rc: t.fail("%s %s: compiler %s" % (name, out, text[-600:]))
        else: built.add(out)
    runs = []
    legs = [("rc.c", "gcc", WARN, False)]
    if legs_c: legs += [("rc.c", "clang", WARN, False), ("rc.c", "gcc", WARN + SAN, True), ("norc.c", "gcc", WARN, False)]
    for c, cc, flags, stats in legs:
        if c not in built: continue
        exe = os.path.join(d, "%s_%s%s" % (c[:-2], cc, "_san" if stats else ""))
        b = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, c), "-o", exe, "-lm"], capture_output=True, text=True, env=env)
        tag = "%s %s %s%s" % (name, c, cc, " san" if stats else "")
        if b.returncode or b.stderr: t.fail("%s: %s" % (tag, b.stderr[-600:]))
        else: runs.append((tag, [exe], stats))
    for w in ("rc.wasm", "norc.wasm"):
        if w in built: runs.append(("%s %s wasmtime" % (name, w), [os.environ.get("WASMTIME", "wasmtime"), "run", os.path.join(d, w)], False))
    if "x.js" in built:
        with open(os.path.join(d, "run.js"), "w") as f: f.write("require('./x.js').Elm.%s.init();\n" % main)
        runs.append(("%s x.js node" % name, ["node", os.path.join(d, "run.js")], False))
    return runs


def check(t, env, d, runs, want):
    for tag, cmd, stats in runs:
        r = subprocess.run(CAP + cmd, capture_output=True, text=True, env=env, cwd=d)
        got = output(r)
        if r.returncode: t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[-400:]))
        elif got != want:
            diff = [(g, w) for g, w in zip(got.splitlines(), want.splitlines()) if g != w]
            t.fail("%s: output differs: %s" % (tag, diff[:3] or got[:400]))
        elif stats and not any(l.startswith("FMN_STATS:") and " live 0 " in l for l in r.stderr.splitlines()):
            t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
        else: t.good(tag)


def program(a, t, env, tmp, name):
    d = os.path.join(tmp, name)
    project(d, [os.path.join(HERE, "src", m + ".fmn") for m in [name] + HELPERS.get(name, [])])
    want = open(os.path.join(HERE, "expected", name + ".out")).read()
    check(t, env, d, build_outputs(a, t, env, d, name, name, True), want)


def reject(a, t, env, tmp, fname, text, files=None, label=None):
    label = label or "reject " + fname
    d = os.path.join(tmp, label.replace(" ", "-"))
    project(d, files or [os.path.join(HERE, "reject", fname)])
    rc, out = compile_(a, env, d, "src/" + fname, "x.c", ["--rc"])
    if rc == 0: t.fail("%s: compiled" % label)
    elif " ".join(text.split()) not in " ".join(out.split()): t.fail("%s: not %r: %s" % (label, text, out[-600:]))
    else: t.good(label)


def shadow(a, t, env, tmp):
    local = os.path.join(HERE, "shadow", "local")
    d = os.path.join(tmp, "shadow-local")
    project(d, [os.path.join(local, "Main.fmn"), os.path.join(local, "Bits.fmn"), os.path.join(HERE, "src", "Generic.fmn")])
    check(t, env, d, build_outputs(a, t, env, d, "shadow local", "Main", False), LOCAL_OUT)
    clash = os.path.join(HERE, "shadow", "clash")
    reject(a, t, env, tmp, "Main.fmn", CLASH, [os.path.join(clash, "Main.fmn"), os.path.join(clash, "Bits.fmn")], "shadow clash")


def repl(a, t, env, tmp):
    want = [int(l.split()[1]) for l in open(os.path.join(HERE, "expected", "Repl.out"))]
    plain = REPL_EXPRS + REPL_DEF
    imported = ["import Bits exposing (..)"] + plain
    for where in ("project", "bare"):
        d = os.path.join(tmp, "repl-" + where)
        if where == "project": project(d, [])
        else: os.makedirs(d)
        for name, lines, values in (("no import", plain + REPL_BITWISE, want + BITWISE_WANT), ("import Bits", imported, want)):
            tag = "repl %s, %s" % (where, name)
            r = subprocess.run(CAP + [a.elm, "repl", "--no-colors"], cwd=d, env=env, input="".join(l + "\n" for l in lines),
                               capture_output=True, text=True)
            got = [int(v) for v in re.findall(r"(-?\d+) : (?:number|Int)\b", r.stdout)]
            if r.returncode or r.stderr or got != values:
                t.fail("%s: exit %d, values %r, not %r: %s" % (tag, r.returncode, got, values, (r.stderr or r.stdout)[-600:]))
            else: t.good(tag)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--no-wasm", action="store_true"); ap.add_argument("--only")
    a = ap.parse_args()
    a.elm = os.path.abspath(a.elm); a.safe = os.path.abspath(a.safe)
    only = set(a.only.split(",")) if a.only else None
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)     # W1: wasi clang first on PATH
    env = dict(os.environ, PATH=path, ELM_HOME=os.path.abspath(a.elm_home))
    tmp = tempfile.mkdtemp(prefix="bitops-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
    t = Run()
    for name in PROGRAMS:
        if not only or name in only: program(a, t, env, tmp, name)
    for fname, text in REJECTS:
        if not only or os.path.splitext(fname)[0] in only: reject(a, t, env, tmp, fname, text)
    if not only or "shadow" in only: shadow(a, t, env, tmp)
    if not only or "Repl" in only: repl(a, t, env, tmp)
    shutil.rmtree(tmp, ignore_errors=True)
    print("bitops: %d ok, %d failures" % (t.ok, t.bad))
    sys.exit(1 if t.bad else 0)


if __name__ == "__main__":
    main()
