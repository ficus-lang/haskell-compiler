#!/usr/bin/env python3
"""T1c-2 (docs/notes/T1C-2.md): the cost of T1c-2 on MT programs, against T1c-1's numbers.

  [nice -n 10 taskset -c 2,3] python3 firmiana-tools/t1c2_bench.py --elm B --ref bin/elmficMT2 --elm-home H --out DIR [--runs 7]

Part A, T1c-1's programs (firmiana-tools/t1c1_bench.py: the suite, gourdon, fannkuch_vec, hamnth, the list chain), as MT programs
(FIRMIANA_MT=1) with --ref (T1c-1's binary) and with --elm: the lines of C that differ, and the user instructions of each build (perf stat,
the smallest of 3 runs; outputs must agree). A ratio of 1.000 means T1c-1's measured slowdown (median +1.5%, worst +6.8% to +9.4% at
load about 1, docs/notes/T1C-1.md) holds unchanged.
Part B, programs that reach spawn (MT by reachability): the t1a cases T1aMany and T1aMailbox and firmiana-tests/t1c2/src, MT (the default)
against ST (FIRMIANA_MT=0) of --elm: instructions and the median wall time of --runs alternating runs. Writes DIR/t1c2_bench.json."""
import argparse, difflib, json, os, re, shutil, statistics, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
RT = os.path.join(os.path.dirname(REPO), "targets", "c")
sys.path.insert(0, HERE)
import t1c1_bench  # noqa: E402
CAP = t1c1_bench.CAP
ENV = {"FMN_TIME": "1700000000000", "TZ": "UTC"}


def sh(cmd, **kw):
    p = subprocess.run(cmd, capture_output=True, text=True, **kw)
    return p.returncode, p.stdout, p.stderr


def instructions(exe, argv, env):
    best, out = None, None
    for _ in range(3):
        rc, o, e = sh(CAP + ["perf", "stat", "-x,", "-e", "instructions:u", exe] + argv, env=env)
        if rc != 0: return None, None
        m = re.search(r"^(\d+),[^,]*,instructions", e, re.M)
        if m is None: return None, None
        n = int(m.group(1)); best = n if best is None else min(best, n); out = o
    return best, out


