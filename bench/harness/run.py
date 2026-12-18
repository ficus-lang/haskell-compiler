#!/usr/bin/env python3
"""run.py -- generic timing harness (BENCH-0). Standard library only; needs GNU /usr/bin/time.

  run.py [options] --name NAME [--expect FILE] -- CMD ARGS...
  run.py [options] --cases FILE [--dir DIR]

A cases file is a JSON list of {"name", "cmd": [...], "expect": "stdout text" (optional)};
"{dir}" in a cmd word is replaced by --dir.

Each program is run --runs times. Recorded per program: median, min and max wall time (ms), spread
((max - min) / median), peak RSS (/usr/bin/time -v), 1 minute load before and after. Every run must
exit 0 and print the same output (and the expected one, when given).

The load is checked once, before the first program: above --max-load (0.5) nothing is timed and the
exit status is 3. Later programs see the load of the earlier ones, so read their "load before" with
that in mind.

--dry: no load check, one run per program, NO times recorded (RSS and the output check only).

Wall time is taken around /usr/bin/time, so it includes that process's start (under 1 ms).
Exit status: 0 all ok, 1 a program failed, 2 usage, 3 load too high.
"""
import argparse, datetime, hashlib, json, os, platform, shutil, signal, statistics, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
WORK_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))   # the workspace: bin/
GNU_TIME = "/usr/bin/time"
RSS_KEY = "Maximum resident set size (kbytes):"


class Failed(Exception):
    pass


def version(cmd):
    path = shutil.which(cmd[0])
    if not path:
        return None
    p = subprocess.run([path] + cmd[1:], capture_output=True, text=True, timeout=30)
    return {"path": path, "version": (p.stdout or p.stderr).strip().split("\n")[0]}


def cpu_model():
    with open("/proc/cpuinfo") as f:
        return next((l.split(":", 1)[1].strip() for l in f if l.startswith("model name")), "?")


def sha8(path):
    if not os.path.isfile(path):
        return None
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()[:8]


def environment(ficus):
    return {
        "date": datetime.datetime.now().isoformat(timespec="seconds"),
        "cpu": cpu_model(), "logical_cpus": os.cpu_count(), "kernel": platform.release(),
        "gcc": version(["gcc", "--version"]), "clang": version(["clang", "--version"]),
        "tcc": version(["tcc", "-v"]),
        "ficus": {"path": os.path.realpath(ficus), "sha8": sha8(ficus)},
    }


def run_once(cmd, meas, timeout):
    """(wall ms, max RSS KiB, stdout) of one run under /usr/bin/time -v"""
    t0 = time.monotonic()
    p = subprocess.Popen([GNU_TIME, "-v", "-o", meas] + cmd, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, start_new_session=True)
    try:
        out, err = p.communicate(timeout=timeout)
    except BaseException as e:
        os.killpg(p.pid, signal.SIGKILL)      # the program too, not only /usr/bin/time
        p.communicate()
        if isinstance(e, subprocess.TimeoutExpired):
            raise Failed("no result after %g s" % timeout)
        raise
    ms = (time.monotonic() - t0) * 1e3
    if p.returncode != 0:
        raise Failed("exit %d: %s" % (p.returncode, err.decode("utf-8", "replace").strip()[-300:]))
    with open(meas) as f:
        rss = next(int(l.split(":", 1)[1]) for l in f if l.strip().startswith(RSS_KEY))
    return ms, rss, out


def measure(case, a, meas):
    res = {"name": case["name"], "cmd": case["cmd"], "status": "ok", "runs": 0}
    times, rss, first = [], [], None
    res["load_before"] = round(os.getloadavg()[0], 2)
    try:
        for _ in range(1 if a.dry else a.runs):
            ms, kib, out = run_once(case["cmd"], meas, a.timeout)
            if case.get("expect") is not None and out.decode("utf-8", "replace") != case["expect"]:
                raise Failed("output is not the expected one: %r" % out[:200])
            if first is not None and out != first:
                raise Failed("output differs between runs")
            first = out
            times.append(ms)
            rss.append(kib)
    except (Failed, OSError) as e:
        res.update(status="failed", error=str(e))
    res["load_after"] = round(os.getloadavg()[0], 2)
    res["runs"] = len(times)
    if rss:
        res["peak_rss_kib"] = max(rss)
    if times and not a.dry and res["status"] == "ok":
        med = statistics.median(times)
        res.update(median_ms=round(med, 3), min_ms=round(min(times), 3), max_ms=round(max(times), 3),
                   spread_pct=round(100 * (max(times) - min(times)) / med, 1),
                   all_ms=[round(t, 3) for t in times])
    return res


