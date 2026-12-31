#!/usr/bin/env python3
"""run.py -- generic timing harness (BENCH-0). Standard library only; needs GNU /usr/bin/time.

  run.py [options] --name NAME [--expect FILE] -- CMD ARGS...
  run.py [options] --cases FILE [--dir DIR]

A cases file is a JSON list of objects:
    name, cmd [...]      required
    expect               stdout text                         (optional)
    expect_file          a file holding the expected stdout  (optional, compared byte for byte)
    stdin                a file to read as stdin             (default: none)
    env                  {"NAME": "value"} added to the environment
    lang                 firmiana, c, rust or haskell: how a thread count is passed (threads.py)
    threads              [1, 8]: the case is run once per count, as NAME@1 and NAME@8
    pool_min             rust: the smallest thread pool to ask for (threads.py)
    metric               "kernel": time the program's kernel, not the process (kernel.py): the median,
                         min, max, spread and noisy status are of it, the wall time is recorded beside it
    label                a remark for the reader, shown after the name in the table
    jobs                 processes the command runs side by side: the noise limit is that of as many threads
    peak_file            a file the command writes its peak memory in MB to (all its processes together): the row's peak
                         in place of the largest process (ccdivided.py)
    runs, timeout        this case's number of runs and seconds per run, instead of --runs and --timeout
    cpus [..]            pin the runs to these CPUs (a case with threads is pinned by threads.py)
    prepare [...]        a command run before every run, outside the timing (a fresh folder for a build)
    layouts, exes        K and the K binaries of a case timed over K code layouts (layouts.py); exes replace cmd[0]
In cmd, stdin, expect_file and env values "{dir}" is --dir, "{ref}" is --ref and "{threads}" the count.

stdout goes to a file in TMPDIR, which is compared after the run and removed.

Each program is run --runs times. Recorded per program: median, min and max wall time (ms), spread
((max - min) / median), peak RSS (/usr/bin/time -v), 1 minute load before and after. Every run must
exit 0 and print the same output (and the expected one, when given).

A row of a reference program gets "reference": versions, flags and sha8 from references.json; a binary (or the tool of a
program built in each run) whose sha8 differs gives the row "note": "reference changed". The environment has the version
text and commit of --firmiana, and the clang of the rows (the one on PATH too, "clang_path", when a row uses it).

The load is checked once, before the first program: above --max-load (0.5) nothing is timed and the
exit status is 3. Later programs see the load of the earlier ones, so read their "load before" with
that in mind.

Noise: around each run /proc/stat is read, and the run's own CPU (rusage of the child, and of this
harness) is subtracted from the busy time of all CPUs: the rest is what other processes used. A run
where that is more than the case's limit of one core is "noisy": --noise (5%) for one thread, and
max(--noise, 2% x t) for a case on t > 1 threads (noise.py). Median, min, max and spread are of the
clean runs only; every run is in the JSON ("samples"). /proc/stat counts in ticks (10 ms), so less
than NOISE_TICKS ticks is never noisy: below 0.4 s the check is coarser than 5%. A program with no
clean run has status "noisy" and no median; that does not change the exit status.

--warmup: before the first program, untimed CPU work until its speed is steady (warmup.py); its chunk times go to
environment.warmup of the JSON. gate.py asks for it: its sets start on a machine that was just waited idle.

--no-load-check: the caller has waited for a quiet machine (gate.py, quiet.sh); the noise check of each
run stays.

Every row also has the CPU time (user + system, the child's rusage) and the cores busy (CPU time /
wall time), medians like the times: "CPU ms" and "cores busy" in the table, cpu_ms and cores_busy in the
JSON, cpu_ms of each run in "samples".

--json and --md are written again after every program, so a stopped run keeps its results.

--dry: no load check, one run per program, NO times recorded (RSS and the output check only).

Wall time is taken around /usr/bin/time, so it includes that process's start (under 1 ms).
Every row has bin_sha8 in the JSON, the sha8 of each binary it times (binguard.py). Two rows of different programs that
run the same compiled bytes stop the run before anything is timed.
Exit status: 0 all ok, 1 a program failed, 2 usage or such a pair of rows, 3 load too high.
"""
import argparse, datetime, filecmp, hashlib, json, os, platform, resource, shutil, signal, statistics, subprocess, sys, tempfile, time

