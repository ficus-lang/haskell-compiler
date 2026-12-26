#!/usr/bin/env python3
"""size.py -- H22-2: what the static data changes in whole programs: C size, binary size, start up time, outputs.

For each program (by default every distinct .fmn program of firmiana-tests/runall/suite.json, the 16 targets; or DIR:MAIN arguments):
`make` with H22 on and with FIRMIANA_NO_CTE=1 (FIRMIANA_CTE_STATS=1: residuals and kept values), the C bytes, the static values and objects
(the H22-2 comments of the C), gcc -O2 binaries (`size`: text, data), the processor time of `fmn_init` (a copy of the C that times the
call with clock(), best of --runs runs) and the whole run (best of --runs), and the outputs of the two binaries compared (stdout and exit code).

  python3 firmiana-tests/cte/size.py --elm BIN --elm-home DIR [--runs 5] [--work DIR] [--no-run] [DIR:MAIN ...]"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.dirname(HERE)
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "1800"]
CAPRUN = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--", "timeout", "600"]
TIMED = ("#include <time.h>\n"
         "static double fmn_cte_now(void) { return (double)clock() * (1e9 / (double)CLOCKS_PER_SEC); }      /* processor time, ns */\n")


def sh(cmd, cwd, env=None, cap=CAP):
    p = subprocess.run(cap + cmd, cwd=cwd, env=env, capture_output=True, text=True)
    return p.returncode, p.stdout, p.stderr


def timed_copy(c):
    """the C with the call of fmn_init in fmn_main timed (stderr: FMN_CTE_INIT_NS n, processor time)"""
    i = c.index("static int fmn_main(void) {")
    j = c.index("fmn_init();", i)
    return (c[:i] + TIMED + c[i:j] + "{ double t0_ = fmn_cte_now(); fmn_init(); fprintf(stderr, \"FMN_CTE_INIT_NS %.0f\\n\", fmn_cte_now() - t0_); }"
            + c[j + len("fmn_init();"):])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", required=True)
    ap.add_argument("--runs", type=int, default=5)
    ap.add_argument("--work", default="")
    ap.add_argument("--no-run", action="store_true")
    ap.add_argument("progs", nargs="*")
    a = ap.parse_args()
    a.elm = os.path.abspath(a.elm)
    progs = []
    if not a.progs:
        suite = os.path.join(TESTS, "runall", "suite.json")
        seen = set()
        for t in json.load(open(suite))["tests"]:
            if not t.get("fmn"):
                continue
            fmn = os.path.normpath(os.path.join(TESTS, "runall", t["fmn"]))     # relative to runall/, as in run_all.py
            if fmn not in seen:
                seen.add(fmn)
                d = os.path.dirname(fmn)
                while not os.path.exists(os.path.join(d, "elm.json")) and d != "/":
                    d = os.path.dirname(d)
                progs.append((t["name"], d, os.path.relpath(fmn, d)))
    for p in a.progs:
        d, m = p.split(":", 1)
        progs.append((os.path.basename(os.path.abspath(d).rstrip("/")), os.path.abspath(d), m))
    work = a.work or tempfile.mkdtemp(prefix="ctesize-", dir=os.environ.get("TMPDIR"))
    env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}
    env["ELM_HOME"] = a.elm_home
    env["FIRMIANA_CTE_STATS"] = "1"
    rows, bad = [], 0
    for name, src, mainf in progs:
        d = os.path.join(work, name)
        shutil.rmtree(d, ignore_errors=True)
        shutil.copytree(src, d, ignore=shutil.ignore_patterns("elm-stuff", "*.js", "*.c"))
        ej = os.path.join(d, "elm.json")     # as run_all.py: an application's elm-version must be the compiler's (0.19.3)
        if os.path.exists(ej):
            txt = open(ej, encoding="utf-8").read()
            open(ej, "w", encoding="utf-8").write(re.sub(r'("elm-version"\s*:\s*")[^"]*(")', r"\g<1>0.19.3\g<2>", txt))
        row = {"name": name}
        for mode in ("on", "off"):
            e = dict(env)
            if mode == "off":
                e["FIRMIANA_NO_CTE"] = "1"
            rc, so, se = sh([a.elm, "make", mainf, "--output=%s.c" % mode], d, e)
            if rc:
                print("FAIL %s: make %s: %s" % (name, mode, (so + se)[-600:])); bad += 1; break
            c = open(os.path.join(d, mode + ".c")).read()
            row[mode + "_c"] = len(c.encode())
            if mode == "on":
                row["residuals"] = len(re.findall(r"^FIRMIANA_CTE_STATS: residual ", se, re.M))
                row["kept"] = len(re.findall(r"^FIRMIANA_CTE_STATS: kept ", se, re.M))
                row["values"] = (re.search(r"summary values=(\d+) evaluated=(\d+)", se) or re.search(r"()()", "")).groups()
                m = re.search(r"/\* H22-2: (\d+) static values", c)
                row["statics"] = int(m.group(1)) if m else 0
                m = re.search(r"/\* H22-2: (\d+) static objects", c)
                row["objects"] = int(m.group(1)) if m else 0
            open(os.path.join(d, mode + "_t.c"), "w").write(timed_copy(c))
            for f in (mode, mode + "_t"):
                rc, so, se = sh(["gcc", "-std=c99", "-ffp-contract=off", "-O2", "-w", f + ".c", "-o", f, "-lm", "-lpthread"], d)
                if rc:
                    print("FAIL %s: gcc %s: %s" % (name, f, se[-600:])); bad += 1
            rc, so, se = sh(["size", mode], d)
            m = re.search(r"^\s*(\d+)\s+(\d+)\s+(\d+)", so.splitlines()[-1]) if rc == 0 else None
            row[mode + "_text"], row[mode + "_data"] = (int(m.group(1)), int(m.group(2))) if m else (0, 0)
            row[mode + "_bin"] = os.path.getsize(os.path.join(d, mode))
            if a.no_run:
                continue
            outs, best, init = set(), None, None
            for _ in range(a.runs):
                t0 = time.time()
                rc, so, se = sh(["./" + mode], d, cap=CAPRUN)
                dt = time.time() - t0
                best = dt if best is None else min(best, dt)
                outs.add((rc, so))
                rc2, _, se2 = sh(["./" + mode + "_t"], d, cap=CAPRUN)
                m = re.search(r"FMN_CTE_INIT_NS (\d+)", se2)
                if m:
                    init = int(m.group(1)) if init is None else min(init, int(m.group(1)))
            row[mode + "_run"], row[mode + "_init_ns"], row[mode + "_out"] = best, init, outs
        if "off_out" in row and "on_out" in row:
            if row["on_out"] != row["off_out"] or len(row["on_out"]) != 1:
                print("FAIL %s: the outputs of on and off differ (or vary between runs)" % name); bad += 1
            if any(rc for rc, _ in row["on_out"]):
                print("FAIL %s: exit %s" % (name, sorted(rc for rc, _ in row["on_out"]))); bad += 1
        rows.append(row)
    print("%-14s %6s %5s %6s %7s %9s %9s %8s %8s %8s %8s %9s %9s %7s %7s" %
          ("program", "values", "resid", "static", "objects", "C off", "C on", "text off", "text on", "data off", "data on",
           "init off", "init on", "run off", "run on"))
    for r in rows:
        if "on_c" not in r or "off_c" not in r:
            continue
        print("%-14s %6s %5d %6d %7d %9d %9d %8d %8d %8d %8d %9s %9s %7s %7s" %
              (r["name"], r["values"][0], r["residuals"], r["statics"], r["objects"], r["off_c"], r["on_c"], r["off_text"], r["on_text"],
               r["off_data"], r["on_data"], fmt_ns(r.get("off_init_ns")), fmt_ns(r.get("on_init_ns")), fmt_s(r.get("off_run")), fmt_s(r.get("on_run"))))
    tot = lambda k: sum(r.get(k, 0) or 0 for r in rows)
    print("size: %d programs, %d residuals, %d static values, %d static objects, C %d -> %d bytes, text %d -> %d, data %d -> %d, "
          "fmn_init %s -> %s, run %.3f -> %.3f s, %d failed" %
          (len(rows), tot("residuals"), tot("statics"), tot("objects"), tot("off_c"), tot("on_c"), tot("off_text"), tot("on_text"),
           tot("off_data"), tot("on_data"), fmt_ns(tot("off_init_ns")), fmt_ns(tot("on_init_ns")), tot("off_run"), tot("on_run"), bad))
    if not a.work:
        shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if bad else 0)


def fmt_ns(n):
    return "-" if n is None else ("%.1fus" % (n / 1000.0))


def fmt_s(x):
    return "-" if x is None else "%.3f" % x


if __name__ == "__main__":
    main()
