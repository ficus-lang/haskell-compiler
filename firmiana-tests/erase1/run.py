#!/usr/bin/env python3
"""run.py -- ERASE-1 (Firmiana.Mono.Erase, docs/ERASE-1-NOTE.md): a type with one constructor of one argument is held as the argument in C.

cases/*: a Main module each, one for each point of the note. Comment lines: `-- ERASED T ..`, `-- BOXED T ..` (what FIRMIANA_ERASE_STATS=1 must
say of these types; a bare name is the project's), `-- PORTS port json` (a line of FMN_PORTS_IN), `-- FLAGS json`, `-- MUTATE` (faults). Each:
  * built --rc, --rc with FIRMIANA_NO_ERASE=1, and --no-rc;
  * run: gcc and clang with ASan + UBSan, FMN_CHECK and FMN_STATS (0 live at the end), gcc with FMN_DROP_ALL too (0 bad, 0 live), the
    unerased one, --no-rc by gcc -O2 and by clang with ASan + UBSan; no warning of gcc -Wall -Wextra -pedantic under --rc;
  * every output equals expected/NAME.out: for NAME.elm the output of Elm 0.19.3 (--golden, under node; also compared again when --ref is
    given), for NAME.fmn the output of the compiler before ERASE-1 (--golden-fmn BIN);
  * the erased program allocates less than the unerased one;
  * -- MUTATE: FIRMIANA_RC_MUTATE faults of the erased program (removed dups and drops, reuses, split faults), all rejected by "rc check:".
reject/*: refusals with and without erasing, the same text (Port.elm: Elm's).
Random programs (gen.py, --programs N from --seed S): Elm's output against the erased C, --rc gcc ASan + UBSan 0 live, and --no-rc clang -O2.
Programs run under systemd-run (memcap rule).

  python3 firmiana-tests/erase1/run.py --elm BIN --elm-home DIR --ref ELM0193 [--only C01Rings,random] [--programs 60] [--seed 1] [--keep]"""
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
WARN = ["-O2", "-Wall", "-Wextra", "-pedantic", "-Wno-unused-function",
        "-Wno-unused-parameter", "-Wno-unused-variable"]      # the code for `()` has these two, with and without erasing
PKGS = {"elm/bytes": "1.0.8", "elm/core": "1.0.5", "elm/json": "1.1.3", "elm/parser": "1.1.0", "elm/random": "1.0.0", "elm/time": "1.0.0", "elm/url": "1.0.0"}
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": PKGS, "indirect": {}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
SWITCHES = ("FIRMIANA_NO_ERASE", "FIRMIANA_ERASE_STATS", "FIRMIANA_RC_MUTATE", "FIRMIANA_MT", "FMN_FLAGS", "FMN_PORTS_IN")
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
        ports = self.words("PORTS"); flags = self.words("FLAGS")
        if ports:
            f = os.path.join(self.d, "ports.in"); open(f, "w").write("\n".join(ports) + "\n"); self.env["FMN_PORTS_IN"] = f
        if flags: self.env["FMN_FLAGS"] = flags[0]

    def words(self, key): return re.findall(r"^-- %s (.+)$" % key, self.src, re.M)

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


def check_types(c, text):
    got = dict((t, k) for k, t in re.findall(r"^FIRMIANA_ERASE_STATS: (erased|boxed) (\S+)$", text, re.M))
    for key, want in (("ERASED", "erased"), ("BOXED", "boxed")):
        for t in " ".join(c.words(key)).split():
            full = t if ":" in t else "author/project:Main." + t
            # a type with more than one constructor or argument is not in the list at all: never erased
            if got.get(full, "boxed") != want: c.bad.append("%s is %s, expected %s" % (t, got.get(full), want))


