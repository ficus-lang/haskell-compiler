#!/usr/bin/env python3
"""e1corpus.py --new EXE --ref EXE [--work DIR] [--jobs 2] [--limit N] [--timeout 300] [PATH ...]
T5-E2: the translated compiler (NEW, e1build.py) against the Haskell one (REF) on projects: `corpus/pkgs-sample`, `corpus/apps`,
ElmFiccusSamples and the like (find_projects of typed_check.py: a project itself or a directory of them, one or two levels down).
  Order: worker w runs jobs w, w + JOBS, ... in that order, each with its own home per compiler, so the state of a home when a project
  runs does not depend on timing (T5-E3).
  application   `make ENTRY --output=x.c`, one run for each entry file with a `main` (src/*.elm, src/*.fmn), C text compared
  package       `make EXPOSED... --output=x.js`: every exposed module is compiled, the JavaScript compared
and `init` once. Compared: the exit code, the text (colours, progress lines and timing removed), the output file byte for byte.
Each compiler has its own ELM_HOME per worker, a copy of elm-home-difftest (no shared caches), each run its own copy of the
project. Every program runs under systemd-run (MemoryMax=10G, no swap) with a timeout.
Verdicts: SAME, BOTH_REJECT_SAME (same exit code and text), DIFF_EXIT, DIFF_TEXT (both reject, texts differ), DIFF_OUTPUT (both
accept, files differ), TIMEOUT, CRASH (killed by a signal). Results go to WORK/e1corpus.json; the files of every difference to
WORK/diff/NAME/{new,ref}."""
import argparse, json, os, re, shutil, subprocess, sys, tempfile, threading, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
W = os.path.dirname(ROOT) if os.path.isdir(os.path.join(os.path.dirname(ROOT), "targets")) else ROOT
HOME_SRC = os.path.join(W, "elm-home-difftest", "0.19.3")
sys.path.insert(0, os.path.join(ROOT, "firmiana-tests"))
from typed_check import find_projects, exposed_files, normalize


def sysrun(cmd, cwd, env, timeout, stdin=None):
    """(exit code, output, CPU s)"""
    tf = tempfile.NamedTemporaryFile(delete=False, dir=env.get("TMPDIR"), suffix=".time"); tf.close()
    try:
        p = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--",
                            "/usr/bin/time", "-f", "%U %S", "-o", tf.name, "timeout", str(timeout)] + cmd,
                           cwd=cwd, env=env, capture_output=True, input=stdin)
        t = open(tf.name).read().strip().split("\n")[-1].split()
        cpu = float(t[0]) + float(t[1]) if len(t) == 2 else 0.0
        return p.returncode, (p.stdout + p.stderr).decode("utf-8", "replace"), cpu
    finally:
        os.unlink(tf.name)


