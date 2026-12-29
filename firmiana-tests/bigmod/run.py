#!/usr/bin/env python3
"""PERF-big: compile time and memory on one large module (docs/PERF-BIG-NOTE.md).
One module with N annotated top level functions, each with a let, a lambda and a case (the generator of
tests/types/upstream2/perf/run.py).  Before the fix every let, lambda and case branch rebuilt the map of all names in scope
(Canonicalize.Environment.addLocals), so make was quadratic: N = 4000 took 6.4 s and 4.6 GB (JavaScript), 7.1 s (C), N = 8000
was killed at 10 GB.  After: 1.0 s and 0.9 GB, 2.0 s and 1.4 GB; N = 8000 1.5 s and 3.1 s.
Checks (N = 4000, `.elm` and `.fmn`, JavaScript and C output, every compile exits 0):
  time   at most 4.0 s (JavaScript) or 5.0 s (C), best of two runs: the unfixed compiler needs 6.4 s and 7.1 s, the fixed one a
         quarter or less of the bound on an idle machine, so the bound is crossed only by a return of quadratic growth and not
         by the load of other sessions (the night queue runs jobs at once; a pass needs one run under the bound)
  memory at most 2.5 GB peak resident (largest of the runs; unfixed 4.6 GB, fixed 1.4 GB): independent of load
  growth time(N = 4000) at most 3 times time(N = 1000) (JavaScript, best of two): linear growth gives about 1.5 with the
         fixed start-up cost, 4 at most; quadratic gives 7 and more
Usage: run.py --elm BIN [--elm-home DIR] [--size N]"""
import argparse, json, os, resource, shutil, subprocess, sys, tempfile, time

ap = argparse.ArgumentParser()
ap.add_argument("--elm", required=True)
ap.add_argument("--elm-home")
ap.add_argument("--size", type=int, default=4000)
a = ap.parse_args()
N = a.size
BOUND = {"js": 4.0, "c": 5.0}
RSS_MAX = 2.5 * 1024 * 1024        # KB
GROWTH = 3.0


def gen(n):
    L = ["module Main exposing (main)", "", "import Platform", ""]
    for i in range(n):
        L += ["f%d : Int -> Int" % i, "f%d x =" % i, "    let", "        y = x + %d" % i, "        g = \\z -> z + y", "    in",
              "    case y of", "        0 -> g 1", "        _ -> g (y + %d)" % (i % 7), ""]
    L += ["main : Program () Int ()", "main =",
          "    Platform.worker { init = \\_ -> ( f0 1 + f%d 2, Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }" % (n - 1), ""]
    return "\n".join(L)


ELMJSON = {"type": "application", "source-directories": ["."], "elm-version": "0.19.3",
           "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}},
           "test-dependencies": {"direct": {}, "indirect": {}}}
env = dict(os.environ, LC_ALL="C.UTF-8")
if a.elm_home:
    env["ELM_HOME"] = os.path.abspath(a.elm_home)
    env.pop("FIRMIANA_HOME", None)
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
cap = [CAPPED, "--user", "--scope", "--quiet", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]
bad = 0


def run(n, ext, out):
    """(rc, seconds, peak KB) of one make"""
    work = os.path.realpath(tempfile.mkdtemp(prefix="bigmod.", dir=os.environ.get("TMPDIR")))
    try:
        open(work + "/Main." + ext, "w").write(gen(n))
        json.dump(ELMJSON, open(work + "/elm.json", "w"))
        t = time.time()
        p = subprocess.Popen(cap + ["timeout", "300", os.path.abspath(a.elm), "make", "Main." + ext, "--output=" + out],
                             cwd=work, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        _, status, ru = os.wait4(p.pid, 0)
        return os.waitstatus_to_exitcode(status), time.time() - t, ru.ru_maxrss
    finally:
        shutil.rmtree(work, ignore_errors=True)


def best(n, ext, out):
    r1, r2 = run(n, ext, out), run(n, ext, out)
    return (max(r1[0], r2[0]), min(r1[1], r2[1]), max(r1[2], r2[2]))


def check(name, ok, text):
    global bad
    print(("ok   " if ok else "FAIL ") + name + ": " + text, flush=True)
    bad += 0 if ok else 1


for ext in ("elm", "fmn"):
    for kind, out in (("js", "main.js"), ("c", "main.c")):
        rc, sec, kb = best(N, ext, out)
        check("%s-%s" % (ext, kind), rc == 0 and sec <= BOUND[kind] and kb <= RSS_MAX,
              "N=%d exit %d, %.1f s (bound %.1f), %.2f GB (bound %.1f)" % (N, rc, sec, BOUND[kind], kb / 1048576.0, RSS_MAX / 1048576.0))
rc1, s1, _ = best(N // 4, "elm", "main.js")
rc4, s4, _ = best(N, "elm", "main.js")
check("growth", rc1 == 0 and rc4 == 0 and s4 <= GROWTH * s1, "time(N=%d) %.2f s, time(N=%d) %.2f s, ratio %.1f (bound %.1f)" % (N // 4, s1, N, s4, s4 / max(s1, 0.01), GROWTH))
print("bigmod: 5 checks, %d failed" % bad)
sys.exit(1 if bad else 0)