import binguard
import kernel
import layouts
import noise
import references
import threads
import warmup

HERE = os.path.dirname(os.path.abspath(__file__))
WORK_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))   # the workspace: bin/
GNU_TIME = "/usr/bin/time"
RSS_KEY = "Maximum resident set size (kbytes):"
CPU_KEY = "Percent of CPU this job got:"
CLANG = "/usr/bin/clang-23"     # the clang of the rows (compileset.py)
TICK = 1.0 / os.sysconf("SC_CLK_TCK")
NOISE_TICKS = noise.NOISE_TICKS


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


def environment(firmiana, node=False, path_clang=False):
    """path_clang: a row (a development build) uses the clang that is on PATH; it is recorded beside CLANG"""
    return {
        "date": datetime.datetime.now().isoformat(timespec="seconds"),
        "cpu": cpu_model(), "logical_cpus": os.cpu_count(), "kernel": platform.release(),
        "gcc": version(["gcc", "--version"]), "clang": version([CLANG, "--version"]),
        **({"clang_path": version(["clang", "--version"])} if path_clang else {}),
        "tcc": version(["tcc", "-v"]),
        **({"node": version(["node", "--version"])} if node else {}),
        "firmiana": {"path": os.path.realpath(firmiana), "sha8": sha8(firmiana),
                     **references.compiler(firmiana, WORK_ROOT)},
    }


def busy_seconds():
    """CPU time all CPUs have spent not idle: user nice system irq softirq steal (guest is in user)"""
    with open("/proc/stat") as f:
        v = [int(x) for x in f.readline().split()[1:9]]
    return (v[0] + v[1] + v[2] + v[5] + v[6] + v[7]) * TICK


def own_seconds():
    """CPU of this process and of the children it has waited for"""
    return sum(u.ru_utime + u.ru_stime for u in
               (resource.getrusage(w) for w in (resource.RUSAGE_SELF, resource.RUSAGE_CHILDREN)))


def child_seconds():
    """user + system time of the children this process has waited for"""
    u = resource.getrusage(resource.RUSAGE_CHILDREN)
    return u.ru_utime + u.ru_stime


def run_once(case, meas, outpath, timeout):
    """(wall ms, max RSS KiB, CPU percent, CPU ms used by others, kernel ms or None, CPU ms of the run) of one run under
    /usr/bin/time -v; stdout is left in `outpath`"""
    cpus = case.get("cpus")
    env = dict(os.environ, **case.get("env", {}))
    timed_kernel = case.get("metric") == "kernel"
    if timed_kernel:
        env[kernel.PROFILE_VAR] = meas + ".prof"
        if os.path.exists(meas + ".prof"):
            os.remove(meas + ".prof")
    peak_file = case.get("peak_file")
    if peak_file and os.path.exists(peak_file):
        os.remove(peak_file)
    stdin = open(case.get("stdin") or os.devnull, "rb")
    stdout = open(outpath, "wb")
    busy0, own0, child0 = busy_seconds(), own_seconds(), child_seconds()
    t0 = time.monotonic()
    with stdin, stdout:
        p = subprocess.Popen([GNU_TIME, "-v", "-o", meas] + case["cmd"], stdin=stdin, stdout=stdout,
                             stderr=subprocess.PIPE, start_new_session=True,
                             env=env,
                             preexec_fn=(lambda: os.sched_setaffinity(0, cpus)) if cpus else None)
    try:
        _, err = p.communicate(timeout=timeout)
    except BaseException as e:
        os.killpg(p.pid, signal.SIGKILL)      # the program too, not only /usr/bin/time
        p.communicate()
        if isinstance(e, subprocess.TimeoutExpired):
            raise Failed("no result after %g s" % timeout)
        raise
    ms = (time.monotonic() - t0) * 1e3
    others = max(0.0, (busy_seconds() - busy0) - (own_seconds() - own0)) * 1e3
    cpu_ms = (child_seconds() - child0) * 1e3     # the child is reaped: communicate() has waited for it
    if p.returncode != 0:
        raise Failed("exit %d: %s" % (p.returncode, err.decode("utf-8", "replace").strip()[-300:]))
    with open(meas) as f:
        lines = [l.strip() for l in f]
    rss = next(int(l.split(":", 1)[1]) for l in lines if l.startswith(RSS_KEY))
    cpu = next(int(l.split(":", 1)[1].strip().rstrip("%").replace("?", "0")) for l in lines if l.startswith(CPU_KEY))
    if peak_file:
        try:
            with open(peak_file) as f:
                rss = int(f.read()) * 1024
        except (OSError, ValueError) as e:
            raise Failed("no peak memory from the command: %s" % e)
    try:
        inner = kernel.read(meas + ".prof", err) if timed_kernel else None
    except ValueError as e:
        raise Failed(str(e))
    return ms, rss, cpu, others, inner, cpu_ms


