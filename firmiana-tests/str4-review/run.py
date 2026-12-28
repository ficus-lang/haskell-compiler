#!/usr/bin/env python3
"""REV-4 (docs/notes/STR-4-REVIEW.md): the attack programs of the review of STR-4.

  python3 firmiana-tests/str4-review/run.py --elm B --elm-ref bin/elm0193 --elm-home H [--only Attack,..] [--fault NAME] [--wasm] [--keep DIR] [-j 2]

src/*.fmn (not Threads.fmn: threads.sh): the reference is Elm 0.19.3 under node. The C with STR-4 must print the same with gcc -O2, clang -O2,
clang ASan + UBSan without the pool, gcc FMN_DROP_ALL, TinyC, the MT runtime (clang -O1, and ASan) and WASM; so must the C of each switch
(FIRMIANA_NO_STRGROW, _PARAMS, _PARTS) and of --no-rc; 0 objects live.
--fault NAME (fuzz.FAULTS, or `all`): the fault is planted in the C with STR-4; some build of some program must then fail: `found` or `MISSED`.
Run it inside one memory-limited scope. Last line: `str4-review: N ok, M failures`."""
import argparse, concurrent.futures as cf, glob, os, re, shutil, sys, tempfile
import fuzz
from fuzz import CC, FAULTS, HERE, SAN, plant, sh

