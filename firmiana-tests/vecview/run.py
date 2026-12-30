#!/usr/bin/env python3
"""H22-8: the module Vector.Words: toWord64s, fromWord64s and countBits (overlay/Vector/Words.elm, runtime/fmn_vector_view.h and .js,
Firmiana.Mono.VecView). Gate step `vecview`.

src/VecView.fmn checks itself on every line (expected/VecView.out is all "ok"): odd and even byte lengths, a vector with one owner and a
shared one, the way back, a push after it, clamped lengths, garbage past a slice in place, countBits of bytes, words, Int, Bool, Word16.
Legs, each output equal to the expected: --rc to C with gcc and clang -O2 -Wall -Wextra -pedantic (no diagnostics), gcc with ASan/UBSan
and -DFMN_STATS (0 live objects), FIRMIANA_NO_VECVIEW=1 (the views always copy: more vec_copy than by default, the same output); without
--rc with gcc; TinyC with and without --rc; --target=wasm with and without --rc under wasmtime (--no-wasm: none); JavaScript under node.
The C calls the views with inplace 1 (0 under FIRMIANA_NO_VECVIEW=1); src/NoView.fmn (a Vector, no view) has no view runtime in its C and
no view chunk in its JavaScript, and its .mono lists no module Vector.Words, Word8 or Word64 (H22-8-FIX: the views once added two modules to
every program). Programs run in a 4 GB cgroup, one at a time.

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--no-wasm]
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
WS = os.path.abspath(os.path.join(REPO, ".."))
RT = os.path.join(REPO, "targets", "c")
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
    def test(self, cond, msg, why=""):
        if cond: self.good(msg)
        else: self.fail(msg + (": " + why if why else ""))


def compile_(a, env, d, src, out, flags=()):
    p = subprocess.run([a.safe, a.elm, "make", src, "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True)
    return p.returncode, p.stdout + p.stderr


def output(r):
    lines = r.stdout.splitlines(True) + r.stderr.splitlines(True)
    return "".join(l for l in lines if not l.startswith(("FMN_STATS", "Compiled in DEV mode")))


def stat(text, name):
    m = re.search(r"FMN_STATS:.* %s (\d+)" % name, text)
    return int(m.group(1)) if m else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--no-wasm", action="store_true")
    a = ap.parse_args()
    a.elm = os.path.abspath(a.elm); a.safe = os.path.abspath(a.safe)
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)     # W1: wasi clang first on PATH
    env = dict(os.environ, PATH=path, ELM_HOME=os.path.abspath(a.elm_home))
    env.pop("FIRMIANA_NO_VECVIEW", None)
    off = dict(env, FIRMIANA_NO_VECVIEW="1")
    tmp = tempfile.mkdtemp(prefix="vecview-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
    t = Run()
    d = os.path.join(tmp, "p")
    os.makedirs(os.path.join(d, "src"))
    with open(os.path.join(d, "elm.json"), "w") as f: json.dump(ELM_JSON, f, indent=4)
    for m in ("VecView", "NoView"): shutil.copy(os.path.join(HERE, "src", m + ".fmn"), os.path.join(d, "src"))
    want = open(os.path.join(HERE, "expected", "VecView.out")).read()
    outs = [("rc.c", ["--rc"], env), ("norc.c", [], env), ("off.c", ["--rc"], off), ("x.js", [], env)]
    if not a.no_wasm: outs += [("rc.wasm", ["--rc", "--target=wasm"], env), ("norc.wasm", ["--target=wasm"], env)]
    built = set()
    for out, flags, e in outs:
        rc, text = compile_(a, e, d, "src/VecView.fmn", out, flags)
        if rc: t.fail("VecView %s: compiler %s" % (out, text[-600:]))
        else: built.add(out)
    def ctext(f): return open(os.path.join(d, f)).read() if f in built else ""
    calls = lambda s: re.findall(r"= fmn_vector_view_(words|bytes)\([^;]*, ([01])\);", s)
    t.test(calls(ctext("rc.c")) and all(x == "1" for _, x in calls(ctext("rc.c"))), "C: the views are called with inplace 1")
    t.test(calls(ctext("off.c")) and all(x == "0" for _, x in calls(ctext("off.c"))), "C, FIRMIANA_NO_VECVIEW=1: with inplace 0")
    t.test("_FmnVec_any_toWord64s" in ctext("x.js") and "_FmnVec_view_pop8" in ctext("x.js"), "JavaScript: the view chunk and kernels")
    for out, flags in (("noview.c", ["--rc"]), ("noview.js", [])):
        rc, text = compile_(a, env, d, "src/NoView.fmn", out, flags)
        if rc: t.fail("NoView %s: compiler %s" % (out, text[-600:]))
        else: t.test("FMN_VECTOR_VIEW_H" not in open(os.path.join(d, out)).read() and "FmnVec_view" not in open(os.path.join(d, out)).read(),
                     "NoView %s: no view runtime" % out)
    rc, text = compile_(a, env, d, "src/NoView.fmn", "noview.mono", [])
    if rc: t.fail("NoView noview.mono: compiler %s" % text[-600:])
    else:
        mono = open(os.path.join(d, "noview.mono")).read()
        extra = sorted(set(re.findall(r"author/project:(Vector\.Words|Word8|Word64)\.", mono)))
        t.test(not extra, "NoView .mono: no module of the views (%s)" % (", ".join(extra) or "none"))
    runs = []
    tcc = shutil.which("tcc")
    legs = [("rc.c", "gcc", WARN, False), ("rc.c", "clang", WARN, False), ("rc.c", "gcc", WARN + SAN, True), ("norc.c", "gcc", WARN, False),
            ("off.c", "gcc", WARN + ["-DFMN_STATS"], True)]
    if tcc: legs += [("rc.c", "tcc", ["-std=c99", "-ffp-contract=off", "-O2"], False), ("norc.c", "tcc", ["-std=c99", "-ffp-contract=off", "-O2"], False)]
    else: print("skip tcc (not found)")
    for c, cc, flags, stats in legs:
        if c not in built: continue
        exe = os.path.join(d, "%s_%s%s" % (c[:-2], cc, "_stats" if stats else ""))
        b = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, c), "-o", exe, "-lm"], capture_output=True, text=True, env=env)
        tag = "VecView %s %s%s" % (c, cc, " " + " ".join(f for f in flags if f.startswith("-fsan") or f == "-DFMN_STATS") if stats else "")
        if b.returncode or (b.stderr and cc != "tcc"): t.fail("%s: %s" % (tag, b.stderr[-600:]))
        else: runs.append((tag, [exe], stats))
    for w in ("rc.wasm", "norc.wasm"):
        if w in built: runs.append(("VecView %s wasmtime" % w, [os.environ.get("WASMTIME", "wasmtime"), "run", os.path.join(d, w)], False))
    if "x.js" in built:
        with open(os.path.join(d, "run.js"), "w") as f: f.write("require('./x.js').Elm.VecView.init();\n")
        runs.append(("VecView x.js node", ["node", os.path.join(d, "run.js")], False))
    copies = {}
    for tag, cmd, stats in runs:
        r = subprocess.run(CAP + cmd, capture_output=True, text=True, env=env, cwd=d)
        got = output(r)
        if r.returncode: t.fail("%s: exit %d: %s" % (tag, r.returncode, r.stderr[-400:]))
        elif got != want:
            diff = [(g, w) for g, w in zip(got.splitlines(), want.splitlines()) if g != w]
            t.fail("%s: output differs: %s" % (tag, diff[:3] or got[:400]))
        elif stats and stat(r.stderr, "live") != 0:
            t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
        else:
            t.good(tag)
            if stats: copies["off" if "off.c" in tag else "on"] = stat(r.stderr, "vec_copy")
    if len(copies) == 2:
        t.test(copies["off"] > copies["on"], "FIRMIANA_NO_VECVIEW=1 copies more (vec_copy %s, by default %s)" % (copies["off"], copies["on"]))
    shutil.rmtree(tmp, ignore_errors=True)
    print("vecview: %d ok, %d failures" % (t.ok, t.bad))
    sys.exit(1 if t.bad else 0)


if __name__ == "__main__":
    main()
