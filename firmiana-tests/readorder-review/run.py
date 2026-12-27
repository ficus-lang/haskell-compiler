#!/usr/bin/env python3
"""REV-2 (docs/notes/READORDER-REVIEW.md): the programs of the review of READ-ORDER, VEC-REC and NEST-1.

  python3 firmiana-tests/readorder-review/run.py --elm B --elm-ref bin/elm0193 --elm-home H [--only Alias,..] [--quick] [--wasm] [-j 2] [--keep DIR]

The reference is Elm 0.19.3 under node with firmiana-tests/vecshim (loops call themselves through `identity` there: `TAIL(`); for a program with
`REFERENCE: OFF` in it, the C with every switch off, gcc -O1. The C with the passes: gcc -O2, clang -O2, gcc ASan + UBSan, FMN_DROP_ALL, FMN_CHECK
(and WASM); the C with each switch off: gcc -O1. The same output, 0 objects live. `CRASH`: the program must end with an error, after the same lines.
findings/*.fmn, if any: programs of open findings with a line `-- SAYS: ` and the error, `open` or `gone`; no failures. Run it inside one memory-limited scope.
Last line: `readorder-review: N ok, M failures`."""
import argparse, concurrent.futures as cf, glob, os, re, shutil, sys, tempfile
import fuzz
from fuzz import CC, HERE, SAN, SW, sh

FULL = [("gcc", "gcc", ["-O2"]), ("clang", "clang", ["-O2"]), ("asan", "clang", SAN), ("dropall", "gcc", ["-O1", "-DFMN_DROP_ALL"]), ("check", "gcc", ["-O1", "-DFMN_CHECK"])]


