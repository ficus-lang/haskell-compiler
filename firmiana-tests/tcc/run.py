#!/usr/bin/env python3
"""Gate step `tcc`: the C of the Firmiana compiler builds with TinyC and prints what Elm prints.

Every program of ../runall/suite.json is compiled to C with --rc and with --no-rc, built with tcc and run; its output,
normalized as run_all.py normalizes it, must equal golden/<test>.txt and the exit status must be 0.
Each program runs with at most 4 GiB of address space. The --no-rc builds of BUILD_ONLY never free and need more than
that (with gcc too: nbody about 4.05 GiB, fannkuch over 6 GB), so they are built and not run.
With --time each C file is also built with gcc -O2, and a table gives the C compile times and the run time ratio tcc/gcc.

  run.py --elm COMPILER [--tcc tcc] [--elm-home DIR] [--only a,b] [--time]      (without tcc: SKIP, exit 0)
  last line: tcc: 32 builds, 30 run, 0 failed
"""
import argparse, json, os, resource, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
RUNALL = os.path.join(HERE, "..", "runall")
sys.dont_write_bytecode = True
sys.path.insert(0, RUNALL)
import run_all  # noqa: E402  (normalize_c)

FLAGS = ["-std=c99", "-ffp-contract=off", "-O2"]  # Native.ccFlags: what `--cc=tcc` is given
BUILD_ONLY = {("nbody", "no-rc"), ("fannkuch", "no-rc")}
MEM = 4 << 30


def cap():
    resource.setrlimit(resource.RLIMIT_AS, (MEM, MEM))


def timed(cmd, env=None, limit=None):
    t0 = time.perf_counter()
    try:
        p = subprocess.run(cmd, env=env, capture_output=True, text=True, errors="replace", timeout=900,
                           preexec_fn=limit)
    except subprocess.TimeoutExpired:
        return 124, "", "timeout", 900.0
    return p.returncode, p.stdout, p.stderr, time.perf_counter() - t0


def build_run(cc, cfile, exe, t, ref, repeat, run_it):
    """(error or None, best compile seconds, best run seconds, compiler warnings)"""
    comp, run = [], []
    for _ in range(repeat):
        rc, _, err, s = timed([cc] + FLAGS + [cfile, "-o", exe, "-lm"])
        if rc != 0:
            return "build: " + err.strip()[-600:], 0, 0, err
        comp.append(s)
    for _ in range(repeat if run_it else 0):
        rc, out, rerr, s = timed([exe], limit=cap)
        if rc != 0:
            return "exit status %d %s" % (rc, rerr.strip()[-300:]), 0, 0, err
        lines = run_all.normalize_c(out, t["c"].get("sub", []))
        if lines != ref:
            d = next(((a, b) for a, b in zip(ref + [None], lines + [None]) if a != b), None)
            return "output differs: expected, got %r" % (d,), 0, 0, err
        run.append(s)
    return None, min(comp), min(run, default=None), err


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True, help="the fmn compiler binary")
    ap.add_argument("--tcc", default="tcc")
    ap.add_argument("--elm-home")
    ap.add_argument("--only")
    ap.add_argument("--time", action="store_true", help="also gcc -O2: compile time and run time table (best of 3)")
    a = ap.parse_args()
    if not shutil.which(a.tcc):
        print("tcc: SKIP (%s not found)" % a.tcc)
        return 0
    env = dict(os.environ, FIRMIANA_ELM=os.path.abspath(a.elm))
    if a.elm_home:
        env.pop("FIRMIANA_HOME", None)
        env["ELM_HOME"] = os.path.abspath(a.elm_home)
    tests = json.load(open(os.path.join(RUNALL, "suite.json")))["tests"]
    if a.only:
        tests = [t for t in tests if t["name"] in a.only.split(",")]
    work = tempfile.mkdtemp(prefix="tcc.", dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    builds, ran, failed, rows = 0, 0, 0, []
    try:
        for t in tests:
            ref = open(os.path.join(RUNALL, "golden", t["name"] + ".txt"), encoding="utf-8").read().split("\n")[:-1]
            for mode in ("rc", "no-rc"):
                builds += 1
                cfile = os.path.join(work, "%s.%s.c" % (t["name"], mode))
                rc, out, err, _ = timed([os.path.join(HERE, "..", "fmn"), os.path.join(RUNALL, t["fmn"]), "-o", cfile],
                                        env=dict(env, FIRMIANA_FLAGS="--" + mode))
                repeat = 3 if a.time else 1
                run_it = (t["name"], mode) not in BUILD_ONLY
                if rc != 0:
                    e, tc, tr, warn = "fmn: " + (err or out)[-600:], 0, 0, ""
                else:
                    e, tc, tr, warn = build_run(a.tcc, cfile, cfile[:-2] + ".tcc", t, ref, repeat, run_it)
                ran += run_it and not e
                nwarn = warn.count("warning:")
                print("%-4s %-22s %-5s %s" % ("FAIL" if e else "ok", t["name"], mode,
                                              e or " ".join(([] if run_it else ["built, not run (memory)"])
                                                          + (["%d warnings" % nwarn] if nwarn else []))), flush=True)
                if e:
                    failed += 1
                elif a.time:
                    ge, gc, gr, _ = build_run("gcc", cfile, cfile[:-2] + ".gcc", t, ref, repeat, run_it)
                    if ge:
                        print("note gcc %s %s: %s" % (t["name"], mode, ge))
                    else:
                        rows.append((t["name"], mode, os.path.getsize(cfile) // 1024, tc, gc, tr, gr))
    finally:
        shutil.rmtree(work, ignore_errors=True)
    if rows:
        print("\n%-22s %-5s %6s %9s %9s %7s %8s %8s %7s" % ("program", "mode", "C KiB", "tcc cc s", "gcc cc s", "gcc/tcc",
                                                          "tcc run", "gcc run", "tcc/gcc"))
        for n, m, kb, tc, gc, tr, gr in rows:
            times = "%8.3f %8.3f %7.2f" % (tr, gr, tr / gr) if tr is not None else "%8s %8s %7s" % ("-", "-", "-")
            print("%-22s %-5s %6d %9.3f %9.3f %7.0f %s" % (n, m, kb, tc, gc, gc / tc, times))
        for m in ("rc", "no-rc"):
            rs = [r for r in rows if r[1] == m]
            if rs:
                med = lambda xs: sorted(xs)[len(xs) // 2]
                ratios = [r[5] / r[6] for r in rs if r[5] is not None]
                print("%s: compile total tcc %.2f s, gcc %.2f s; median run ratio tcc/gcc %.2f (min %.2f, max %.2f)" % (
                    m, sum(r[3] for r in rs), sum(r[4] for r in rs), med(ratios), min(ratios), max(ratios)))
    print("tcc: %d builds, %d run, %d failed" % (builds, ran, failed))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