def markdown(doc):
    env = doc["environment"]
    cell = lambda r, k, fmt: fmt % r[k] if k in r else "-"
    tool = lambda t: env[t]["version"] if env[t] else "not found"
    out = ["%s%s. %s (%d logical CPUs), Linux %s." % ("DRY RUN, no times. " if doc["dry"] else "",
           env["date"], env["cpu"], env["logical_cpus"], env["kernel"]),
           "gcc: %s. clang: %s. tcc: %s. Ficus: %s (sha8 %s)." % (
               tool("gcc"), tool("clang"), tool("tcc"), os.path.basename(env["ficus"]["path"]), env["ficus"]["sha8"]),
           "",
           "| program | runs | median ms | min ms | max ms | spread % | peak RSS MB | load before | load after | status |",
           "|---|--:|--:|--:|--:|--:|--:|--:|--:|---|"]
    for r in doc["programs"]:
        mb = "%.1f" % (r["peak_rss_kib"] / 1024) if "peak_rss_kib" in r else "-"
        out.append("| %s | %d | %s | %s | %s | %s | %s | %.2f | %.2f | %s |" % (
            r["name"], r["runs"], cell(r, "median_ms", "%.1f"), cell(r, "min_ms", "%.1f"), cell(r, "max_ms", "%.1f"),
            cell(r, "spread_pct", "%.1f"), mb, r["load_before"], r["load_after"], r["status"]))
    return "\n".join(out) + "\n"


def main():
    argv = sys.argv[1:]
    cmd = []
    if "--" in argv:
        i = argv.index("--")
        argv, cmd = argv[:i], argv[i + 1:]
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--name")
    ap.add_argument("--expect", help="file holding the expected stdout")
    ap.add_argument("--cases")
    ap.add_argument("--dir", default=".")
    ap.add_argument("--runs", type=int, default=7)
    ap.add_argument("--max-load", type=float, default=0.5)
    ap.add_argument("--timeout", type=float, default=600, help="seconds, per run")
    ap.add_argument("--dry", action="store_true")
    ap.add_argument("--ficus", default=os.path.join(WORK_ROOT, "bin", "elmficHead"), help="recorded, not run")
    ap.add_argument("--json", help="write the measurements here")
    ap.add_argument("--md", help="write the table here (default: stdout)")
    a = ap.parse_args(argv)
    if bool(a.cases) == bool(cmd) or a.runs < 1:
        ap.error("give either --cases or -- CMD, and --runs of at least 1")
    if not os.access(GNU_TIME, os.X_OK):
        ap.error(GNU_TIME + " is missing")

    if a.cases:
        with open(a.cases) as f:
            cases = json.load(f)
        for c in cases:
            c["cmd"] = [w.replace("{dir}", os.path.abspath(a.dir)) for w in c["cmd"]]
    else:
        expect = None
        if a.expect:
            with open(a.expect) as f:
                expect = f.read()
        cases = [{"name": a.name or os.path.basename(cmd[0]), "cmd": cmd, "expect": expect}]

    load = os.getloadavg()[0]
    if not a.dry and load > a.max_load:
        print("bench: load %.2f is above %.2f, nothing timed (--dry checks without timing)" % (load, a.max_load),
              file=sys.stderr)
        return 3

    with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR") or os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        meas = os.path.join(tmp, "time.txt")
        doc = {"dry": a.dry, "environment": environment(a.ficus),
               "programs": [measure(c, a, meas) for c in cases]}
    if a.json:
        with open(a.json, "w") as f:
            json.dump(doc, f, indent=1)
            f.write("\n")
    if a.md:
        with open(a.md, "w") as f:
            f.write(markdown(doc))
    else:
        sys.stdout.write(markdown(doc))
    bad = [r for r in doc["programs"] if r["status"] != "ok"]
    for r in bad:
        print("FAIL %s: %s" % (r["name"], r["error"]))
    print("bench: %d programs, %d failed%s" % (len(doc["programs"]), len(bad), " (dry)" if a.dry else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