def gcc(c, exe, extra):
    rc, o, e = sh(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", "-I", RT] + extra + [c, "-o", exe, "-lm", "-lpthread"])
    return rc == 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--out", required=True); ap.add_argument("--runs", type=int, default=7); ap.add_argument("--only", default="")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    only = [x for x in a.only.split(",") if x]
    res = {"load_before": open("/proc/loadavg").read().split()[:3], "A": {}, "B": {}}
    env = dict(os.environ, **ENV)
    print("load average before: %s" % " ".join(res["load_before"]), flush=True)
    print("Part A: MT programs (FIRMIANA_MT=1), --ref against --elm", flush=True)
    done = {}
    for name, src, argv, ccx in t1c1_bench.programs(a.out):
        if only and not any(o in name for o in only): continue
        base = os.path.join(a.out, os.path.basename(os.path.dirname(os.path.dirname(src))) + "_" + os.path.splitext(os.path.basename(src))[0])
        if src not in done:
            cs = {}
            for tag, elm in (("ref", a.ref), ("new", a.elm)):
                c = base + "_mt_" + tag + ".c"
                rc, msg = t1c1_bench.compile_c(elm, src, c, {"FIRMIANA_MT": "1"}, a.elm_home)
                if rc != 0 or not gcc(c, base + "_mt_" + tag, ccx): print("FAIL build %s %s: %s" % (name, tag, msg[-300:]), flush=True); return 1
                cs[tag] = t1c1_bench.strip_stamp(open(c).read()).splitlines()
            nd = sum(1 for l in difflib.unified_diff(cs["ref"], cs["new"], n=0, lineterm="") if l[:1] in "+-" and l[:3] not in ("+++", "---"))
            done[src] = nd
        ir, oref = instructions(base + "_mt_ref", argv, env)
        inew, onew = instructions(base + "_mt_new", argv, env)
        if ir is None or inew is None: print("FAIL perf %s" % name, flush=True); return 1
        if name.startswith("list chain"): oref, onew = oref.split()[0], onew.split()[0]
        r = dict(c_lines_differ=done[src], ref=ir, new=inew, ratio=inew / ir, agree=oref == onew)
        res["A"][name] = r
        print("%-24s C lines differ %4d  instructions ref %13d new %13d  ratio %.4f  outputs %s" % (
            name, r["c_lines_differ"], ir, inew, r["ratio"], "agree" if r["agree"] else "DIFFER"), flush=True)
    rs = [r["ratio"] for r in res["A"].values()]
    if rs: print("Part A: instruction ratio new/ref median %.4f, max %.4f" % (statistics.median(rs), max(rs)), flush=True)

    print("Part B: programs that reach spawn, MT (default) against ST (FIRMIANA_MT=0)", flush=True)
    proj = os.path.join(a.out, "conc"); shutil.rmtree(proj, ignore_errors=True); os.makedirs(os.path.join(proj, "src"))
    shutil.copy(os.path.join(REPO, "firmiana-tests", "t1a", "elm.json"), proj)
    for d, ns in ((os.path.join(REPO, "firmiana-tests", "t1a", "src"), ["T1aMany", "T1aMailbox"]),
                  (os.path.join(REPO, "firmiana-tests", "t1c2", "src"), [f[:-4] for f in sorted(os.listdir(os.path.join(REPO, "firmiana-tests", "t1c2", "src")))])):
        for n in ns:
            if only and not any(o in n for o in only): continue
            shutil.copy(os.path.join(d, n + ".fmn"), os.path.join(proj, "src"))
            exes = {}
            for tag, ex in (("st", {"FIRMIANA_MT": "0"}), ("mt", {})):
                c = os.path.join(a.out, "%s_%s.c" % (n, tag))
                rc, msg = t1c1_bench.compile_c(a.elm, os.path.join(proj, "src", n + ".fmn"), c, ex, a.elm_home)
                exe = c[:-2]
                if rc != 0 or not gcc(c, exe, []): print("FAIL build %s %s: %s" % (n, tag, msg[-300:]), flush=True); return 1
                exes[tag] = exe
            ins = {t: instructions(exes[t], [], env) for t in exes}
            times = {"st": [], "mt": []}
            for i in range(a.runs):
                for t in (("st", "mt"), ("mt", "st"))[i % 2]:
                    t0 = time.perf_counter(); p = subprocess.run(CAP + [exes[t]], capture_output=True, env=env); times[t].append((time.perf_counter() - t0) * 1000)
            st, mt = statistics.median(times["st"]), statistics.median(times["mt"])
            r = dict(st_ins=ins["st"][0], mt_ins=ins["mt"][0], ins_ratio=ins["mt"][0] / ins["st"][0], st_ms=st, mt_ms=mt,
                     slow=(mt / st - 1) * 100, agree=ins["st"][1] == ins["mt"][1])
            res["B"][n] = r
            print("%-12s instructions ST %11d MT %11d (%+.2f%%)  wall ST %7.1f ms MT %7.1f ms (%+.2f%%)  outputs %s" % (
                n, r["st_ins"], r["mt_ins"], (r["ins_ratio"] - 1) * 100, st, mt, r["slow"], "agree" if r["agree"] else "DIFFER"), flush=True)
    res["load_after"] = open("/proc/loadavg").read().split()[:3]
    print("load average after: %s" % " ".join(res["load_after"]))
    json.dump(res, open(os.path.join(a.out, "t1c2_bench.json"), "w"), indent=1)
    bad = [k for k, r in list(res["A"].items()) + list(res["B"].items()) if not r["agree"]]
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
