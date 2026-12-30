#!/usr/bin/env python3
"""LAZY-1 (packages request 18, docs/LAZY-DESIGN.md): the memoized Lazy module of the core library (overlay/Lazy.elm, runtime/fmn_lazy.h).

Programs (src/*.fmn; the numbers are those of the design note's test list):
  Shared (1)        one cell held by a record, a list and a tuple, forced through each: the thunk runs once
  NeverForced (2)   cells never forced: no thunk runs, nothing leaks
  Values (3)        every class of value in a cell (scalars, String, Int8, record, tuple, custom type, Vector, Dict, function, a cell)
  SelfDirect (4)    a top-level cell whose thunk forces itself: the crash (exit 1)
  SelfTwo (4)       two top-level cells that force each other: the crash (exit 1)
  GlobalCycle (5)   top-level cells whose values hold the cells themselves: no leak (the test builds cut the cycle, fmn_lazy_sever)
  Holders (6)       temporary cells; cells in List, Dict, Vector
  Nested (7)        cells forced inside other cells' thunks: each thunk runs once (rev 454)
  EqShow (8)        Debug.toString is <function>; == of a cell with itself is True, of two cells the crash of == on functions
  Bridge (ITER-f)   LList over Lazy (overlay/LList.fmn): fromIter runs the steps only as far as the list is read, each once (the step logs);
                    two traversals share the cells; Skip, an empty iterator, a hand built list, zip, a round trip through Iter
  Bound             (packages request 20) 10^6 cells of a stream made inside its loop: with --js, node runs it under a 16 MB heap
Legs: --rc to C: gcc and clang -O2 -Wall -Wextra -pedantic (no diagnostics), gcc with ASan/UBSan and -DFMN_STATS (0 live objects),
gcc -DFMN_DROP_ALL (0 bad, 0 live); without --rc: gcc; --target=wasm with and without --rc under wasmtime (--no-wasm: none). Each
leg's output (stdout then stderr, FMN_STATS and FMN_DROP_ALL lines removed) and exit status must equal expected/NAME.out and the
status in CASES. With --js (LAZY-1b) the program is also built to JavaScript and run under node: the same output.
Rejects (8, reject/): a derived member over a Lazy field (CANNOT DERIVE), a port of a Lazy (PORT ERROR), compare (TYPE MISMATCH),
a .elm module importing Lazy (MODULE NOT FOUND, to C).
Shadowing (8, shadow/): a module Lazy of the project wins (it does not memoize: two thunk runs); a package that exposes Lazy
(turboMaCk/lazy-tree-with-zipper 3.4.1, installed into a private copy of ELM_HOME from the workspace's corpus/, offline) wins.
Test 9 of the note (two Concurrent processes force one cell) waits for T1c: pending, not run.
Programs run in a 4 GB cgroup, one at a time.

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--no-wasm] [--js] [--only a,b]
"""
import argparse, json, os, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
WS = os.path.abspath(os.path.join(REPO, ".."))
RT = os.path.join(REPO, "targets", "c")
CASES = [("Shared", 0), ("NeverForced", 0), ("Values", 0), ("SelfDirect", 1), ("SelfTwo", 1), ("GlobalCycle", 0), ("Holders", 0),
         ("Nested", 0), ("EqShow", 1), ("Bound", 0), ("Bridge", 0)]
HEAP_CAP = {"Bound": 16}     # MB of node's old space
REJECTS = [("DeriveLazy.fmn", "CANNOT DERIVE"), ("PortLazy.fmn", "PORT ERROR"), ("CompareLazy.fmn", "TYPE MISMATCH"),
           ("ElmImport.elm", "MODULE NOT FOUND")]
SHADOW_PKG = ("turboMaCk", "lazy-tree-with-zipper", "3.4.1")
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
WARN = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off", "-O2"]
SAN = ["-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g", "-DFMN_NO_POOL", "-Wno-maybe-uninitialized", "-DFMN_STATS"]
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5", "120"]


def project(d, files, elm_json=None):
    os.makedirs(os.path.join(d, "src"), exist_ok=True)
    if elm_json: shutil.copy(elm_json, os.path.join(d, "elm.json"))
    else:
        with open(os.path.join(d, "elm.json"), "w") as f: json.dump(ELM_JSON, f, indent=4)
    for f in files: shutil.copy(f, os.path.join(d, "src", os.path.basename(f)))


