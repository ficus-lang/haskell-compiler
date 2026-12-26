#!/usr/bin/env python3
# Superseded by firmiana-tools/t1c1_bench.py (T1c-1): the MT C no longer holds the ST text, and FMN_MT_ADOPT is gone. Kept for T1c-m's record.
"""T1c-m (docs/T1C-REFRESH.md section 8): the cost of the MT runtime variant (runtime/fmn_mt.h) on single-threaded programs.

  [nice -n 10 taskset -c 2,3] python3 firmiana-tools/t1cm_bench.py --elm bin/elmficMT0 --ref bin/elmficHead --elm-home H --out DIR [--runs 7]
                                                                  [--only a,b]

For every program: the C of --elm without FIRMIANA_MT must equal the C of --ref (the first line, the stamp, aside); the C of --elm with
FIRMIANA_MT=1, preprocessed without -DFMN_MT, must equal the preprocessed C of --ref; that C is built twice (gcc -O2 -ffp-contract=off,
off: as is, on: -DFMN_MT, adopt: -DFMN_MT -DFMN_MT_ADOPT) and the three are run in rotation --runs times each (wall time of the process); outputs must agree. Prints
the median of each, the slowdown on/off, and the median and worst slowdown over all programs against the thresholds 3% / 8%.
Programs: the distinct .fmn sources of firmiana-tests/runall/suite.json, gourdon (-s 1e9 and 1e12), fannkuch_vec, hamnth (10^7) and the
list chain of list_chain_bench.py (range, mapfold, fold). Run the script in a 4 GB cgroup (systemd-run --scope). Writes DIR/t1cm_bench.json."""
import argparse, json, os, shutil, statistics, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
RT = os.path.join(os.path.dirname(REPO), "targets", "c")
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
sys.path.insert(0, HERE)
import list_chain_bench  # noqa: E402


def sh(cmd, **kw):
    p = subprocess.run(cmd, capture_output=True, text=True, **kw)
    return p.returncode, p.stdout + p.stderr


def programs(out):
    """(name, project dir, source, argv, extra cc flags)"""
    ps, seen = [], set()
    suite = json.load(open(os.path.join(REPO, "firmiana-tests", "runall", "suite.json")))["tests"]
    for t in suite:
        src = os.path.normpath(os.path.join(REPO, "firmiana-tests", "runall", t["fmn"]))
        if src in seen: continue
        seen.add(src)
        ps.append((t["name"], src, [], []))
    g = os.path.join(REPO, "bench", "gourdon", "src", "CountPrimes.fmn")
    ps.append(("gourdon -s 1e9", g, ["-s", "1000000000"], ["-mpopcnt"]))
    ps.append(("gourdon 1e12", g, ["1000000000000"], ["-mpopcnt"]))
    ps.append(("fannkuch_vec", os.path.join(REPO, "targets", "scaled", "fannkuch_vec", "src", "FannkuchVec.fmn"), [], []))
    hd = os.path.join(out, "hamnth")
    os.makedirs(os.path.join(hd, "src"), exist_ok=True)
    shutil.copy(os.path.join(REPO, "targets", "hamnth", "elm.json"), hd)
    text = open(os.path.join(REPO, "targets", "hamnth", "src", "HamNth.fmn")).read()
    assert "\n    1000000\n" in text
    open(os.path.join(hd, "src", "HamNth.fmn"), "w").write(text.replace("\n    1000000\n", "\n    10000000\n", 1))
    ps.append(("hamnth 1e7", os.path.join(hd, "src", "HamNth.fmn"), [], []))
    ld = os.path.join(out, "listchain")
    os.makedirs(os.path.join(ld, "src"), exist_ok=True)
    json.dump(list_chain_bench.ELM_JSON, open(os.path.join(ld, "elm.json"), "w"))
    open(os.path.join(ld, "src", "ListBench.fmn"), "w").write(list_chain_bench.FMN % {"n": 100000000, "m": 10000000})
    for mode in ("range", "mapfold", "fold"):
        ps.append(("list chain " + mode, os.path.join(ld, "src", "ListBench.fmn"), [mode], []))
    return ps


def compile_c(elm, src, c, env_extra, elm_home):
    env = dict(os.environ, FIRMIANA_ELM=os.path.abspath(elm), FIRMIANA_FLAGS="--rc", ELM_HOME=elm_home, **env_extra)
    env.pop("FIRMIANA_MT", None)
    env.update(env_extra)
    return sh([os.path.join(REPO, "firmiana-tests", "fmn"), src, "-o", c], env=env)


def strip_stamp(text):
    return text.split("\n", 1)[1] if text.startswith("/*") else text