FULL = [("gcc", "gcc", ["-O2"]), ("clang", "clang", ["-O2"]), ("asan", "clang", ["-O1"] + SAN[1:]), ("drop", "gcc", ["-O1", "-DFMN_DROP_ALL"]), ("tcc", "tcc", [])]
QUICK = [FULL[4], ("asan", "clang", SAN), ("drop", "tcc", ["-DFMN_DROP_ALL"])]
SW = {"off": "FIRMIANA_NO_STRGROW", "p3": "FIRMIANA_NO_STRGROW_PARAMS", "p4": "FIRMIANA_NO_STRGROW_PARTS"}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-ref", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--only"); ap.add_argument("--fault"); ap.add_argument("--wasm", action="store_true"); ap.add_argument("-j", type=int, default=2); ap.add_argument("--keep")
    a = ap.parse_args(); elm = os.path.abspath(a.elm); ref = os.path.abspath(a.elm_ref)
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}; env["ELM_HOME"] = os.path.abspath(a.elm_home); env["ASAN_OPTIONS"] = "detect_leaks=1"
    if a.keep: os.makedirs(a.keep, exist_ok=True)
    tmp = tempfile.mkdtemp(prefix="run-", dir=a.keep or os.environ.get("TMPDIR")); count = [0, 0]
    names = a.only.split(",") if a.only else sorted(os.path.basename(p)[:-4] for p in glob.glob(HERE + "/src/*.fmn") if not p.endswith("Threads.fmn"))
    faults = [None] if not a.fault else sorted(FAULTS) if a.fault == "all" else a.fault.split(",")
    found = {f: [] for f in faults}

    def say(ok, what, detail=""):
        count[not ok] += 1
        if not ok: print("FAIL %s: %s" % (what, detail.replace("\n", " | ")[-700:]), flush=True)

    def make(d, name, tag):
        more = {SW[tag]: "1"} if tag in SW else {"FIRMIANA_MT": "1"} if tag == "mt" else {}
        rc, so, se = sh([elm, "make", "src/%s.fmn" % name, "--output=%s.c" % tag, "--no-rc" if tag == "norc" else "--rc"], 300, cwd=d, env=dict(env, **more))
        return rc, re.sub(r"(Verifying|Compiling|Success)[^\n]*", "", so + se)

    def run(d, src, what, cc, fl):
        exe = "./%s.%s" % (src[:-2], what)
        rc, so, se = sh([os.environ["WASI_SDK_PATH"] + "/bin/clang"] + CC + fl + [src, "-o", exe, "-lm", "-Wl,--stack-first", "-Wl,-z,stack-size=8388608"] if cc == "wasm" else [cc] + CC + fl + [src, "-o", exe, "-lm", "-lpthread"], 600, cwd=d)
        return (None, "", se) if rc else sh(["wasmtime", exe] if cc == "wasm" else [exe], 200, cwd=d, env=dict(env, ASAN_OPTIONS="detect_leaks=%d" % (not src.startswith("mt"))))

    def verdict(want, tag, what, rc, so, se):
        i = next((k for k, (x, y) in enumerate(zip(so.splitlines(), want.splitlines())) if x != y), None)
        live = tag in ("norc", "mt") or (re.search(r"0 bad, 0 live after the free", se) if what == "drop" else " live 0 " in se)
        return rc == 0 and so == want and bool(live), "exit %s, %s %s" % (rc, "" if so == want else "%d lines of %d" % (so.count("\n"), want.count("\n")) if i is None else "line %d: %s WANT %s" % (i, so.splitlines()[i][:200], want.splitlines()[i][:200]), "" if live and rc == 0 else se[-400:])

    for name in names:
        d = os.path.join(tmp, name); os.makedirs(d + "/src"); os.makedirs(d + "/ref/src"); text = open(HERE + "/src/%s.fmn" % name).read()
        for x in (d, d + "/ref"): shutil.copy(HERE + "/elm.json", x)
        open(d + "/src/%s.fmn" % name, "w").write(text); open(d + "/ref/src/%s.elm" % name, "w").write(text)
        rc, so, err = sh([ref, "make", "src/%s.elm" % name, "--output=m.js"], cwd=d + "/ref", env=env)
        if rc == 0: rc, want, err = sh(["node", "--stack-size=4000", "-e", "require('./m.js').Elm.%s.init()" % name], 300, cwd=d + "/ref", env=env)
        if rc != 0: say(False, name + " reference", "exit %s %s" % (rc, (so + err)[-600:])); continue
        want = "".join(l for l in want.splitlines(True) if not l.startswith("Compiled in DEV mode")); say(want != "", name + " prints something")
        jobs, texts = [], {}
        for tag in ["on"] + ([] if a.fault else ["off", "p3", "p4", "norc", "mt"]):
            rc, err = make(d, name, tag); say(rc == 0, "%s %s compiles" % (name, tag), err)
            if rc: continue
            c = open("%s/%s.c" % (d, tag)).read()
            if c in texts: continue
            texts[c] = tag
            builds = FULL + ([("wasm", "wasm", ["-O2"])] if a.wasm else []) if tag == "on" else [("clang", "clang", ["-O1"]), ("asan", "clang", ["-O1", "-D_POSIX_C_SOURCE=200809L"] + SAN[1:])] if tag == "mt" else [("gcc", "gcc", ["-O1"])]
            jobs += [(tag + ".c", tag, *b) for b in builds]
        if a.fault:
            jobs = []; c = open(d + "/on.c").read()
            for f in faults:
                c2 = plant(c, f, 0) if not f.startswith("call:") else None
                variants = [c2] if c2 else [plant(c, f, k) for k in range(6)] if f.startswith("call:") else []
                for k, v in enumerate(x for x in dict.fromkeys(variants) if x and x != c):
                    src = "f_%s_%d.c" % (f.replace(":", "_"), k); open(os.path.join(d, src), "w").write(v)
                    jobs += [(src, f, *b) for b in QUICK]
        with cf.ThreadPoolExecutor(a.j) as ex:
            for (src, tag, what, _, _), (rc, so, se) in zip(jobs, ex.map(lambda j: run(d, j[0], *j[2:]), jobs)):
                ok, det = verdict(want, tag, what, rc, so, se)
                if a.fault: found[tag].append((not ok, "%s %s %s: %s" % (name, src, what, det.replace("\n", " | ")[:160])))
                else: say(ok, "%s %s %s" % (name, tag, what), det)
    if a.fault:
        for f in faults:
            hits = [x for bad, x in found[f] if bad]
            say(bool(hits), "fault " + f, "MISSED in %d builds" % len(found[f]))
            print("%s %s: %d of %d builds fail%s" % ("found" if hits else "MISSED", f, len(hits), len(found[f]), "; " + hits[0] if hits else ""), flush=True)
    if not a.keep: shutil.rmtree(tmp, ignore_errors=True)
    print("str4-review: %d ok, %d failures" % tuple(count))
    return 1 if count[1] else 0


if __name__ == "__main__": sys.exit(main())