def entries(proj):
    """(kind, [(label, args, output file)])"""
    j = json.load(open(os.path.join(proj, "elm.json"), encoding="utf-8"))
    if j.get("type") == "package":
        files = exposed_files(proj)
        return "package", ([("exposed", files, "x.js")] if files else [])
    out = []
    for d in j.get("source-directories", ["src"]):
        base = os.path.join(proj, d)
        for f in sorted(os.listdir(base)) if os.path.isdir(base) else []:
            if f.endswith((".elm", ".fmn")):
                src = open(os.path.join(base, f), encoding="utf-8", errors="replace").read()
                if re.search(r"^main\s*[:=]", src, re.M): out.append((f, [os.path.join(d, f)], "x.c"))
    return "application", out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--new", required=True); ap.add_argument("--ref", required=True)
    ap.add_argument("--work", default=os.path.join(os.environ.get("TMPDIR", "/tmp"), "t5-e1-corpus"))
    ap.add_argument("--jobs", type=int, default=2); ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--timeout", type=int, default=300)
    ap.add_argument("--skip-init", action="store_true")
    ap.add_argument("--types", action="store_true", help="T5-E3: every run is `make FILES --output=x.types` (the type dump), compared byte for byte")
    ap.add_argument("paths", nargs="+")
    a = ap.parse_args()
    comps = {"new": os.path.abspath(a.new), "ref": os.path.abspath(a.ref)}
    work = os.path.abspath(a.work); shutil.rmtree(work, ignore_errors=True); os.makedirs(work)
    homes = threading.local(); count = [0]; lock = threading.Lock()

    def home(k):
        if not hasattr(homes, "d"):
            with lock: count[0] += 1; n = count[0]
            homes.d = {}
            for kk in comps:
                d = os.path.join(work, "home-%s-%d" % (kk, n)); os.makedirs(d)
                subprocess.run(["cp", "-r", "--reflink=auto", HOME_SRC, d + "/"], check=True); homes.d[kk] = d
        return homes.d[k]

    def env_for(k):
        e = dict(os.environ, ELM_HOME=home(k), CC="gcc")
        for x in ("FIRMIANA_HOME", "FMN_FLAGS", "FMN_FLAGS_FILE", "FIRMIANA_SELFHOST"): e.pop(x, None)
        e["PATH"] = ":".join(p for p in e.get("PATH", "").split(":") if "wasi-sdk" not in p)
        return e

    def one(job):
        proj, label, args, outname = job
        name = os.path.relpath(proj, W) + ("#" + label if label != "exposed" else "")
        r = {"name": name, "out": outname}
        got = {}
        for k, exe in comps.items():
            d = os.path.join(work, "run", "%s-%s" % (re.sub(r"[^A-Za-z0-9_.-]", "_", name), k))
            shutil.copytree(proj, d, ignore=shutil.ignore_patterns("elm-stuff", ".git", "node_modules", "x.c", "x.js", "x.types"))
            t0 = time.time()
            rc, text, cpu = sysrun([exe, "make"] + args + ["--output=" + outname], d, env_for(k), a.timeout)
            p = os.path.join(d, outname)
            got[k] = (rc, normalize(text), open(p, "rb").read() if rc == 0 and os.path.exists(p) else None, cpu, d)
            r["cpu_" + k] = round(cpu, 2); r["exit_" + k] = rc
        n, f = got["new"], got["ref"]
        if 124 in (n[0], f[0]): r["verdict"] = "TIMEOUT"
        elif n[0] < 0 or f[0] < 0 or n[0] > 128 or f[0] > 128: r["verdict"] = "CRASH"
        elif n[0] != f[0] and (n[0] == 0 or f[0] == 0 or True): r["verdict"] = "DIFF_EXIT"
        elif n[0] != 0: r["verdict"] = "BOTH_REJECT_SAME" if n[1] == f[1] else "DIFF_TEXT"
        else: r["verdict"] = "SAME" if n[2] == f[2] else "DIFF_OUTPUT"
        if r["verdict"] not in ("SAME", "BOTH_REJECT_SAME"):
            keep = os.path.join(work, "diff", re.sub(r"[^A-Za-z0-9_.-]", "_", name))
            for k, g in (("new", n), ("ref", f)):
                os.makedirs(os.path.join(keep, k), exist_ok=True)
                open(os.path.join(keep, k, "text.txt"), "w").write("exit %d\n%s\n" % (g[0], g[1]))
                if g[2] is not None: open(os.path.join(keep, k, outname), "wb").write(g[2])
            r["kept"] = keep
        for g in got.values(): shutil.rmtree(g[4], ignore_errors=True)
        return r

    results = {}
    if not a.skip_init:
        outs = {}
        for k, exe in comps.items():
            d = os.path.join(work, "init", k); os.makedirs(d)
            rc, text, _ = sysrun([exe, "init"], d, env_for(k), 60, stdin=b"y\n")
            files = {os.path.relpath(os.path.join(p, f), d): open(os.path.join(p, f), "rb").read() for p, _, fs in os.walk(d) for f in fs}
            outs[k] = (rc, normalize(text), files)
        results["init"] = "SAME" if outs["new"] == outs["ref"] else "DIFF"
        print("init: %s (exit %d/%d, files %s)" % (results["init"], outs["new"][0], outs["ref"][0], ", ".join(sorted(outs["ref"][2]))), flush=True)
    jobs = []
    for p in a.paths:
        for proj in find_projects([p]):
            kind, es = entries(proj)
            jobs += [(proj, l, ar, "x.types" if a.types else o) for l, ar, o in es]
    if a.limit: jobs = jobs[:a.limit]
    print("%d runs over %d projects" % (len(jobs), len({j[0] for j in jobs})), flush=True)
    # T5-E3: the shared package home of a worker (a copy per compiler) changes with every project that downloads a package, so the
    # order of the projects in a home is fixed: worker w runs jobs w, w + JOBS, ... one after the other. Before, the next free worker
    # took the next job and a progress line ("● author/package 1.2.3", printed for the project that downloads it) moved with the timing.
    rows = [None] * len(jobs); done = [0]

    def worker(w):
        for i in range(w, len(jobs), a.jobs):
            r = one(jobs[i]); rows[i] = r
            with lock:
                done[0] += 1
                if r["verdict"] not in ("SAME", "BOTH_REJECT_SAME"): print("%-18s %s (%s)" % (r["verdict"], r["name"], r.get("kept", "")), flush=True)
                elif done[0] % 25 == 0: print("%d/%d" % (done[0], len(jobs)), flush=True)

    with ThreadPoolExecutor(a.jobs) as ex:
        for f in [ex.submit(worker, w) for w in range(a.jobs)]: f.result()
    tally = {}
    for r in rows: tally[r["verdict"]] = tally.get(r["verdict"], 0) + 1
    cn = sum(r["cpu_new"] for r in rows); cr = sum(r["cpu_ref"] for r in rows)
    results.update({"rows": rows, "tally": tally, "cpu_new": round(cn, 1), "cpu_ref": round(cr, 1)})
    json.dump(results, open(os.path.join(work, "e1corpus.json"), "w"), indent=1)
    print("e1corpus: %s; CPU new %.0f s, ref %.0f s" % (", ".join("%d %s" % (v, k) for k, v in sorted(tally.items())), cn, cr))
    return 1 if any(k not in ("SAME", "BOTH_REJECT_SAME") for k in tally) else 0


if __name__ == "__main__":
    sys.exit(main())