def one_case(a, work, f):
    c = Case(work, os.path.splitext(f)[0], os.path.join(HERE, "cases", f))
    want = open(os.path.join(HERE, "expected", c.name + ".out")).read()
    for out, flags, env in (("e.c", ["--rc"], {"FIRMIANA_ERASE_STATS": "1"}), ("n.c", ["--rc"], {"FIRMIANA_NO_ERASE": "1", "FIRMIANA_ERASE_STATS": "1"}), ("p.c", ["--no-rc"], {})):
        rc, msg = c.make(a.elm, a.elm_home, out, *flags, **env)
        if rc: c.bad.append("compiler %s: %s" % (out, msg[-900:])); return c, ""
        if out == "e.c": check_types(c, msg)
        if out == "n.c" and "FIRMIANA_ERASE_STATS: erased" in msg: c.bad.append("erased with FIRMIANA_NO_ERASE=1")
    if c.ext == ".elm" and a.ref: c.same("Elm", c.node(a.ref, a.elm_home), want)
    one = {"FMN_WORKERS": "0"}      # the registry of FMN_DROP_ALL had no lock before DROPALL-MT (runtime/fmn_mt_dropall.h)
    runs = {}
    for what, file, cc, flags, env in (("rc gcc san", "e.c", "gcc", SAN, {}), ("rc clang san", "e.c", "clang", SAN, {}), ("rc gcc drop-all", "e.c", "gcc", SAN + ["-DFMN_DROP_ALL"], one),
                                       ("rc gcc", "e.c", "gcc", WARN, {}), ("unerased", "n.c", "gcc", SAN, {}), ("no-rc gcc", "p.c", "gcc", ["-O2", "-w"], {}),
                                       ("no-rc clang san", "p.c", "clang", ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-w"], dict(ASAN_OPTIONS="detect_leaks=0"))):
        r = c.c_run(file, cc, flags, env)
        if r is None: continue
        runs[what] = r; c.same(what, r[0], want)
        if flags[:len(SAN)] == SAN: c.live(what, r[1])
        if "-DFMN_DROP_ALL" in flags and "0 bad, 0 live after the free" not in r[1]: c.bad.append("drop-all: " + r[1][-300:])
    note = ""
    if "rc gcc san" in runs and "unerased" in runs:
        x, y = allocs(runs["rc gcc san"][1]), allocs(runs["unerased"][1]); note = "allocs %d, unerased %d" % (x, y)
        if x >= y: c.bad.append("no allocation saved: " + note)
    if "\n-- MUTATE\n" in c.src: note += "; %d faults rejected" % mutate(a, c)
    return c, note


def mutate(a, c):
    n = 0
    for kind, step in (("", 7), ("r", 1), ("p", 3), ("v", 3), ("u", 3)):
        for k in range(0, 100000, step):
            rc, msg = c.make(a.elm, a.elm_home, "m.c", "--rc", FIRMIANA_RC_MUTATE=kind + str(k))
            if "FIRMIANA_RC_MUTATE: there is no" in msg: break
            if rc == 0 or "rc check:" not in msg: c.bad.append("fault %s%d not rejected" % (kind, k))
            n += 1
    if not n: c.bad.append("no faults")
    return n


def one_reject(a, work, f):
    c = Case(work, "reject" + os.path.splitext(f)[0], os.path.join(HERE, "reject", f))
    cut = lambda m: m[m.find("-- "):]
    (r1, m1), (r2, m2) = c.make(a.elm, a.elm_home, "e.c", "--rc"), c.make(a.elm, a.elm_home, "n.c", "--rc", FIRMIANA_NO_ERASE="1")
    if not r1 or not r2: c.bad.append("compiled")
    if cut(m1) != cut(m2): c.bad.append("another report without erasing")
    if c.ext == ".elm" and a.ref:
        # GATES-R4c: both reports and both exit codes in the failure text (one perft5a-affected failure left only ours)
        re_, me = c.make(a.ref, a.elm_home, "x.js")
        if cut(me) != cut(m1): c.bad.append("not Elm's report (Elm exit %s, ours %s): Elm's: %s | ours: %s" % (re_, r1, cut(me)[:500], cut(m1)[:500]))
    if c.ext == ".fmn" and "Meters" not in cut(m1): c.bad.append("the report: " + cut(m1)[:500])
    return c, cut(m1).split("\n")[0].strip("- ")[:40]


def one_random(a, work, seed):
    c = Case(work, "random%d" % seed, None, gen.program(seed))
    want = c.node(a.ref, a.elm_home)
    if want is None: return c, ""
    types = 0
    for out, flags in (("e.c", ["--rc"]), ("p.c", ["--no-rc"])):
        rc, msg = c.make(a.elm, a.elm_home, out, *flags, FIRMIANA_ERASE_STATS="1")
        if rc: c.bad.append("compiler %s: %s" % (out, msg[-900:])); return c, ""
        types = len(re.findall(r"^FIRMIANA_ERASE_STATS: erased author", msg, re.M))
    r = c.c_run("e.c", "gcc", SAN)
    if r: c.same("rc gcc san", r[0], want); c.live("rc", r[1])
    r = c.c_run("p.c", "clang", ["-O2", "-w"])
    if r: c.same("no-rc clang", r[0], want)
    if not want.strip(): c.bad.append("no output")
    return c, str(types)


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
    work = tempfile.mkdtemp(prefix="erase1-"); only = [x for x in a.only.split(",") if x]
    files = [f for f in sorted(os.listdir(os.path.join(HERE, "cases"))) if not only or any(f.startswith(o) for o in only)]
    if a.golden or a.golden_fmn: golden(a, work, files); shutil.rmtree(work, ignore_errors=True); return
    a.elm = os.path.abspath(a.elm)
    jobs = [(one_case, f) for f in files]
    if not only or "reject" in only: jobs += [(one_reject, f) for f in sorted(os.listdir(os.path.join(HERE, "reject")))]
    ncases = len(jobs)
    if a.ref and (not only or "random" in only): jobs += [(one_random, a.seed + k) for k in range(a.programs)]
    fails = types = 0
    with ThreadPoolExecutor(a.jobs) as pool:
        for i, (c, note) in enumerate(pool.map(lambda j: j[0](a, work, j[1]), jobs)):
            if c.bad: fails += 1; print("FAIL %s: %s" % (c.name, " | ".join(c.bad).replace("\n", " / ")[:3000]))
            elif i < ncases: print("ok   %-14s %s" % (c.name, note))
            if i >= ncases: types += int(note or 0)
            if not a.keep and not c.bad: shutil.rmtree(c.d, ignore_errors=True)
            sys.stdout.flush()
    print("erase1: %d cases, %d random programs (%d erased types), %d failed" % (ncases, len(jobs) - ncases, types, fails))
    if a.keep or fails: print("kept " + work)
    else: shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if fails or not jobs else 0)


if __name__ == "__main__":
    main()