def preprocess(c):
    rc, msg = sh(["gcc", "-std=c99", "-E", "-P", "-DFMN_RC", "-I", RT, c])
    return msg if rc == 0 else None


def run(exe, argv):
    t = time.perf_counter()
    p = subprocess.run([exe] + argv, capture_output=True, text=True)
    return (time.perf_counter() - t) * 1000, p.returncode, p.stdout


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--out", required=True); ap.add_argument("--runs", type=int, default=7); ap.add_argument("--only", default="")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    only = [x for x in a.only.split(",") if x]
    res = {"load_before": open("/proc/loadavg").read().split()[:3], "programs": {}}
    print("load average before: %s" % " ".join(res["load_before"]), flush=True)
    built = {}
    for name, src, argv, ccx in programs(a.out):
        if only and not any(o in name for o in only): continue
        key = src
        if key not in built:
            base = os.path.join(a.out, os.path.basename(os.path.dirname(os.path.dirname(src))) + "_" + os.path.splitext(os.path.basename(src))[0])
            cref, cst, cmt = base + "_ref.c", base + "_st.c", base + "_mt.c"
            for elm, c, ex in ((a.ref, cref, {}), (a.elm, cst, {}), (a.elm, cmt, {"FIRMIANA_MT": "1"})):
                rc, msg = compile_c(elm, src, c, ex, a.elm_home)
                if rc != 0: print("FAIL compile %s: %s" % (name, msg[-400:]), flush=True); return 1
            same_st = strip_stamp(open(cref).read()) == strip_stamp(open(cst).read())
            pr, pm = preprocess(cref), preprocess(cmt)
            same_pp = pr is not None and pr == pm
            exes = {}
            for tag, flags in (("off", []), ("on", ["-DFMN_MT"]), ("adopt", ["-DFMN_MT", "-DFMN_MT_ADOPT"])):
                exe = base + "_" + tag
                rc, msg = sh(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", "-I", RT] + ccx + flags + [cmt, "-o", exe, "-lm", "-lpthread"])
                if rc != 0: print("FAIL gcc %s %s: %s" % (name, tag, msg[-400:]), flush=True); return 1
                exes[tag] = exe
            built[key] = (exes, same_st, same_pp)
        exes, same_st, same_pp = built[key]
        times = {"off": [], "on": [], "adopt": []}
        outs = set()
        for i in range(a.runs):
            for tag in (("off", "on", "adopt"), ("on", "adopt", "off"), ("adopt", "off", "on"))[i % 3]:
                ms, rc, out = run(exes[tag], argv)
                if rc != 0: print("FAIL run %s %s exit %d" % (name, tag, rc), flush=True); return 1
                times[tag].append(ms)
                outs.add(out if not name.startswith("list chain") else out.split()[0])
        off, on, ad = statistics.median(times["off"]), statistics.median(times["on"]), statistics.median(times["adopt"])
        r = dict(off=off, on=on, adopt=ad, slow=(on / off - 1) * 100, slow_adopt=(ad / off - 1) * 100, adopt_all=times["adopt"], agree=len(outs) == 1, st_identical=same_st, pp_identical=same_pp,
                 off_all=times["off"], on_all=times["on"])
        res["programs"][name] = r
        print("%-24s off %9.1f ms  on %9.1f ms  %+6.2f%%  adopt %9.1f ms %+6.2f%%  outputs %s  ST C %s  MT-off preprocessed %s"
              % (name, off, on, r["slow"], ad, r["slow_adopt"], "agree" if r["agree"] else "DIFFER", "identical" if same_st else "DIFFERS",
                 "identical" if same_pp else "DIFFERS"), flush=True)
    s = [r["slow"] for r in res["programs"].values()]
    res["median_slow"], res["worst_slow"] = statistics.median(s), max(s)
    sa = [r["slow_adopt"] for r in res["programs"].values()]
    res["median_slow_adopt"], res["worst_slow_adopt"] = statistics.median(sa), max(sa)
    res["load_after"] = open("/proc/loadavg").read().split()[:3]
    print("median slowdown %+.2f%% (threshold 3%%), worst %+.2f%% (%s; threshold 8%%); load average after: %s"
          % (res["median_slow"], res["worst_slow"], max(res["programs"], key=lambda k: res["programs"][k]["slow"]), " ".join(res["load_after"])))
    print("FMN_MT_ADOPT: median slowdown %+.2f%%, worst %+.2f%% (%s)" % (res["median_slow_adopt"], res["worst_slow_adopt"],
          max(res["programs"], key=lambda k: res["programs"][k]["slow_adopt"])))
    json.dump(res, open(os.path.join(a.out, "t1cm_bench.json"), "w"), indent=1)
    bad = [k for k, r in res["programs"].items() if not (r["agree"] and r["st_identical"] and r["pp_identical"])]
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