def plain(text):
    """Debug.toString of the shim's Vector, `Vector (Array.fromList [..])`, as Firmiana prints it: `Vector.fromList [..]`"""
    mark = "Vector (Array.fromList"
    while mark in text:
        i = text.index(mark); k = i + len(mark); depth = 1; quoted = False
        while depth:
            c = text[k]
            if c == '"': quoted = not quoted
            elif not quoted: depth += (c == "(") - (c == ")")
            k += 1
        text = text[:i] + "Vector.fromList" + text[i + len(mark):k - 1] + text[k:]
    return text


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-ref", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--only"); ap.add_argument("--quick", action="store_true"); ap.add_argument("--wasm", action="store_true"); ap.add_argument("-j", type=int, default=2); ap.add_argument("--keep")
    a = ap.parse_args(); elm = os.path.abspath(a.elm); ref = os.path.abspath(a.elm_ref)
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}; env["ELM_HOME"] = os.path.abspath(a.elm_home); env["ASAN_OPTIONS"] = "detect_leaks=1"
    if a.keep: os.makedirs(a.keep, exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="run-", dir=a.keep or os.environ.get("TMPDIR")); count = [0, 0]
    names = [n for n in a.only.split(",") if n != "findings"] if a.only else sorted(os.path.basename(p)[:-4] for p in glob.glob(HERE + "/src/*.*") if not p.endswith(".in"))

    def say(ok, what, detail=""):
        count[not ok] += 1
        if not ok: print("FAIL %s: %s" % (what, detail.replace("\n", " | ")[-700:]), flush=True)

    def project(name, src):
        d = os.path.join(tmp, name); os.makedirs(d + "/src"); os.makedirs(d + "/ref/src"); text = open(src).read()
        for x in (d, d + "/ref"): shutil.copy(HERE + "/elm.json", x)
        shutil.copy(os.path.join(HERE, "..", "vecshim", "Vector.elm"), d + "/ref/src")
        open(d + "/src/" + os.path.basename(src), "w").write(text.replace("TAIL(", "(")); open(d + "/ref/src/%s.elm" % name, "w").write(text.replace("TAIL(", "identity ("))
        return d, text

    def make(d, name, tag, ext):
        more = {"FIRMIANA_" + s: "1" for s in (SW[:-1] if tag == "ALL" else [tag] if tag in SW else [])}
        rc, so, se = sh([elm, "make", "src/" + name + ext, "--output=%s.c" % tag, "--no-rc" if tag == "norc" else "--rc"], cwd=d, env=dict(env, **more))
        return rc, re.sub(r"(Verifying|Compiling|Success)[^\n]*", "", so + se)

    def run(d, tag, what, cc, fl, ins):
        exe = "./%s.%s" % (tag, what)
        rc, so, se = sh([os.environ["WASI_SDK_PATH"] + "/bin/clang"] + CC + fl + [tag + ".c", "-o", exe, "-lm", "-Wl,-z,stack-size=8388608"] if cc == "wasm" else [cc] + CC + fl + [tag + ".c", "-o", exe, "-lm", "-lpthread"], cwd=d)
        return (None, "", se) if rc else sh(["wasmtime", exe] if cc == "wasm" else [exe], 100, cwd=d, env=dict(env, **ins))

    for name in names:
        d, text = project(name, next(p for p in glob.glob(HERE + "/src/%s.*" % name) if not p.endswith(".in"))); crash = "CRASH" in text; ext = ".elm" if os.path.exists(d + "/src/%s.elm" % name) else ".fmn"; f = HERE + "/src/%s.in" % name; ins = {"FMN_PORTS_IN": f} if os.path.exists(f) else {}
        rc, err = make(d, name, "ALL", ext)
        if rc: say(False, name + " ALL compiles", err); continue
        if "REFERENCE: OFF" in text: rc, want, err = run(d, "ALL", "ref", "gcc", ["-O1"], ins)
        else:
            rc, so, err = sh([ref, "make", "src/%s.elm" % name, "--output=m.js"], cwd=d + "/ref", env=env)
            if rc == 0: rc, want, err = sh(["node", os.path.join(HERE, "..", "effects2", "ref", "run.js"), d + "/ref/m.js", name] if ins else ["node", "--stack-size=900", "-e", "require('./m.js').Elm.%s.init()" % name], cwd=d + "/ref", env=dict(env, **ins))
        if (rc != 0) != crash: say(False, name + " reference", "exit %s %s" % (rc, err)); continue
        want = "".join(l for l in want.splitlines(True) if not l.startswith("Compiled in DEV mode")); want = plain(want); say(want != "", name + " prints something")
        jobs, texts = [], {}
        for tag in ["on", "ALL"] + SW[:-1] + ["norc"]:
            rc, err = make(d, name, tag, ext); say(rc == 0, "%s %s compiles" % (name, tag), err)
            if rc: continue
            c = open("%s/%s.c" % (d, tag)).read()
            if c in texts: continue
            texts[c] = tag
            builds = (FULL[1:3] if a.quick else FULL) + ([("wasm", "wasm", ["-O2"])] if a.wasm and not ins else []) if tag == "on" else [("gcc", "gcc", ["-O1"])]
            jobs += [(tag, *b) for b in builds]
        with cf.ThreadPoolExecutor(a.j) as ex:
            for (tag, what, _, _), (rc, so, se) in zip(jobs, ex.map(lambda j: run(d, *j, ins), jobs)):
                i = next((k for k, (x, y) in enumerate(zip(so.splitlines(), want.splitlines())) if x != y), None)
                live = crash or tag == "norc" or (re.search(r"0 bad, 0 live after the free", se) if what == "dropall" else " live 0 " in se)
                say(rc is not None and (rc != 0) == crash and so == want and bool(live), "%s %s %s" % (name, tag, what), "exit %s, %s %s" % (rc, "" if so == want else "%d lines of %d" % (so.count("\n"), want.count("\n")) if i is None else "line %d: %s WANT %s" % (i, so.splitlines()[i][:160], want.splitlines()[i][:160]), "" if live else se[-300:]))
    if not a.only or a.only == "findings":
        for p in sorted(glob.glob(HERE + "/findings/*.fmn")):
            name = os.path.basename(p)[:-4]; d, text = project(name, p); rc, err = make(d, name, "on", ".fmn"); m = re.search(r"^-- SAYS: (.*)$", text, re.M)
            print("%s %s: %s" % ("open" if rc and m[1] in err else "gone", name, m[1]), flush=True)
    if not a.keep: shutil.rmtree(tmp, ignore_errors=True)
    print("readorder-review: %d ok, %d failures" % tuple(count))
    return 1 if count[1] else 0


if __name__ == "__main__": sys.exit(main())