def file_hash(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def check_output(case, outpath):
    """raise unless stdout is the expected one; give its hash"""
    def head():
        with open(outpath, "rb") as f:
            return f.read(200)
    if case.get("expect") is not None:
        want = case["expect"].encode("utf-8")
        with open(outpath, "rb") as f:
            if f.read(len(want) + 1) != want:
                raise Failed("output is not the expected one: %r" % head())
    if case.get("expect_file") and not filecmp.cmp(outpath, case["expect_file"], shallow=False):
        raise Failed("output is not that of %s: %r" % (case["expect_file"], head()))
    return file_hash(outpath)


def add_reference(res, case, table, ref):
    """the reference build of a row (references.json) into the row"""
    entry = references.lookup(table, case["name"], case["cmd"][0], ref, WORK_ROOT)
    if entry:
        res["reference"] = entry
        if entry.get("changed"):
            res["note"] = references.CHANGED


def measure(case, a, meas):
    res = {"name": case["name"], "cmd": case["cmd"], "status": "ok", "runs": 0}
    for key in ("metric", "label"):
        if key in case:
            res[key] = case[key]
    add_reference(res, case, a.table, a.ref)
    if "bin_sha8" in case:
        res["bin_sha8"] = case["bin_sha8"]
    samples, rss, cpu, times, first = [], [], [], [], None
    limit = noise.limit_pct(a.noise, case.get("threads") or case.get("jobs"))
    if "threads" in case:
        res["threads"] = case["threads"]
    outpath = meas + ".out"
    exes = case.get("exes")
    if exes:
        res.update(layouts=len(exes), label=" ".join(x for x in (case.get("label"), "%d layouts" % len(exes)) if x))
        plan = layouts.plan(case.get("runs", a.runs), len(exes), a.dry)
    else:
        plan = [None] * (1 if a.dry else case.get("runs", a.runs))
    res["load_before"] = round(os.getloadavg()[0], 2)
    try:
        for layout in plan:
            if "prepare" in case:
                p = subprocess.run(case["prepare"], capture_output=True, text=True, errors="replace")
                if p.returncode:
                    raise Failed("prepare: %s" % (p.stdout + p.stderr).strip()[-300:])
            this = case if layout is None else dict(case, cmd=[exes[layout]] + case["cmd"][1:])
            wall, kib, pct, others, inner, cpu_ms = run_once(this, meas, outpath, case.get("timeout", a.timeout))
            out = check_output(case, outpath)
            os.remove(outpath)
            if first is not None and out != first:
                raise Failed("output differs between runs")
            first = out
            # others_ms is over the whole run, so it is noisy by its share of the run, whatever is timed
            samples.append({"ms": round(wall if inner is None else inner, 3), "others_ms": round(others, 1),
                            "others_pct": round(100 * others / wall, 1),
                            "noisy": noise.is_noisy(others, wall, limit, TICK * 1e3),
                            "cpu_ms": round(cpu_ms, 1)})
            times.append((cpu_ms, wall))
            if layout is not None:
                samples[-1]["layout"] = layout
            if inner is not None:
                samples[-1]["wall_ms"] = round(wall, 3)
            rss.append(kib)
            cpu.append(pct)
    except (Failed, OSError) as e:
        res.update(status="failed", error=str(e))
    res["load_after"] = round(os.getloadavg()[0], 2)
    res["runs"] = len(samples)
    if rss:
        res["peak_rss_kib"] = max(rss)
        res["cpu_pct"] = max(cpu)
    if samples and not a.dry:
        res["samples"] = samples
        res["noise_limit_pct"] = limit
        res.update(noise.cpu_fields(samples, times))
        clean = [x["ms"] for x in samples if not x["noisy"]]
        res["clean_runs"] = len(clean)
        res["others_max_pct"] = max(x["others_pct"] for x in samples)
        over = layouts.summarize(samples, len(exes)) if exes and res["status"] == "ok" else None
        if res["status"] == "ok" and (not clean or (exes and over is None)):
            res["status"] = "noisy"
        elif res["status"] == "ok" and exes:
            res.update(zip(("median_ms", "min_ms", "max_ms", "spread_pct"), over))
            if "metric" in case:
                res["wall_median_ms"] = layouts.summarize([dict(x, ms=x["wall_ms"]) for x in samples], len(exes))[0]
        elif res["status"] == "ok":
            med = statistics.median(clean)
            res.update(median_ms=round(med, 3), min_ms=min(clean), max_ms=max(clean),
                       spread_pct=round(100 * (max(clean) - min(clean)) / med, 1) if med else 0.0)
            if "metric" in case:
                res["wall_median_ms"] = round(statistics.median(
                    x["wall_ms"] for x in samples if not x["noisy"]), 3)
    return res


def expand(cases, dirname, ref):
    """one run case per thread count, placeholders filled in"""
    known = {"name", "cmd", "expect", "expect_file", "stdin", "env", "lang", "threads", "pool_min", "metric", "label", "runs", "timeout",
             "cpus", "prepare", "layouts", "exes", "jobs", "peak_file"}
    out = []
    for case in cases:
        if set(case) - known:
            raise ValueError("case %s: unknown keys %s" % (case.get("name"), sorted(set(case) - known)))
        if case.get("metric", "kernel") != "kernel":
            raise ValueError("case %s: unknown metric %r" % (case.get("name"), case["metric"]))
        for n in case.get("threads", [None]):
            def fill(w):
                w = w.replace("{dir}", dirname).replace("{ref}", ref)
                return w if n is None else w.replace("{threads}", str(n))
            c = dict(case, cmd=[fill(w) for w in case["cmd"]],
                     env={k: fill(v) for k, v in case.get("env", {}).items()})
            for key in ("stdin", "expect_file"):
                if case.get(key):
                    c[key] = fill(case[key])
            if n is not None:
                c.update(name="%s@%d" % (case["name"], n), threads=n, cpus=threads.cpus(n))
                c["cmd"], c["env"] = threads.apply(case.get("lang"), n, c["cmd"], c["env"], case.get("pool_min", 1))
            out.append(c)
    return out


def markdown(doc):
    env = doc["environment"]
    cell = lambda r, k, fmt: fmt % r[k] if k in r else "-"
    tool = lambda t: env[t]["version"] if env[t] else "not found"
    out = ["%s%s. %s (%d logical CPUs), Linux %s." % ("DRY RUN, no times. " if doc["dry"] else "",
           env["date"], env["cpu"], env["logical_cpus"], env["kernel"]),
           "gcc: %s. clang: %s. tcc: %s. Firmiana: %s (sha8 %s)." % (
               tool("gcc"), tool("clang"), tool("tcc"), os.path.basename(env["firmiana"]["path"]), env["firmiana"]["sha8"]),
           *(["Node: %s." % tool("node")] if "node" in env else []),
           *(["", layouts.NOTE] if any("layouts" in r for r in doc["programs"]) else []),
           "",
           "| program | metric | runs | clean | others max % | median ms | min ms | max ms | spread % | wall median ms | CPU ms | cores busy | peak RSS MB | CPU % | load before | load after | status |",
           "|---|---|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|---|"]
    for r in doc["programs"]:
        mb = "%.1f" % (r["peak_rss_kib"] / 1024) if "peak_rss_kib" in r else "-"
        out.append("| %s | %s | %d | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %s | %.2f | %.2f | %s |" % (
            r["name"] + (" (%s)" % r["label"] if "label" in r else ""), r.get("metric", "wall"), r["runs"], cell(r, "clean_runs", "%d"), cell(r, "others_max_pct", "%.1f"),
            cell(r, "median_ms", "%.1f"), cell(r, "min_ms", "%.1f"), cell(r, "max_ms", "%.1f"), cell(r, "spread_pct", "%.1f"),
            cell(r, "wall_median_ms", "%.1f"),
            cell(r, "cpu_ms", "%.1f"), cell(r, "cores_busy", "%.2f"), mb, cell(r, "cpu_pct", "%d"), r["load_before"], r["load_after"], r["status"]))
    return "\n".join(out) + "\n"


def write_results(a, doc):
    if a.json:
        with open(a.json, "w") as f:
            json.dump(doc, f, indent=1)
            f.write("\n")
    if a.md:
        with open(a.md, "w") as f:
            f.write(markdown(doc))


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
    ap.add_argument("--ref", default=os.path.join(WORK_ROOT, "bench", "ref"))
    ap.add_argument("--only", help="comma separated: cases whose name holds one of these")
    ap.add_argument("--runs", type=int, default=7)
    ap.add_argument("--max-load", type=float, default=0.5)
    ap.add_argument("--noise", type=float, default=5.0, help="percent of one core others may use (one thread; see noise.py)")
    ap.add_argument("--timeout", type=float, default=600, help="seconds, per run")
    ap.add_argument("--dry", action="store_true")
    ap.add_argument("--no-load-check", action="store_true")
    ap.add_argument("--warmup", action="store_true", help="untimed CPU work before the first run, until steady (warmup.py)")
    ap.add_argument("--firmiana", default=os.path.join(WORK_ROOT, "bin", "elmficHead"), help="recorded, not run")
    ap.add_argument("--json", help="write the measurements here")
    ap.add_argument("--md", help="write the table here (default: stdout)")
    a = ap.parse_args(argv)
    if bool(a.cases) == bool(cmd) or a.runs < 1:
        ap.error("give either --cases or -- CMD, and --runs of at least 1")
    if not os.access(GNU_TIME, os.X_OK):
        ap.error(GNU_TIME + " is missing")

    if a.cases:
        with open(a.cases) as f:
            try:
                cases = expand(json.load(f), os.path.abspath(a.dir), os.path.abspath(a.ref))
            except ValueError as e:
                ap.error(str(e))
    else:
        cases = [{"name": a.name or os.path.basename(cmd[0]), "cmd": cmd, "expect_file": a.expect}]
    if a.only:
        cases = [c for c in cases if any(w in c["name"] for w in a.only.split(","))]
        if not cases:
            ap.error("--only matches no case")
    same = binguard.check(cases)     # before anything is timed: a row never runs another program's binary
    if same:
        for text in same:
            print("FAIL " + text)
        return 2

    a.table = references.load()
    load = os.getloadavg()[0]
    if not (a.dry or a.no_load_check) and load > a.max_load:
        print("bench: load %.2f is above %.2f, nothing timed (--dry checks without timing)" % (load, a.max_load),
              file=sys.stderr)
        return 3

    with tempfile.TemporaryDirectory(dir=os.environ.get("TMPDIR") or os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        meas = os.path.join(tmp, "time.txt")
        doc = {"dry": a.dry, "environment": environment(a.firmiana, any(os.path.basename(c["cmd"][0]) == "node" for c in cases),
                                                any("clang" in c["cmd"][1:] for c in cases)),
               "programs": []}
        if a.warmup and not a.dry:
            doc["environment"]["warmup"] = warmup.warm()
            print(warmup.line(doc["environment"]["warmup"]), flush=True)
        for c in cases:
            doc["programs"].append(measure(c, a, meas))
            write_results(a, doc)
    if not a.md:
        sys.stdout.write(markdown(doc))
    bad = [r for r in doc["programs"] if r["status"] == "failed"]
    for r in bad:
        print("FAIL %s: %s" % (r["name"], r["error"]))
    print("bench: %d programs, %d failed%s" % (len(doc["programs"]), len(bad), " (dry)" if a.dry else ""))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
