#!/usr/bin/env python3
"""run.py -- H22-1 (docs/H22-DESIGN.md sections 2 and 7): the compile time evaluator (Firmiana.Mono.Eval) against the compiled program.

For each program: compile to C with FIRMIANA_CTE_STATS=1 (the evaluator prints every top level value of the program, or why it is
stuck) and without it (the C must be byte for byte the same: the slice is a dry run); then replace `main` by one that logs each value
of the main module that the evaluator finished (`Debug.log "name" name`), build that with gcc and run it, and compare every logged
text with the evaluator's. A value the evaluator prints as `<float>` (a Float that is not integral) is counted, not compared; so is one of an erased type
(ERASE-1: one constructor of one field, held as the field), which the program prints with its constructor and the evaluator without.

Programs: cases/*.fmn (this slice's set; each kernel of the table must be applied by a value of the set that is compared), and the
existing firmiana-tests/consts, firmiana-tests/consts64 and firmiana-tests/liftconst/cases (reported; their stuck values are not errors).
Comment lines of a case:
  -- STUCK name text     the value is stuck and the reason contains the text (every other value of a case must evaluate)
  -- NORUN               compile and check only (the program crashes at its start on purpose)
  -- NOLOG name ...      the probe does not log these values (their text is too large)
  -- ENV K=V ...         the environment of the compiles
  -- WORD64 name         the value is a Word64 or holds them: every negative number of its text is compared as the unsigned number

  python3 firmiana-tests/cte/run.py --elm BIN [--elm-home DIR] [--only C01Int,consts] [--keep] [--work DIR] [--time]
--time: also the compile time of each program with and without FIRMIANA_CTE_STATS=1 (best of 3), the steps reported per value."""
import argparse, json, os, re, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.dirname(HERE)
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "600"]
PKGS = {"elm/bytes": "1.0.8", "elm/core": "1.0.5", "elm/json": "1.1.3", "elm/parser": "1.1.0", "elm/random": "1.0.0", "elm/time": "1.0.0", "elm/url": "1.0.0"}
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "dependencies": {"direct": PKGS, "indirect": {}},
            "test-dependencies": {"direct": {}, "indirect": {}}}
SWITCHES = [k for k in os.environ if k.startswith("FIRMIANA_")]
STAT = re.compile(r"^FIRMIANA_CTE_STATS: (value|stuck) (\S+) (\d+)(?: = |: )(.*)$")
LOG = re.compile(r"^([A-Za-z][A-Za-z0-9_]*): (.*)$")


def programs(only):
    out = []
    for f in sorted(os.listdir(os.path.join(HERE, "cases"))):
        if f.endswith((".fmn", ".elm")):
            out.append((os.path.splitext(f)[0], os.path.join(HERE, "cases", f), True))
    for d in ("consts", "consts64"):
        src = os.path.join(TESTS, d, "src")
        for f in sorted(os.listdir(src)):
            out.append((d, os.path.join(src, f), False))
    lc = os.path.join(TESTS, "liftconst", "cases")
    for f in sorted(os.listdir(lc)):
        if f.endswith((".fmn", ".elm")):
            out.append(("liftconst-" + os.path.splitext(f)[0], os.path.join(lc, f), False))
    if only:
        keep = set(only.split(","))
        out = [p for p in out if p[0] in keep]
    return out


def module_name(src):
    m = re.search(r"^(?:port )?module\s+([A-Z][A-Za-z0-9_.]*)", src, re.M)
    return m.group(1) if m else "Main"


def without_main(src):
    """the source without its top level `main` (signature and definition)"""
    lines, out, skipping = src.split("\n"), [], False
    for ln in lines:
        top = ln[:1] not in ("", " ", "\t") and not ln.startswith("--") and not ln.startswith("{-")
        if top:
            skipping = re.match(r"^main\s*(:|=)", ln) is not None
        if not skipping:
            out.append(ln)
    return "\n".join(out)


def probe_names(src):
    """the top level values that the probe logs: not `main`, and not one that a `-- NOLOG` line names (too large to print)"""
    skip = {"main"} | {n for line in re.findall(r"^-- NOLOG (.+)$", src, re.M) for n in line.split()}
    return [n for n in re.findall(r"^([a-z][A-Za-z0-9_]*)\s*=", src, re.M) if n not in skip]


