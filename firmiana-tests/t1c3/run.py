#!/usr/bin/env python3
"""T1c-3 (docs/notes/T1C-3.md): the workers of MT programs (FMN_WORKERS=N), real time (FMN_TIME forces N=0).

Every case (the ten of firmiana-tests/t1a, firmiana-tests/t1c2/src, firmiana-tests/t1c3/src) is compiled MT, --rc and --no-rc, built once per
flavour, and run under the memory cap (systemd-run, MemoryMax=4G), one program at a time:
  - reference: the O2 build with FMN_WORKERS=0 (every domain on the loop thread, T1a's order), real time; for the t1a cases it must
    equal t1a's expected file (made under FMN_TIME);
  - N = 1, 2, 8 (--runs times each, default 20), O2: exit code = the reference's, stdout = the reference's (exact) for the cases whose
    output does not depend on the interleaving of domains; for the cases in INTERLEAVED (several domains log, in an order the threads
    decide) the same lines in some order (no line torn or lost); FMN_STATS live 0;
  - seeded shuffle: FMN_SCHED_SEED 1..5 with N = 2 and 8, the same checks;
  - ASan+UBSan (no pool), FMN_CHECK (owner faults 0) and ThreadSanitizer (gcc; no report) builds, N = 8 and N = 2, --san-runs each;
  - --no-rc: N = 8, 5 runs, the same output checks;
  - speed-up: T1c3Work with N = 1 and N = 8, the median wall time of 3 runs each (reported, not gated).

  python3 firmiana-tests/t1c3/run.py --elm B --elm-home H [--runs 20] [--san-runs 3] [--only a,b] [--no-tsan]"""
