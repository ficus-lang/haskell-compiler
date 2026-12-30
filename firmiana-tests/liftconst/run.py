#!/usr/bin/env python3
"""run.py -- LIFT-const (Firmiana.Mono.LiftConst, docs/LIFT-CONST-NOTE.md): closed, total and cheap constant expressions of function bodies
become top level values, built once.

cases/*: a Main module each, one or more points of the note. Comment lines (checked in the FIRMIANA_LIFT_STATS=1 report of the --rc compile;
a name matches as a prefix, so `author/project:Main.lambda` stands for the lambdas):
  -- LIFT name           at least one expression of the function is lifted
  -- NOLIFT name         none is
  -- REFUSE name text    an expression of the function is refused, the reason contains the text
  -- SHARED              fewer values than lifted sites (equal expressions share one value)
  -- FLOATS              equal values of Known's rule F were shared
  -- FEWER               the lifted program allocates less than the one built with FIRMIANA_NO_LIFT=1
  -- MUTATE              FIRMIANA_RC_MUTATE faults of the lifted program (dups and drops, reuses, splits), all rejected by "rc check:"
Each case is built --rc (lifted), --rc with FIRMIANA_NO_LIFT=1, and --no-rc (lifted, on the specializer's output), and run: gcc and clang with
ASan + UBSan, FMN_CHECK and FMN_STATS (0 live at the end), gcc with FMN_DROP_ALL (0 bad, 0 live), the unlifted one, --no-rc by gcc -O2 and by
clang with ASan + UBSan; no warning of gcc -Wall -Wextra -pedantic under --rc. Every output equals expected/NAME.out: for NAME.elm Elm
0.19.3's output (--golden; compared again when --ref is given), for NAME.fmn the output of the compiler before LIFT-const (--golden-fmn BIN).
Random programs (gen.py, --programs N from --seed S): Elm's output against the lifted C, --rc gcc ASan + UBSan 0 live, --rc clang -O2, and
--no-rc gcc -O2. Programs run under systemd-run (memcap rule).

  python3 firmiana-tests/liftconst/run.py --elm BIN --elm-home DIR --ref ELM0193 [--only L01Parser,random] [--programs 60] [--seed 1] [--keep]"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor
os.environ["FMN_STRICT_CHECKS"] = "1"      # CHECK-FALLBACK: a program that a checker refuses is an error

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE); import gen  # noqa: E402
WS = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
RUN3 = os.path.join(HERE, "..", "effects3", "ref", "run3.js")
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--", "timeout", "300"]
BASE = ["-std=c99", "-ffp-contract=off", "-I", os.path.join(HERE, "..", "..", "targets", "c")]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-DFMN_CHECK", "-DFMN_STATS", "-w"]
WARN = ["-O2", "-Wall", "-Wextra", "-pedantic", "-Wno-unused-function", "-Wno-unused-parameter", "-Wno-unused-variable"]
PKGS = {"elm/bytes": "1.0.8", "elm/core": "1.0.5", "elm/json": "1.1.3", "elm/parser": "1.1.0", "elm/random": "1.0.0", "elm/time": "1.0.0", "elm/url": "1.0.0"}
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": PKGS, "indirect": {}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
SWITCHES = ("FIRMIANA_NO_LIFT", "FIRMIANA_LIFT_STATS", "FIRMIANA_LIFT_WORK", "FIRMIANA_RC_MUTATE", "FIRMIANA_MT", "FMN_FLAGS", "FMN_PORTS_IN")
NOISE = ("FMN_STATS", "FMN_DROP_ALL", "FMN_CHECK")


class Case:
    def __init__(self, work, name, path=None, text=None):
        self.name, self.bad = name, []
        self.src = text if text is not None else open(path).read()
        self.ext = os.path.splitext(path)[1] if path else ".elm"
        self.d = os.path.join(work, name); os.makedirs(os.path.join(self.d, "src"))
        open(os.path.join(self.d, "src", "Main" + self.ext), "w").write(self.src)
        json.dump(ELM_JSON, open(os.path.join(self.d, "elm.json"), "w"))
        self.env = {k: v for k, v in os.environ.items() if k not in SWITCHES}
        self.env.update(FMN_TIME="1700000000000", TZ="UTC")

    def words(self, key): return re.findall(r"^-- %s(?: (.+))?$" % key, self.src, re.M)

    def make(self, elm, home, out, *flags, **env):
        e = dict(self.env, ELM_HOME=home, **env)
        p = subprocess.run(CAP + [elm, "make", "src/Main" + self.ext, "--output=" + out, *flags], cwd=self.d, env=e, capture_output=True, text=True)
        return p.returncode, p.stdout + p.stderr

    def c_run(self, c, cc, flags, env=None):
        exe = "%s-%s-%d" % (c[:-2], cc, abs(hash(tuple(flags))) % 10 ** 6)
        b = subprocess.run(CAP + [cc] + BASE + flags + [c, "-o", exe, "-lm", "-lpthread"], cwd=self.d, capture_output=True, text=True)
        if b.returncode: self.bad.append("%s %s: %s" % (cc, c, b.stderr[-600:])); return None
        if b.stderr.strip() and "-Wall" in flags: self.bad.append("%s %s warns: %s" % (cc, c, b.stderr[:600]))
        r = subprocess.run(CAP + ["./" + exe], cwd=self.d, env=dict(self.env, **(env or {})), capture_output=True, text=True)
        out = "".join(l for l in r.stdout.splitlines(True) if not l.startswith(NOISE))
        if r.returncode: self.bad.append("%s %s: exit %d: %s" % (cc, c, r.returncode, r.stderr[-900:]))
        return out, r.stderr

    def node(self, ref, home):
        rc, msg = self.make(ref, home, "elm.js")
        if rc: self.bad.append("elm: " + msg[-900:]); return None
        r = subprocess.run(CAP + ["node", RUN3, "elm.js", "Main"], cwd=self.d, env=self.env, capture_output=True, text=True)
        if r.returncode: self.bad.append("node: " + r.stderr[-600:]); return None
        return r.stdout

    def same(self, what, got, want):
        if got is None or got == want: return
        g, w = got.splitlines(), want.splitlines()
        at = next((i for i, (x, y) in enumerate(zip(g, w)) if x != y), min(len(g), len(w)))
        self.bad.append("%s: line %d: got %r, expected %r" % (what, at + 1, (g + ["(end)"])[at][:300], (w + ["(end)"])[at][:300]))

    def live(self, what, err):
        if not re.search(r"FMN_STATS: allocs \d+ live 0 ", err): self.bad.append("%s: not 0 live: %s" % (what, err[-300:]))


def allocs(err):
    m = re.search(r"FMN_STATS: allocs (\d+)", err)
    return int(m.group(1)) if m else -1


def report(text):
    """the FIRMIANA_LIFT_STATS report: (sites, values, floats shared, lifted owners, refusals (owner, reason))"""
    lines = re.findall(r"^FIRMIANA_LIFT_STATS: (.*)$", text, re.M)
    head = next((l for l in lines if l.startswith("lifted ")), "")
    m = re.match(r"lifted (\d+) sites into (\d+) values, (\d+) refused, (\d+) rule F", head)
    sites, values, _, floats = (int(x) for x in m.groups()) if m else (0, 0, 0, 0)
    lifts = [l.split(": ")[0][5:] for l in lines if l.startswith("lift ")]
    refused = [(l.split(": ")[0][7:], l) for l in lines if l.startswith("refuse ")]
    return sites, values, floats, lifts, refused, "lift-order-fallback" in lines


def check_report(c, text):
    sites, values, floats, lifts, refused, fallback = report(text)
    if fallback: c.bad.append("lift-order-fallback")
    for n in c.words("LIFT"):
        if not any(o.startswith(n) for o in lifts): c.bad.append("nothing of %s lifted" % n)
    for n in c.words("NOLIFT"):
        if any(o.startswith(n) for o in lifts): c.bad.append("%s lifted" % n)
    for w in c.words("REFUSE"):
        n, why = w.split(" ", 1)
        if not any(o.startswith(n) and why in l for o, l in refused): c.bad.append("no refusal of %s for %r" % (n, why))
    if c.words("SHARED") and not values < sites: c.bad.append("nothing shared: %d sites, %d values" % (sites, values))
    if c.words("FLOATS") and not floats: c.bad.append("no rule F value shared")
    return "%d sites, %d values, %d refused" % (sites, values, len(refused))


def one_case(a, work, f):
    c = Case(work, os.path.splitext(f)[0], os.path.join(HERE, "cases", f))
    want = open(os.path.join(HERE, "expected", c.name + ".out")).read()
    note = ""
    for out, flags, env in (("e.c", ["--rc"], {"FIRMIANA_LIFT_STATS": "1"}), ("n.c", ["--rc"], {"FIRMIANA_NO_LIFT": "1", "FIRMIANA_LIFT_STATS": "1"}),
                            ("p.c", ["--no-rc"], {"FIRMIANA_LIFT_STATS": "1"})):
        rc, msg = c.make(a.elm, a.elm_home, out, *flags, **env)
        if rc: c.bad.append("compiler %s: %s" % (out, msg[-900:])); return c, ""
        if out == "e.c": note = check_report(c, msg)
        if out == "n.c" and "FIRMIANA_LIFT_STATS:" in msg: c.bad.append("a report with FIRMIANA_NO_LIFT=1")
        if out == "p.c": note += "; no-rc %d sites" % report(msg)[0]
    if c.ext == ".elm" and a.ref: c.same("Elm", c.node(a.ref, a.elm_home), want)
    one = {"FMN_WORKERS": "0"}      # the registry of FMN_DROP_ALL has no lock
    runs = {}
    for what, file, cc, flags, env in (("rc gcc san", "e.c", "gcc", SAN, {}), ("rc clang san", "e.c", "clang", SAN, {}), ("rc gcc drop-all", "e.c", "gcc", SAN + ["-DFMN_DROP_ALL"], one),
                                       ("rc gcc", "e.c", "gcc", WARN, {}), ("unlifted", "n.c", "gcc", SAN, {}), ("no-rc gcc", "p.c", "gcc", ["-O2", "-w"], {}),
                                       ("no-rc clang san", "p.c", "clang", ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-w"], dict(ASAN_OPTIONS="detect_leaks=0"))):
        r = c.c_run(file, cc, flags, env)
        if r is None: continue
        runs[what] = r; c.same(what, r[0], want)
        if flags[:len(SAN)] == SAN: c.live(what, r[1])
        if "-DFMN_DROP_ALL" in flags and "0 bad, 0 live after the free" not in r[1]: c.bad.append("drop-all: " + r[1][-300:])
    if "rc gcc san" in runs and "unlifted" in runs:
        x, y = allocs(runs["rc gcc san"][1]), allocs(runs["unlifted"][1]); note += "; allocs %d, unlifted %d" % (x, y)
        if c.words("FEWER") and x >= y: c.bad.append("no allocation saved")
    if c.words("MUTATE"): note += "; %d faults rejected" % mutate(a, c)
    return c, note


def mutate(a, c):
    n = 0
    for kind, step in (("", 3), ("r", 1), ("p", 1), ("v", 1), ("u", 1)):
        for k in range(0, 100000, step):
            rc, msg = c.make(a.elm, a.elm_home, "m.c", "--rc", FIRMIANA_RC_MUTATE=kind + str(k))
            if "FIRMIANA_RC_MUTATE: there is no" in msg: break
            if rc == 0 or "rc check:" not in msg: c.bad.append("fault %s%d not rejected" % (kind, k))
            n += 1
    if not n: c.bad.append("no faults")
    return n


def one_random(a, work, seed):
    c = Case(work, "random%d" % seed, None, gen.program(seed))
    want = c.node(a.ref, a.elm_home)
    if want is None: return c, ""
    sites = 0
    for out, flags in (("e.c", ["--rc"]), ("p.c", ["--no-rc"])):
        rc, msg = c.make(a.elm, a.elm_home, out, *flags, FIRMIANA_LIFT_STATS="1")
        if rc: c.bad.append("compiler %s: %s" % (out, msg[-900:])); return c, ""
        if out == "e.c":
            sites = report(msg)[0]
            if report(msg)[5]: c.bad.append("lift-order-fallback")
    r = c.c_run("e.c", "gcc", SAN)
    if r: c.same("rc gcc san", r[0], want); c.live("rc", r[1])
    r = c.c_run("e.c", "clang", ["-O2", "-w"])
    if r: c.same("rc clang", r[0], want)
    r = c.c_run("p.c", "gcc", ["-O2", "-w"])
    if r: c.same("no-rc gcc", r[0], want)
    if not want.strip(): c.bad.append("no output")
    return c, str(sites)


def golden(a, work, files):
    for f in files:
        c = Case(work, "golden-" + os.path.splitext(f)[0], os.path.join(HERE, "cases", f)); out = None
        if c.ext == ".elm" and a.golden: out = c.node(a.ref, a.elm_home)
        if c.ext == ".fmn" and a.golden_fmn:
            rc, msg = c.make(os.path.abspath(a.golden_fmn), a.elm_home, "g.c", "--rc")
            if rc: c.bad.append(msg[-600:])
            else: out = (c.c_run("g.c", "gcc", ["-O2", "-w"]) or (None,))[0]
        if c.bad: print("FAIL golden %s: %s" % (f, c.bad))
        elif out is not None: open(os.path.join(HERE, "expected", os.path.splitext(f)[0] + ".out"), "w").write(out); print("golden " + f)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm"); ap.add_argument("--elm-home", required=True); ap.add_argument("--ref", default="")
    ap.add_argument("--only", default=""); ap.add_argument("--programs", type=int, default=60); ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--golden", action="store_true"); ap.add_argument("--golden-fmn", default=""); ap.add_argument("--jobs", type=int, default=2); ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    a.elm_home = os.path.abspath(a.elm_home); a.ref = a.ref and os.path.abspath(a.ref)
    work = tempfile.mkdtemp(prefix="liftconst-"); only = [x for x in a.only.split(",") if x]
    files = [f for f in sorted(os.listdir(os.path.join(HERE, "cases"))) if not only or any(f.startswith(o) for o in only)]
    if a.golden or a.golden_fmn: golden(a, work, files); shutil.rmtree(work, ignore_errors=True); return
    a.elm = os.path.abspath(a.elm)
    jobs = [(one_case, f) for f in files]
    ncases = len(jobs)
    if a.ref and (not only or "random" in only): jobs += [(one_random, a.seed + k) for k in range(a.programs)]
    fails = sites = 0
    with ThreadPoolExecutor(a.jobs) as pool:
        for i, (c, note) in enumerate(pool.map(lambda j: j[0](a, work, j[1]), jobs)):
            if c.bad: fails += 1; print("FAIL %s: %s" % (c.name, " | ".join(c.bad).replace("\n", " / ")[:3000]))
            elif i < ncases: print("ok   %-12s %s" % (c.name, note))
            if i >= ncases: sites += int(note or 0)
            if not a.keep and not c.bad: shutil.rmtree(c.d, ignore_errors=True)
            sys.stdout.flush()
    print("liftconst: %d cases, %d random programs (%d lifted sites), %d failed" % (ncases, len(jobs) - ncases, sites, fails))
    if a.keep or fails: print("kept " + work)
    else: shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if fails or not jobs else 0)


if __name__ == "__main__":
    main()