def native_env(home):
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)     # W1: wasi clang first on PATH
    return dict(os.environ, PATH=path, ELM_HOME=home)


def output(r):
    return "".join(l for l in r.stdout.splitlines(True) + r.stderr.splitlines(True) if not l.startswith(("FMN_STATS", "FMN_DROP_ALL")))


class Run:
    def __init__(self): self.ok = self.bad = 0
    def fail(self, msg): print("FAIL " + msg); self.bad += 1
    def good(self, msg): print("ok   " + msg); self.ok += 1


def program(a, t, env, tmp, name, status):
    want = open(os.path.join(HERE, "expected", name + ".out")).read()
    d = os.path.join(tmp, name); project(d, [os.path.join(HERE, "src", name + ".fmn")]); src = "src/%s.fmn" % name
    outs = [("rc.c", ["--rc"]), ("norc.c", [])] + ([] if a.no_wasm else [("rc.wasm", ["--rc", "--target=wasm"]), ("norc.wasm", ["--target=wasm"])])
    outs += [("x.js", [])] if a.js else []
    built = set()
    for out, flags in outs:
        p = subprocess.run([a.safe, a.elm, "make", src, "--output=" + out, *flags], cwd=d, env=env, capture_output=True, text=True)
        if p.returncode: t.fail("%s %s: compiler %s" % (name, out, (p.stdout + p.stderr)[-400:])); continue
        built.add(out)
    legs = [("rc.c", "gcc", WARN), ("rc.c", "clang", WARN), ("rc.c", "gcc", WARN + SAN), ("rc.c", "gcc", WARN + ["-DFMN_DROP_ALL"]), ("norc.c", "gcc", WARN)]
    runs = []
    for c, cc, flags in legs:
        if c not in built: continue
        kind = "san" if "-DFMN_STATS" in flags else "dropall" if "-DFMN_DROP_ALL" in flags else ""
        exe = os.path.join(d, "%s_%s%s" % (c[:-2], cc, "_" + kind if kind else ""))
        b = subprocess.run([cc, *flags, "-I", RT, os.path.join(d, c), "-o", exe, "-lm"], capture_output=True, text=True, env=env)
        tag = "%s %s %s%s" % (name, c, cc, " " + kind if kind else "")
        if b.returncode or b.stderr: t.fail("%s: %s" % (tag, b.stderr[-400:])); continue
        runs.append((tag, [exe], kind))
    for w in ("rc.wasm", "norc.wasm"):
        if w in built: runs.append(("%s %s wasmtime" % (name, w), [os.environ.get("WASMTIME", "wasmtime"), "run", os.path.join(d, w)], ""))
    if "x.js" in built:
        runner = os.path.join(d, "run.js")
        open(runner, "w").write("require('./x.js').Elm.%s.init();\n" % name)
        cap = ["--max-old-space-size=%d" % HEAP_CAP[name]] if name in HEAP_CAP else []
        runs.append(("%s x.js node" % name, ["node", *cap, runner], "js"))
    for tag, cmd, kind in runs:
        r = subprocess.run(CAP + cmd, capture_output=True, text=True, env=env, cwd=d)
        got = output(r)
        if kind == "js":       # node: an uncaught Error prints the stack after the message; the crash text is the first line
            got = js_output(r)
        if r.returncode != status: t.fail("%s: exit %d, expected %d: %s" % (tag, r.returncode, status, r.stderr[-400:]))
        elif got != want: t.fail("%s: output differs:\n%s" % (tag, got[:600]))
        elif kind == "san" and status == 0 and not any(l.startswith("FMN_STATS:") and " live 0 " in l for l in r.stderr.splitlines()):
            t.fail("%s: not 0 live objects at the end: %s" % (tag, r.stderr[-300:]))
        elif kind == "dropall" and status == 0 and not any(l.startswith("FMN_DROP_ALL:") and " 0 bad, 0 live " in l for l in r.stderr.splitlines()):
            t.fail("%s: the FMN_DROP_ALL check: %s" % (tag, r.stderr[-300:]))
        else: t.good(tag)


def js_output(r):
    # Elm's development build prints a notice on the console; an uncaught Error prints node's frame line, the message and the stack
    out = [l for l in r.stdout.splitlines(True) if not l.startswith("Compiled in DEV mode")]
    err = r.stderr.splitlines(True)
    msg = []
    for i, l in enumerate(err):
        if l.startswith("Error: "):
            msg = [l[len("Error: "):]]
            for m in err[i + 1:]:
                if m.lstrip().startswith("at "): break
                msg.append(m)
            break
    return "".join(out + msg)