import argparse, glob, os, re, shutil, statistics, subprocess, sys, tempfile, time
HERE = os.path.dirname(os.path.abspath(__file__))
TESTS_DIR = os.path.dirname(HERE)
T1A = os.path.join(TESTS_DIR, "t1a")
T1C2 = os.path.join(TESTS_DIR, "t1c2")
RT = os.path.join(TESTS_DIR, "..", "targets", "c")
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL"]
TSAN = ["-O1", "-g", "-fsanitize=thread"]
ENV = {"TZ": "UTC"}
T1A_NAMES = ["T1aOrder", "T1aMailbox", "T1aKill", "T1aFailed", "T1aDeadlock", "T1aMany", "T1aChannel", "T1aChanDrop", "T1aWithin", "T1aOwner"]
C2_NAMES = sorted(os.path.basename(f)[:-4] for f in glob.glob(os.path.join(T1C2, "src", "*.fmn")))
C3_NAMES = sorted(os.path.basename(f)[:-4] for f in glob.glob(os.path.join(HERE, "src", "*.fmn")))
from interleaved import INTERLEAVED      # the cases compared as a multiset of lines
sys.path.append(os.path.dirname(HERE))
from crashes import crashed               # INTEG-40B: a reference that crashed is no reference
WORKERS = [1, 2, 8]


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, **kw)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--runs", type=int, default=20); ap.add_argument("--san-runs", type=int, default=3)
    ap.add_argument("--only"); ap.add_argument("--no-tsan", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    names = [n for n in T1A_NAMES + C2_NAMES + C3_NAMES if not a.only or n in a.only.split(",")]
    tmp = tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    proj = os.path.join(tmp, "p"); os.makedirs(proj)
    shutil.copy(os.path.join(T1A, "elm.json"), proj); shutil.copytree(os.path.join(T1A, "src"), os.path.join(proj, "src"))
    for d in (os.path.join(T1C2, "src"), os.path.join(HERE, "src")):
        for f in glob.glob(os.path.join(d, "*.fmn")): shutil.copy(f, os.path.join(proj, "src"))
    bad = 0
    totals = {"runs": 0, "exact": 0, "multiset": 0, "faults": 0, "tsan": 0}
    speed = {}

    def report(ok, what, detail=""):
        nonlocal bad
        print(("ok   " if ok else "FAIL ") + what + ("" if ok else "  " + detail)); bad += 0 if ok else 1
        sys.stdout.flush()

    def compile_c(n, flag, out):
        env = dict(os.environ, ELM_HOME=a.elm_home); env.pop("FIRMIANA_MT", None)
        if os.path.exists(out): os.remove(out)
        p = run([elm, "make", "src/%s.fmn" % n, "--output=" + out, flag], cwd=proj, env=env)
        return (open(out).read() if p.returncode == 0 and os.path.exists(out) else None), (p.stdout + p.stderr).decode()[-400:]

    def build(c, exe, cf):
        b = run(["gcc", "-std=c99", "-ffp-contract=off", "-w", *cf, "-DFMN_STATS", "-I", RT, c, "-o", exe, "-lm", "-pthread"])
        return b.returncode == 0, b.stderr.decode()[-300:]

    def execute(exe, extra):
        t0 = time.time()
        r = run(CAP + [exe], env=dict(os.environ, **ENV, **extra), timeout=900)
        return r.returncode, r.stdout.decode(), r.stderr.decode(), time.time() - t0

    def stat(err, pat):
        m = re.search(pat, err)
        return m.group(1) if m else None

    def same(n, ref, out):
        if out == ref: return "exact"
        if n in INTERLEAVED and sorted(out.splitlines()) == sorted(ref.splitlines()): return "multiset"
        return None

    def check(n, label, exe, extra, ref, ref_code, rc, times, extra_check=None):
        kinds, fails = {}, []
        for i in range(times):
            code, out, err, _ = execute(exe, extra)
            totals["runs"] += 1
            k = same(n, ref, out)
            why = []
            if code != ref_code: why.append("exit %d (want %d)" % (code, ref_code))
            if k is None: why.append("stdout differs")
            if rc and code == 0 and stat(err, r"live (\d+)") not in ("0", None): why.append("live %s" % stat(err, r"live (\d+)"))
            if extra_check: why += extra_check(err)
            if why: fails.append("run %d: %s\n--- got\n%s--- stderr\n%s" % (i + 1, ", ".join(why), out[-800:], err[-1200:])); break
            kinds[k] = kinds.get(k, 0) + 1; totals[k] += 1
        report(not fails, "%s %s: %d runs %s" % (n, label, times, " ".join("%s %d" % kv for kv in sorted(kinds.items()))), fails[0] if fails else "")

    def owner(err):
        m = re.search(r"FMN_CHECK owner: checks (\d+) faults (\d+)", err)
        if not m: return ["no FMN_CHECK owner line"]
        totals["faults"] += int(m.group(2))
        return [] if m.group(2) == "0" else ["owner faults %s" % m.group(2)]

    def sanitizer(err):
        return ["sanitizer report"] if ("ERROR: AddressSanitizer" in err or "runtime error:" in err or "LeakSanitizer" in err) else []

    def tsan(err):
        k = err.count("WARNING: ThreadSanitizer")
        totals["tsan"] += k
        return ["%d ThreadSanitizer reports" % k] if k else []

    for n in names:
        d = os.path.join(tmp, n); os.makedirs(d)
        c, log = compile_c(n, "--rc", os.path.join(d, "rc.c"))
        if c is None: report(False, n + " compile --rc", log); continue
        report("#define FMN_MT 1\n" in c[:2000], n + " is an MT program")
        exes = {}
        for flav, cf in (("o2", ["-O2"]), ("san", SAN), ("check", ["-O1", "-DFMN_CHECK"])) + ((("tsan", TSAN),) if not a.no_tsan else ()):
            ok, err = build(os.path.join(d, "rc.c"), os.path.join(d, flav), cf)
            if ok: exes[flav] = os.path.join(d, flav)
            else: report(False, "%s build %s" % (n, flav), err)
        if "o2" not in exes: continue
        ref_code, ref, ref_err, _ = execute(exes["o2"], {"FMN_WORKERS": "0"})
        expf = os.path.join(T1A, "expected", n + ".out")
        if os.path.exists(expf):
            report(ref == open(expf).read() and not crashed("t1c3", ref_code), n + " FMN_WORKERS=0 (real time) = t1a expected", "exit %d\n%s" % (ref_code, ref[-600:]))
        else:
            report(ref_code in (0, 1) and ref != "", n + " FMN_WORKERS=0 reference", ref_err[-600:])
        for w in WORKERS:
            check(n, "N=%d" % w, exes["o2"], {"FMN_WORKERS": str(w)}, ref, ref_code, True, a.runs)
        for w in (2, 8):
            for s in range(1, 6):
                check(n, "N=%d seed %d" % (w, s), exes["o2"], {"FMN_WORKERS": str(w), "FMN_SCHED_SEED": str(s)}, ref, ref_code, True, 1)
        for w in (8, 2):
            if "san" in exes: check(n, "ASan+UBSan N=%d" % w, exes["san"], {"FMN_WORKERS": str(w)}, ref, ref_code, True, a.san_runs, sanitizer)
            if "check" in exes: check(n, "FMN_CHECK N=%d" % w, exes["check"], {"FMN_WORKERS": str(w)}, ref, ref_code, True, a.san_runs, owner if ref_code == 0 else None)
            if "tsan" in exes: check(n, "TSan N=%d" % w, exes["tsan"], {"FMN_WORKERS": str(w)}, ref, ref_code, True, a.san_runs, tsan)
        c2, log = compile_c(n, "--no-rc", os.path.join(d, "norc.c"))
        if c2 is None: report(False, n + " compile --no-rc", log)
        else:
            ok, err = build(os.path.join(d, "norc.c"), os.path.join(d, "norc"), ["-O2"])
            if not ok: report(False, n + " build --no-rc", err)
            else: check(n, "--no-rc N=8", os.path.join(d, "norc"), {"FMN_WORKERS": "8"}, ref, ref_code, False, 5)
        if n == "T1c3Work":
            for w in (1, 8):
                speed[w] = statistics.median(execute(exes["o2"], {"FMN_WORKERS": str(w)})[3] for _ in range(3))
    if speed:
        print("speed-up T1c3Work: N=1 %.3f s, N=8 %.3f s: %.2fx (not gated; %d cores online)" % (speed[1], speed[8], speed[1] / speed[8], os.cpu_count() or 0))
    print("t1c3 totals: runs %(runs)d (exact %(exact)d, multiset %(multiset)d), owner faults %(faults)d, TSan reports %(tsan)d" % totals)
    print("t1c3: " + ("all ok" if bad == 0 else "%d FAILED" % bad))
    shutil.rmtree(tmp, ignore_errors=True)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
