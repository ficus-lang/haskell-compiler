#!/usr/bin/env python3
"""compare.py -- T5-A4: two or more compiler binaries on the typed corpus (and the cases of tests/types).

  compare.py identity --ref BIN --elm BIN [--elm BIN] --elm-home DIR --work DIR [--jobs 2] [--types tests/types/cases] PATH...
      every project with every binary: exit status and full text of the compiler (error reports included), the JavaScript
      (dev and --optimize, applications and cases), the type dump (x.types) and every .elmi and .elmo file must be
      byte-identical to the reference's
  compare.py time --ref BIN --elm BIN [--elm BIN] --elm-home DIR --work DIR [--rounds 3] [--maxload 2] PATH...
      wall and CPU time of the two compiles of firmiana-tests/typed_check.py (recorder off, recorder on), one process at a
      time, the binaries alternating per project with a rotating order; a round starts when the load is below --maxload;
      medians over the rounds; with `perf`, user instructions too (they repeat to 0.1 % whatever else runs)

Each binary has an ELM_HOME of its own (a copy of --elm-home), warm before anything is timed.
"""
import argparse, hashlib, json, os, re, resource, shutil, statistics, subprocess, sys, threading, time
from concurrent.futures import ThreadPoolExecutor
sys.path.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "firmiana-tests"))
import typed_check

TEMPLATE = {"type": "application", "source-directories": ["."], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}},
            "test-dependencies": {"direct": {}, "indirect": {}}}


def projects(paths, types):
    """(name, directory, entry files, has JavaScript)"""
    out = []
    for p in typed_check.find_projects(paths):
        files = typed_check.exposed_files(p)
        name = "/".join(os.path.abspath(p).split("/")[-2:])
        if files:
            out.append((name, p, files, False))
        elif files is None:      # an application
            mains = [os.path.join(d, f) for d, _, fs in os.walk(os.path.join(p, "src")) for f in fs if f == "Main.elm" and "elm-stuff" not in d]
            if mains:
                out.append((name, p, [os.path.relpath(mains[0], p)], True))
    if types:
        for c in sorted(os.listdir(types)):
            d = os.path.join(types, c)
            for e in ("Main.fmn", "Main.elm"):
                if os.path.exists(os.path.join(d, e)):
                    out.append(("types/" + c, d, [e], True))
                    break
    return out


def prepare(proj, dst):
    shutil.rmtree(dst, ignore_errors=True)
    shutil.copytree(proj, dst, ignore=shutil.ignore_patterns("elm-stuff", ".git", "node_modules", "case.json"))
    if not os.path.exists(os.path.join(dst, "elm.json")):
        json.dump(TEMPLATE, open(os.path.join(dst, "elm.json"), "w"))


def compile_(elm, files, out, cwd, home, limit=180, prefix=()):
    env = dict(os.environ, ELM_HOME=home, NO_COLOR="1", GHCRTS="-M5g")
    try:
        p = subprocess.run(list(prefix) + [elm, "make"] + files + out, cwd=cwd, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=limit)
        return p.returncode, p.stdout + b"\n--stderr--\n" + p.stderr
    except subprocess.TimeoutExpired:
        return 124, b"timeout"