def reject(a, t, env, tmp, fname, title):
    name = os.path.splitext(fname)[0]
    d = os.path.join(tmp, "reject-" + name); project(d, [os.path.join(HERE, "reject", fname)])
    p = subprocess.run([a.safe, a.elm, "make", "src/" + fname, "--output=x.c", "--rc"], cwd=d, env=env, capture_output=True, text=True)
    text = p.stdout + p.stderr
    if p.returncode == 0: t.fail("reject %s: compiled" % fname)
    elif title not in text: t.fail("reject %s: not %s: %s" % (fname, title, text[-400:]))
    else: t.good("reject %s: %s" % (fname, title))


def shadow(a, t, env, tmp, which, want):
    d = os.path.join(tmp, "shadow-" + which)
    base = os.path.join(HERE, "shadow", which)
    project(d, [os.path.join(base, "src", f) for f in sorted(os.listdir(os.path.join(base, "src")))],
            os.path.join(base, "elm.json") if os.path.exists(os.path.join(base, "elm.json")) else None)
    e = dict(env)
    if which == "package":
        home = os.path.join(tmp, "home-package")
        shutil.copytree(env["ELM_HOME"], home, symlinks=True)
        user, pkg, ver = SHADOW_PKG
        src = os.path.join(WS, "corpus", "pkgs", user, pkg)
        dst = os.path.join(home, "0.19.3", "packages", user, pkg, ver)
        if not os.path.isdir(src): t.fail("shadow package: no %s in the workspace corpus" % src); return
        if json.load(open(os.path.join(src, "elm.json"))).get("version") != ver: t.fail("shadow package: the corpus copy is not %s" % ver); return
        os.makedirs(dst, exist_ok=True)
        shutil.copy(os.path.join(src, "elm.json"), dst); shutil.copytree(os.path.join(src, "src"), os.path.join(dst, "src"))
        e["ELM_HOME"] = home
    p = subprocess.run([a.safe, a.elm, "make", "src/Main.fmn", "--output=x.c", "--rc"], cwd=d, env=e, capture_output=True, text=True)
    if p.returncode: t.fail("shadow %s: compiler %s" % (which, (p.stdout + p.stderr)[-400:])); return
    exe = os.path.join(d, "x")
    # the module rule is what is tested here, not the C of the package: no warning flags (the package's C draws a gcc -O2
    # -Wall note on a static closure, pre-existing: elmficHead emits the same C)
    b = subprocess.run(["gcc", "-std=c99", "-O1", "-ffp-contract=off", "-DFMN_STATS", "-I", RT, os.path.join(d, "x.c"), "-o", exe, "-lm"], capture_output=True, text=True, env=e)
    if b.returncode: t.fail("shadow %s: gcc %s" % (which, b.stderr[-400:])); return
    r = subprocess.run(CAP + [exe], capture_output=True, text=True, env=e)
    got = output(r)
    if r.returncode or got != want: t.fail("shadow %s: exit %d, output %r, want %r" % (which, r.returncode, got, want))
    else: t.good("shadow %s: %s" % (which, got.strip().replace("\n", " / ")))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--no-wasm", action="store_true"); ap.add_argument("--js", action="store_true"); ap.add_argument("--only")
    a = ap.parse_args()
    a.elm = os.path.abspath(a.elm); a.safe = os.path.abspath(a.safe)
    only = set(a.only.split(",")) if a.only else None
    env = native_env(os.path.abspath(a.elm_home))
    tmp = tempfile.mkdtemp(prefix="lazy1-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
    t = Run()
    for name, status in CASES:
        if not only or name in only: program(a, t, env, tmp, name, status)
    for fname, title in REJECTS:
        if not only or os.path.splitext(fname)[0] in only: reject(a, t, env, tmp, fname, title)
    if not only or "local" in only: shadow(a, t, env, tmp, "local", "project thunk: 21\nproject thunk: 21\nproject Lazy: 42\n")
    if not only or "package" in only: shadow(a, t, env, tmp, "package", "package Lazy: 42\n")
    print("pending: test 9 (two Concurrent processes force one cell) waits for T1c")
    shutil.rmtree(tmp, ignore_errors=True)
    print("lazy1: %d ok, %d failures" % (t.ok, t.bad))
    sys.exit(1 if t.bad else 0)


if __name__ == "__main__":
    main()
