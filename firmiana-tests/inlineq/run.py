#!/usr/bin/env python3
"""INLINE-q (Firmiana.Mono.Quiet): rule (T) of Firmiana.Mono.Inline evaluates `e2` of `case (e1, e2) of (A, x) -> ..; _ -> d` only when
`e1` matches, so `e2` must be quiet. A function passed as a value used to count as quiet: `String.map loud s` (QMap), a parameter
`h` in `String.map h s` (QLocal), `String.foldl count 0 s` (QFold), `identity >> loud` (QCompose), `Debug.todo` in the mapped function
(QTodo), `==` on two different functions (QEq); the --rc build dropped their output or crash. QAlias, QList (never affected) and
QQuiet (a quiet `e2`, still skipped) are controls.

FIX-samename (Firmiana.Mono.Inline `keepApart`, the C names in Firmiana.Mono.CGen.Base): rule (A) makes `let`s of pattern variables, which keep
their source names. SameSibling: one name in several `case`s next to each other (was: gcc refuses the C). SameInner: a name that the
scrutinee and the branches both bind (was: `int64_t v_r = v_r;`, silently wrong). SameRandom: a module of fuzz.py. SameFmn: a .fmn
module (golden from elm/SameFmn.elm). SameAlias: an unused alias of a record variable (was: refused by the count check).

Programs src/*.elm (plain Elm), SameFmn.fmn; expected outputs from Elm 0.19.3 (--golden): stdout and, for a program that crashes, one line
`CRASH: <key>` (the user message of a Debug.todo, else the first line of the error) that the build's stderr must give too.
Legs: --rc and --no-rc with gcc -O2 -Wall -Wextra -pedantic, --rc with gcc ASan/UBSan (0 live objects, not for the crashes), the Same* ones also clang; QMap
and QTodo also `make --target=wasm --rc` on wasmtime (skipped when WASI_SDK_PATH is not set).

usage: run.py --elm BIN --elm-home DIR [--ref ELM0193] [--golden] [--only a,b]
"""
import argparse, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "iter"))
from run import CAP, RT, SAN, WARN, WS, Run, node, project      # noqa: E402

NAMES = ["QMap", "QLocal", "QFold", "QCompose", "QTodo", "QEq", "QAlias", "QList", "QQuiet", "SameSibling", "SameInner", "SameAlias", "SameRandom", "SameFmn"]
CLANG = ["SameSibling", "SameInner", "SameAlias", "SameRandom", "SameFmn"]
UNUSED = ["SameAlias", "SameRandom"]      # a `let` the program does not use is a C variable nobody reads
CRASHES = ["QTodo", "QEq"]
WASM = ["QMap", "QTodo"]
NOISE = ("FMN_STATS", "FMN_DROP_ALL", "Compiled in DEV mode")


def crash_key_js(err):
    """the message of the uncaught Error node prints (between `Error: ` and the stack)"""
    ls = err.splitlines()
    i = next((k for k, l in enumerate(ls) if l.startswith("Error: ")), None)
    if i is None: return "?"
    rest = ls[i + 1:]
    body = [ls[i][len("Error: "):]] + rest[: next((k for k, l in enumerate(rest) if l.startswith("    at ")), len(rest))]
    if body[0].startswith("TODO in module"):
        return "TODO: " + "\n".join(body[2:]).strip()
    return body[0]


def crash_key_c(err):
    ls = [l for l in err.splitlines() if not l.startswith(NOISE)]
    if not ls: return "?"
    if ls[0] == "TODO": return "TODO: " + "\n".join(ls[2:]).strip()
    return ls[0]


def source(name):
    f = os.path.join(HERE, "src", name + ".elm")
    return f if os.path.exists(f) else f[:-4] + ".fmn"


def golden(a, t, env, tmp, name):
    d = os.path.join(tmp, "golden-" + name)
    twin = os.path.join(HERE, "elm", name + ".elm")
    project(d, [twin if os.path.exists(twin) else source(name)])
    p = subprocess.run([a.ref, "make", "src/%s.elm" % name, "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: t.fail("golden %s: elm: %s" % (name, (p.stdout + p.stderr)[-1500:])); return
    r = node(d, "x.js", name, env)
    out = "".join(l for l in r.stdout.splitlines(True) if not l.startswith(NOISE))
    if name in CRASHES:
        if r.returncode == 0: t.fail("golden %s: Elm did not crash" % name); return
        out += "CRASH: %s\n" % crash_key_js(r.stderr)
    elif r.returncode: t.fail("golden %s: node: %s" % (name, r.stderr[-600:])); return
    open(os.path.join(HERE, "expected", name + ".out"), "w").write(out)
    t.good("golden %s written" % name)


def check(t, tag, r, crash, want, san=False):
    got = "".join(l for l in r.stdout.splitlines(True) if not l.startswith(NOISE))
    if crash: got += "CRASH: %s\n" % crash_key_c(r.stderr)
    if crash != (r.returncode != 0): t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[-600:]))
    elif got != want: t.fail("%s: output differs:\n--- got\n%s--- want\n%s" % (tag, got, want))
    elif san and not crash and not any(l.startswith("FMN_STATS:") and " live 0 " in l for l in r.stderr.splitlines()):
        t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
    else: t.good(tag)


def program(a, t, env, tmp, name):
    want = open(os.path.join(HERE, "expected", name + ".out")).read()
    crash = name in CRASHES
    d = os.path.join(tmp, name)
    src = source(name); rel = "src/" + os.path.basename(src)
    project(d, [src])
    for mode in ("--rc", "--no-rc"):
        c = os.path.join(d, name + mode + ".c")
        p = subprocess.run([a.elm, "make", rel, "--output=" + c, mode], cwd=d, env=env, capture_output=True, text=True)
        if p.returncode: t.fail("%s %s: compiler: %s" % (name, mode, (p.stdout + p.stderr)[-1500:])); continue
        for cc, kind, flags in ([("gcc", "", WARN)] + ([("gcc", "san", WARN + SAN)] if mode == "--rc" else []) + ([("clang", "", WARN)] if name in CLANG else [])):
            tag = "%s %s %s%s" % (name, mode, cc, " " + kind if kind else "")
            exe = c[:-2] + kind
            if name in UNUSED: flags = flags + ["-Wno-unused-variable"]
            b = subprocess.run([cc, *flags, "-I", RT, c, "-o", exe, "-lm"], capture_output=True, text=True)
            if b.returncode or b.stderr: t.fail("%s: %s" % (tag, b.stderr[-600:])); continue
            check(t, tag, subprocess.run(CAP + [exe], capture_output=True, text=True, cwd=d), crash, want, kind == "san")
    if name not in WASM: return
    tag = "%s --rc wasm" % name
    if not os.environ.get("WASI_SDK_PATH"): print("SKIP %s (WASI_SDK_PATH is not set)" % tag); return
    w = os.path.join(d, name + ".wasm")
    p = subprocess.run([a.elm, "make", rel, "--target=wasm", "--output=" + w, "--rc"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: t.fail("%s: compiler: %s" % (tag, (p.stdout + p.stderr)[-1500:])); return
    check(t, tag, subprocess.run(CAP + ["wasmtime", "run", w], capture_output=True, text=True, cwd=d), crash, want)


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
    with tempfile.TemporaryDirectory(prefix="inlineq-", dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        for name in names:
            if a.golden: golden(a, t, env, tmp, name)
            else: program(a, t, env, tmp, name)
    print("inlineq: %d ok, %d failures" % (t.ok, t.bad))
    return 1 if t.bad else 0


if __name__ == "__main__":
    sys.exit(main())