def probe_main(names):
    logs = "\n".join("                    _ =\n                        Debug.log \"%s\" %s\n" % (n, n) for n in names)
    return ("\n\nmain : Program () () ()\nmain =\n    Platform.worker\n        { init =\n            \\_ ->\n                let\n"
            + logs + "                in\n                ( (), Cmd.none )\n"
            "        , update = \\_ _ -> ( (), Cmd.none )\n        , subscriptions = \\_ -> Sub.none\n        }\n")


class Prog:
    def __init__(self, work, name, path, own, args):
        self.name, self.own, self.args, self.bad = name, own, args, []
        self.src = open(path).read()
        self.ext = os.path.splitext(path)[1]
        self.module = module_name(self.src)
        self.d = os.path.join(work, name)
        os.makedirs(os.path.join(self.d, "src"))
        self.file = "src/%s%s" % (self.module.replace(".", "/"), self.ext)
        open(os.path.join(self.d, self.file), "w").write(self.src)
        json.dump(ELM_JSON, open(os.path.join(self.d, "elm.json"), "w"))
        self.env = {k: v for k, v in os.environ.items() if k not in SWITCHES}
        self.env.update(FMN_TIME="1700000000000", TZ="UTC")
        if args.elm_home:
            self.env["ELM_HOME"] = args.elm_home
        for line in re.findall(r"^-- ENV (.+)$", self.src, re.M):
            for kv in line.split():
                k, v = kv.split("=", 1)
                self.env[k] = v
        self.stuck_want = {m.group(1): m.group(2) for m in re.finditer(r"^-- STUCK (\S+) (.+)$", self.src, re.M)}
        self.word64 = set(re.findall(r"^-- WORD64 (\S+)$", self.src, re.M))
        self.norun = re.search(r"^-- NORUN\s*$", self.src, re.M) is not None
        self.values, self.stuck, self.kernels, self.table, self.summary = {}, {}, set(), [], ""
        self.compared = self.unverified = self.erased = 0
        self.times = None

    def make(self, file, out, stats):
        env = dict(self.env)
        if stats:
            env["FIRMIANA_CTE_STATS"] = "1"
        t0 = time.time()
        p = subprocess.run(CAP + [self.args.elm, "make", file, "--output=" + out], cwd=self.d, env=env, capture_output=True, text=True)
        return p.returncode, p.stdout, p.stderr, time.time() - t0

    def stats(self, err):
        values, stuck = {}, {}
        for ln in err.splitlines():
            m = STAT.match(ln)
            if m:
                kind, full, steps, text = m.groups()
                (values if kind == "value" else stuck)[full] = (int(steps), text)
            elif ln.startswith("FIRMIANA_CTE_STATS: kernels"):
                self.kernels = set(ln.split()[2:])
            elif ln.startswith("FIRMIANA_CTE_STATS: table"):
                self.table = ln.split()[2:]
            elif ln.startswith("FIRMIANA_CTE_STATS: summary"):
                self.summary = ln[len("FIRMIANA_CTE_STATS: summary "):]
        return values, stuck

    def same_c(self, file, what):
        """compile with and without FIRMIANA_CTE_STATS=1: the same C, no stats lines without the variable; the stats output"""
        rc, _, err, _ = self.make(file, "with.c", True)
        if rc:
            self.bad.append("%s: compile with FIRMIANA_CTE_STATS=1: %s" % (what, err[-800:])); return None
        rc, _, err2, _ = self.make(file, "without.c", False)
        if rc:
            self.bad.append("%s: compile without FIRMIANA_CTE_STATS: %s" % (what, err2[-800:])); return None
        if "FIRMIANA_CTE_STATS" in err2:
            self.bad.append("%s: FIRMIANA_CTE_STATS lines without the variable" % what)
        if open(os.path.join(self.d, "with.c"), "rb").read() != open(os.path.join(self.d, "without.c"), "rb").read():
            self.bad.append("%s: the C differs with FIRMIANA_CTE_STATS=1" % what)
        return err

    def run(self):
        # the program as it is: the dry run changes nothing
        if self.same_c(self.file, "program") is None:
            return
        if self.args.time:
            self.times = (min(self.make(self.file, "t.c", False)[3] for _ in range(3)), min(self.make(self.file, "t.c", True)[3] for _ in range(3)))
        # the probe: main logs every top level value (a value unreachable from main is never specialized)
        names = probe_names(self.src)
        if not names:
            return
        open(os.path.join(self.d, self.file), "w").write(without_main(self.src) + probe_main(names))
        err = self.same_c(self.file, "probe")
        if err is None:
            return
        self.values, self.stuck = self.stats(err)
        if not self.summary:
            self.bad.append("no FIRMIANA_CTE_STATS summary line")
        prefix = "author/project:%s." % self.module
        mine = lambda d: {k[len(prefix):]: v for k, v in d.items() if k.startswith(prefix) and k[len(prefix):] in names}
        values, stuck = mine(self.values), mine(self.stuck)
        for n, want in self.stuck_want.items():
            if n not in stuck:
                self.bad.append("%s should be stuck (%s), got %s" % (n, want, values.get(n, ("", "nothing"))[1][:200]))
            elif want not in stuck[n][1]:
                self.bad.append("%s is stuck for another reason: %s (expected %s)" % (n, stuck[n][1], want))
        if self.own:
            for n, (_, why) in stuck.items():
                if n not in self.stuck_want:
                    self.bad.append("%s is stuck: %s" % (n, why))
        missing = [n for n in names if n not in values and n not in stuck]
        if missing:
            self.bad.append("not evaluated (not a value of the program?): " + " ".join(missing[:20]))
        if self.norun or not values:
            return
        b = subprocess.run(CAP + ["gcc", "-std=c99", "-ffp-contract=off", "-O1", "-w", "with.c", "-o", "probe", "-lm", "-lpthread"],
                           cwd=self.d, capture_output=True, text=True)
        if b.returncode:
            self.bad.append("gcc of the probe: " + b.stderr[-600:]); return
        r = subprocess.run(CAP + ["./probe"], cwd=self.d, env=self.env, capture_output=True, text=True)
        if r.returncode:
            self.bad.append("probe exit %d: %s" % (r.returncode, r.stderr[-600:]))
        got = {}
        for ln in (r.stdout + r.stderr).splitlines():
            m = LOG.match(ln)
            if m and m.group(1) in values:
                got[m.group(1)] = m.group(2)
        for n, (_, text) in sorted(values.items()):
            if n not in got:
                self.bad.append("%s: not printed by the probe" % n)
            elif n in self.word64 and re.sub(r"-[0-9]+", lambda m: str(int(m.group(0)) % 2 ** 64), text) == got[n]:
                self.compared += 1       # a Word64 (H22-2: also inside a structure): the evaluator's text is the int64_t, the program's the unsigned number
            elif "<float>" in text:
                self.unverified += 1
            elif re.fullmatch(r"(?:[A-Z][A-Za-z0-9_]* )+\(?" + re.escape(text) + r"\)?", got[n]):
                self.erased += 1         # ERASE-1: a type of one constructor with one field is held as the field
            elif got[n] != text:
                self.bad.append("%s: evaluator %s, program %s" % (n, text[:300], got[n][:300]))
            else:
                self.compared += 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", default=os.environ.get("ELM_HOME"))
    ap.add_argument("--only", default="")
    ap.add_argument("--work", default="")
    ap.add_argument("--keep", action="store_true")
    ap.add_argument("--time", action="store_true")
    args = ap.parse_args()
    args.elm = os.path.abspath(args.elm)
    work = args.work or tempfile.mkdtemp(prefix="cte-", dir=os.environ.get("TMPDIR"))
    os.makedirs(work, exist_ok=True)
    progs, failed = [], 0
    for name, path, own in programs(args.only):
        p = Prog(work, name, path, own, args)
        p.run()
        progs.append(p)
        print("%-28s %s compared=%d unverified=%d erased=%d%s" % (name, p.summary, p.compared, p.unverified, p.erased,
              "" if p.times is None else " time=%.2fs/%.2fs" % p.times))
        reasons = {}
        for _, (_, why) in p.stuck.items():
            key = re.sub(r"author/project:\S+", "#", why)
            reasons[key] = reasons.get(key, 0) + 1
        for why, n in sorted(reasons.items()):
            print("    stuck %3d  %s" % (n, why))
        for b in p.bad:
            print("FAIL %s: %s" % (name, b))
        failed += 1 if p.bad else 0
    own = [p for p in progs if p.own]
    table = next((p.table for p in progs if p.table), [])
    if own and not args.only:
        used = set().union(*[p.kernels for p in own])
        missing = [k for k in table if k not in used]
        for k in missing:
            print("FAIL kernel without a test: %s" % k)
        failed += 1 if missing else 0
        print("kernels: %d of %d in the table applied by the cases" % (len(table) - len(missing), len(table)))
    compared = sum(p.compared for p in progs)
    print("cte: %d programs, %d values compared, %d unverified, %d stuck, %d failed" %
          (len(progs), compared, sum(p.unverified for p in progs), sum(len(p.stuck) for p in progs), failed))
    if not args.keep and not args.work:
        shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