def digest(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()[:20] if os.path.exists(path) else "absent"


def objects(d):
    r = {}
    for base, _, fs in os.walk(os.path.join(d, "elm-stuff")):
        for f in fs:
            if f.endswith((".elmi", ".elmo")):
                q = os.path.join(base, f)
                r[os.path.relpath(q, d)] = digest(q)
    return r


PROGRESS = re.compile(r"^(Verifying dependencies( \(\d+/\d+\)| \.\.\.)?|Compiling( \.\.\.| \(\d+\))|\s+)+")
DONE = re.compile(r"^(|Dependencies ready!|Starting downloads.*|Success!.*)$")


def report(text):
    """the compiler's text without its progress (it depends on what the package cache holds and on the scheduling of the
    reporting thread, which may also print before the text of a line)"""
    lines = [PROGRESS.sub("", l).rstrip() if l.startswith(("Verifying", "Compiling", " " * 20)) else l.rstrip()
             for l in text.decode("utf-8", "replace").replace("\r", "\n").split("\n")]
    return "\n".join(l for l in lines if not DONE.match(l))


def observe(elm, job, work, home):
    name, proj, files, js = job
    d = os.path.join(work, "p")
    seen = {}
    modes = [("check", ["--output=/dev/null"])] + ([("js", ["--output=x.js"]), ("opt", ["--optimize", "--output=x.js"])] if js else []) + [("typed", ["--output=x.types"])]
    for mode, out in modes:
        prepare(proj, d)
        rc, text = compile_(elm, files, out, d, home)
        seen[mode + " rc"] = rc
        seen[mode + " text"] = report(text)
        if mode != "check":
            seen[mode + " output"] = digest(os.path.join(d, out[-1].split("=")[1]))
        for k, v in objects(d).items():
            seen[mode + " " + k] = v
    shutil.rmtree(d, ignore_errors=True)
    return seen


def homes(args, n):
    r = {}
    for e in args.bins:
        for i in range(n):
            h = os.path.join(args.work, "home-%s-%d" % (os.path.basename(e), i))
            if not os.path.exists(h):
                subprocess.run(["cp", "-r", "--reflink=auto", args.elm_home, h], check=True)
            r[e, i] = h
    return r


def identity(args, jobs):
    hs = homes(args, args.jobs)
    ids = {}
    lock = threading.Lock()

    def one(job):
        with lock:
            i = ids.setdefault(threading.get_ident(), len(ids))
        res = {}
        for e in args.bins:
            w = os.path.join(args.work, "w%d" % i)      # the same path for every binary
            os.makedirs(w, exist_ok=True)
            res[e] = observe(e, job, w, hs[e, i])
        return job[0], res

    differ = {e: 0 for e in args.bins[1:]}
    rejected = files = 0
    with ThreadPoolExecutor(args.jobs) as ex:
        for name, res in ex.map(one, jobs):
            ref = res[args.bins[0]]
            rejected += ref["check rc"] != 0
            files += sum(1 for k in ref if k.endswith((".elmi", ".elmo", "output")))
            for e in args.bins[1:]:
                bad = sorted(k for k in set(ref) | set(res[e]) if ref.get(k) != res[e].get(k))
                if bad:
                    differ[e] += 1
                    print("DIFF %s %s: %s" % (os.path.basename(e), name, ", ".join(bad[:6])), flush=True)
                    for k in bad[:2]:
                        print("   ref: %r\n   new: %r" % (str(ref.get(k))[-300:], str(res[e].get(k))[-300:]), flush=True)
    for e in args.bins[1:]:
        print("identity %s vs %s: %d projects (%d rejected), %d output files, %d differ"
              % (os.path.basename(e), os.path.basename(args.bins[0]), len(jobs), rejected, files, differ[e]), flush=True)
    return 1 if any(differ.values()) else 0


PERF = ["perf", "stat", "-x,", "-e", "instructions:u", "-o"]


def timing(args, jobs):
    hs = homes(args, 1)
    d, perf = os.path.join(args.work, "t"), os.path.join(args.work, "perf.txt")
    outs = (["--output=/dev/null"], ["--output=x.types"])
    if not args.warm:
        for e in args.bins:
            for _, proj, files, _ in jobs:
                prepare(proj, d)
                compile_(e, files, outs[0], d, hs[e, 0])
    rounds = []
    for r in range(args.rounds):
        t0 = time.time()
        while os.getloadavg()[0] >= args.maxload and time.time() - t0 < args.maxwait:
            time.sleep(10)
        print("round %d: load %.2f after %d s" % (r + 1, os.getloadavg()[0], time.time() - t0), flush=True)
        wall, cpu, ins = ({e: 0.0 for e in args.bins} for _ in range(3))
        peak = 0.0
        for n, (_, proj, files, _) in enumerate(jobs):
            k = (n + r) % len(args.bins)
            for e in args.bins[k:] + args.bins[:k]:
                for out in outs:
                    prepare(proj, d)
                    c0, w0 = resource.getrusage(resource.RUSAGE_CHILDREN), time.perf_counter()
                    compile_(e, files, out, d, hs[e, 0], prefix=PERF + [perf] if args.perf else ())
                    w1, c1 = time.perf_counter(), resource.getrusage(resource.RUSAGE_CHILDREN)
                    wall[e] += w1 - w0
                    cpu[e] += c1.ru_utime + c1.ru_stime - c0.ru_utime - c0.ru_stime
                    if args.perf:
                        ins[e] += sum(float(l.split(",")[0]) / 1e9 for l in open(perf) if ",instructions" in l)
            peak = max(peak, os.getloadavg()[0])
        rounds.append((wall, cpu, ins))
        print("  " + "  ".join("%s wall %.1f cpu %.1f ins %.0f" % (os.path.basename(e), wall[e], cpu[e], ins[e]) for e in args.bins) + "  (highest load %.2f)" % peak, flush=True)
    for what, i in (("wall s", 0), ("cpu s", 1)) + ((("10^9 user instructions", 2),) if args.perf else ()):
        med = {e: statistics.median(x[i][e] for x in rounds) for e in args.bins}
        ref = med[args.bins[0]]
        print("median %s: " % what + "  ".join("%s %.1f (%+.2f%%)" % (os.path.basename(e), med[e], 100 * (med[e] / ref - 1)) for e in args.bins), flush=True)
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=("identity", "time"))
    ap.add_argument("--ref", required=True); ap.add_argument("--elm", action="append", required=True)
    ap.add_argument("--elm-home", required=True); ap.add_argument("--work", required=True)
    ap.add_argument("--jobs", type=int, default=2); ap.add_argument("--types"); ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--every", type=int, default=1, help="only every Nth project")
    ap.add_argument("--rounds", type=int, default=3); ap.add_argument("--maxload", type=float, default=2.0)
    ap.add_argument("--maxwait", type=int, default=7200); ap.add_argument("--warm", action="store_true", help="the homes in --work are warm")
    ap.add_argument("paths", nargs="+")
    args = ap.parse_args()
    args.perf = shutil.which("perf") is not None
    args.bins = [os.path.abspath(b) for b in [args.ref] + args.elm]
    args.work = os.path.abspath(args.work)
    os.makedirs(args.work, exist_ok=True)
    jobs = projects(args.paths, args.types if args.what == "identity" else None)[:: args.every]
    if args.limit:
        jobs = jobs[: args.limit]
    return (identity if args.what == "identity" else timing)(args, jobs)


if __name__ == "__main__":
    sys.exit(main())
