#!/usr/bin/env python3
"""static.py -- H22-2 (docs/H22-DESIGN.md sections 2.3, 3; docs/notes/H22-2.md): compile time results as static C data.

For each program of the cte set (cases/*, consts, consts64, the liftconst cases; run.py's `programs`), the probe of run.py (a `main`
that logs every top level value) is compiled three ways:
  on      values the evaluator finishes become residuals (Firmiana.Mono.Cte) and static data (CGen.StaticData), closures too
          (FIRMIANA_CTE_CLOSURES=1 in every mode here: the default leaves values that hold closures alone)
  off     FIRMIANA_NO_CTE=1: the pass and the static data off
  verify  FIRMIANA_CTE_VERIFY=1: each residual keeps its original initialiser, and fmn_init compares the two
and built and run: on with gcc -O2, gcc -DFMN_DROP_ALL (0 bad, 0 live), tcc and clang -O2; off with gcc -O2; verify with gcc -O1,
gcc ASan+UBSan with FMN_DROP_ALL, FMN_NO_POOL and FMN_CHECK, clang -O1, and (when WASI_SDK_PATH is set) make --target=wasm run under
wasmtime; an MT program (one that reaches Concurrent.spawn) also with -DFMN_MT_STICK_EARLY -DFMN_DROP_ALL (sticky globals and the final
sweep). Every run must exit 0 and print the same log lines. In verify mode every kept initialiser of a value that is in the C must be compared
(`fmn_cte_fail` lines; none "not compared"; a residual that a pass removed has no copy left, and a copy whose value was removed is
an orphan: counted, not compared). A program of Elm (.elm) is also run by Elm 0.19.3 (--ref) and its log
lines must be the same.
Comment lines of a case: `-- STATIC name` the value must be a residual; `-- KEPT name text` it must be kept with a reason that
contains the text; `-- STATICS n` at least n static values in the C of `on`; `-- PROBE label expr` the probe also logs the expression
(inside `init`: it runs at run time, where it reads the static data); `-- NORUN` compile only.

  python3 firmiana-tests/cte/static.py --elm BIN [--elm-home DIR] [--ref ELM0193] [--only C08Static,consts] [--work DIR] [-j 2]"""
import argparse, os, re, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import run as cterun  # noqa: E402

TESTS = os.path.dirname(HERE)
RUN3 = os.path.join(TESTS, "effects3", "ref", "run3.js")
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "600"]
CAPRUN = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--", "timeout", "300"]
BASE = ["-std=c99", "-ffp-contract=off", "-w"]
LIBS = ["-lm", "-lpthread"]
SAN = ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-DFMN_CHECK", "-DFMN_DROP_ALL"]
STAT = re.compile(r"^FIRMIANA_CTE_STATS: (residual|kept) (\S+?)(?: (\d+)|: (.*))$")
MODES = {"on": {}, "off": {"FIRMIANA_NO_CTE": "1"}, "verify": {"FIRMIANA_CTE_VERIFY": "1"}}


class Prog:
    def __init__(self, work, name, path, own, args):
        self.name, self.own, self.args, self.bad = name, own, args, []
        self.src = open(path).read()
        self.ext = os.path.splitext(path)[1]
        self.module = cterun.module_name(self.src)
        self.d = os.path.join(work, name)
        os.makedirs(os.path.join(self.d, "src"))
        self.file = "src/%s%s" % (self.module.replace(".", "/"), self.ext)
        names = cterun.probe_names(self.src)
        extra = re.findall(r"^-- PROBE (\S+) (.+)$", self.src, re.M)
        probe = cterun.without_main(self.src) + probe_main(names, extra) if names else self.src
        open(os.path.join(self.d, self.file), "w").write(probe)
        cterun.json.dump(cterun.ELM_JSON, open(os.path.join(self.d, "elm.json"), "w"))
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}
        self.env.update(FMN_TIME="1700000000000", TZ="UTC")
        if args.elm_home:
            self.env["ELM_HOME"] = args.elm_home
        for line in re.findall(r"^-- ENV (.+)$", self.src, re.M):
            for kv in line.split():
                k, v = kv.split("=", 1)
                self.env[k] = v
        self.want_static = re.findall(r"^-- STATIC (\S+)$", self.src, re.M)
        self.want_kept = re.findall(r"^-- KEPT (\S+) (.+)$", self.src, re.M)
        m = re.search(r"^-- STATICS (\d+)$", self.src, re.M)
        self.min_statics = int(m.group(1)) if m else 0
        self.norun = re.search(r"^-- NORUN\s*$", self.src, re.M) is not None
        self.residuals, self.kept = {}, {}
        self.statics = self.objects = self.checks = self.runs = self.orphans = 0
        self.mt = False

    def sh(self, cmd, env=None, cap=CAP):
        p = subprocess.run(cap + cmd, cwd=self.d, env=env or self.env, capture_output=True, text=True)
        return p.returncode, p.stdout, p.stderr

    def make(self, mode, extra=(), out=None):
        env = dict(self.env)
        env.update(MODES[mode])
        env["FIRMIANA_CTE_STATS"] = "1"
        env.setdefault("FIRMIANA_CTE_CLOSURES", "1")     # closures as residuals and static data (off by default: docs/notes/H22-2.md)
        out = out or mode + ".c"
        rc, so, se = self.sh([self.args.elm, "make", self.file, "--output=" + out] + list(extra), env)
        if rc:
            self.bad.append("make %s: %s" % (mode, (so + se)[-800:]))
            return None
        return se

    def logs(self, text):
        return [ln for ln in text.splitlines() if cterun.LOG.match(ln) and not ln.startswith(("FMN_DROP_ALL", "FMN_STATS", "FIRMIANA_"))]

    def build_run(self, what, cc, flags, c_file, ref):
        exe = "x_" + what
        rc, _, se = self.sh([cc] + BASE + flags + [c_file, "-o", exe] + LIBS)
        if rc:
            self.bad.append("%s: %s failed: %s" % (what, cc, se[-600:]))
            return ref
        rc, so, se = self.sh(["./" + exe], cap=CAPRUN)
        self.runs += 1
        out = self.logs(so + se)
        if rc:
            self.bad.append("%s: exit %d: %s" % (what, rc, (so + se)[-600:]))
        for ln in (so + se).splitlines():
            if ln.startswith("FMN_DROP_ALL:") and not re.search(r" 0 bad, 0 live", ln):
                self.bad.append("%s: %s" % (what, ln))
            if "FIRMIANA_CTE_VERIFY" in ln:
                self.bad.append("%s: %s" % (what, ln))
        if ref is not None and out != ref:
            self.bad.append("%s: the log differs from on.gcc's: %s" % (what, first_diff(ref, out)))
        return out if ref is None else ref

    def run(self):
        err = self.make("on")
        if err is None:
            return
        for ln in err.splitlines():
            m = STAT.match(ln)
            if m:
                kind, full, size, why = m.groups()
                short = full.split(".")[-1] if full.startswith("author/project:") else full
                (self.residuals if kind == "residual" else self.kept)[short] = size if kind == "residual" else why
        c = open(os.path.join(self.d, "on.c")).read()
        m = re.search(r"/\* H22-2: (\d+) static values", c)
        self.statics = int(m.group(1)) if m else 0
        m = re.search(r"/\* H22-2: (\d+) static objects", c)
        self.objects = int(m.group(1)) if m else 0
        self.mt = re.search(r"^#define FMN_MT\b", c, re.M) is not None
        for n in self.want_static:
            if n not in self.residuals:
                self.bad.append("%s should be a residual: %s" % (n, self.kept.get(n, "not evaluated")))
        for n, why in self.want_kept:
            if n not in self.kept or why not in self.kept[n]:
                self.bad.append("%s should be kept (%s): %s" % (n, why, self.kept.get(n, "a residual" if n in self.residuals else "not evaluated")))
        if self.statics < self.min_statics:
            self.bad.append("%d static values, want at least %d" % (self.statics, self.min_statics))
        if self.make("off") is None or self.make("verify") is None:
            return
        off = open(os.path.join(self.d, "off.c")).read()
        if "H22-2" in off or "cte_o" in off:
            self.bad.append("FIRMIANA_NO_CTE=1 still has static data")
        v = open(os.path.join(self.d, "verify.c")).read()
        self.checks = len(re.findall(r'fmn_cte_fail\("', v))
        # a residual that a pass removed (Known: a value that became an alias of a closure, and nothing reads) has no copy left either;
        # a copy whose value was removed is an orphan (fmn_init computes it, nothing compares it)
        copies = set(re.findall(r"^/\* c\d+ (\S+)@cte-verify ", v, re.M))
        # (a copy that is a constant, FIX3, has no clone comment: it has no initialiser of its own)
        compared = set(re.findall(r'fmn_cte_fail\("([^"]*)"\)', v))
        self.orphans = len(copies - compared)
        if self.checks > len(self.residuals) or len(copies) > len(self.residuals):
            self.bad.append("verify: %d comparisons, %d kept initialisers, %d residuals" % (self.checks, len(copies), len(self.residuals)))
        if "not compared" in v:
            self.bad.append("verify: " + re.search(r"/\* H22-2: (.*?) \*/", v[v.index("not compared") - 200:]).group(1))
        if self.norun:
            return
        ref = self.build_run("on.gcc", "gcc", ["-O2"], "on.c", None)
        self.build_run("on.dropall", "gcc", ["-O1", "-DFMN_DROP_ALL"], "on.c", ref)
        self.build_run("on.tcc", "tcc", [], "on.c", ref) if not self.mt else None
        self.build_run("on.clang", "clang", ["-O2"], "on.c", ref)
        self.build_run("off.gcc", "gcc", ["-O2"], "off.c", ref)
        self.build_run("verify.gcc", "gcc", ["-O1"], "verify.c", ref)
        self.build_run("verify.san", "gcc", SAN, "verify.c", ref)
        self.build_run("verify.clang", "clang", ["-O1"], "verify.c", ref)
        if self.mt:
            self.build_run("on.mt-stick", "gcc", ["-O1", "-DFMN_MT_STICK_EARLY", "-DFMN_DROP_ALL"], "on.c", ref)
            self.build_run("verify.mt-stick", "gcc", ["-O1", "-DFMN_MT_STICK_EARLY", "-DFMN_DROP_ALL"], "verify.c", ref)
        if os.environ.get("WASI_SDK_PATH") and not self.mt:
            env = dict(self.env)
            env.update(MODES["verify"])
            env.setdefault("FIRMIANA_CTE_CLOSURES", "1")
            rc, so, se = self.sh([self.args.elm, "make", self.file, "--target=wasm", "--output=verify.wasm"], env)
            if rc:
                self.bad.append("make --target=wasm: " + (so + se)[-600:])
            else:
                rc, so, se = self.sh([os.environ.get("WASMTIME", "wasmtime"), "run", "verify.wasm"], cap=CAPRUN)
                self.runs += 1
                if rc:
                    self.bad.append("wasm: exit %d: %s" % (rc, (so + se)[-600:]))
                elif self.logs(so + se) != ref:
                    self.bad.append("wasm: the log differs: " + first_diff(ref, self.logs(so + se)))
        if self.ext == ".elm" and self.args.ref:
            rc, so, se = self.sh([self.args.ref, "make", self.file, "--output=elm.js"])
            if rc:
                self.bad.append("Elm make: " + (so + se)[-600:])
            else:
                rc, so, se = self.sh(["node", RUN3, "elm.js", "Main"], cap=CAPRUN)
                self.runs += 1
                if rc:
                    self.bad.append("Elm: exit %d: %s" % (rc, (so + se)[-400:]))
                elif sorted(self.logs(so + se)) != sorted(ref):
                    self.bad.append("Elm: the log differs: " + first_diff(sorted(ref), sorted(self.logs(so + se))))


def probe_main(names, extra):
    """run.py's probe (every value logged), and the expressions of the PROBE lines, inside `init`: they run at run time"""
    logs = "".join("                    _ =\n                        Debug.log \"%s\" (%s)\n" % (n, e) for n, e in [(n, n) for n in names] + extra)
    return ("\n\nmain : Program () () ()\nmain =\n    Platform.worker\n        { init =\n            \\_ ->\n                let\n"
            + logs + "                in\n                ( (), Cmd.none )\n"
            "        , update = \\_ _ -> ( (), Cmd.none )\n        , subscriptions = \\_ -> Sub.none\n        }\n")


def first_diff(a, b):
    for i, (x, y) in enumerate(zip(a, b)):
        if x != y:
            return "line %d: %r / %r" % (i + 1, x[:160], y[:160])
    return "%d lines / %d lines" % (len(a), len(b))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", default=os.environ.get("ELM_HOME"))
    ap.add_argument("--ref", default="")
    ap.add_argument("--only", default="")
    ap.add_argument("--work", default="")
    ap.add_argument("-j", type=int, default=2)
    args = ap.parse_args()
    args.elm = os.path.abspath(args.elm)
    if args.ref:
        args.ref = os.path.abspath(args.ref)
    work = args.work or tempfile.mkdtemp(prefix="cte-static-", dir=os.environ.get("TMPDIR"))
    os.makedirs(work, exist_ok=True)
    progs = [Prog(work, name, path, own, args) for name, path, own in cterun.programs(args.only)]
    with ThreadPoolExecutor(max_workers=max(1, min(args.j, 2))) as ex:
        list(ex.map(lambda p: p.run(), progs))
    failed = 0
    for p in progs:
        print("%-28s residuals=%d kept=%d statics=%d objects=%d verified=%d orphans=%d runs=%d%s" %
              (p.name, len(p.residuals), len(p.kept), p.statics, p.objects, p.checks, p.orphans, p.runs, " MT" if p.mt else ""))
        reasons = {}
        for why in p.kept.values():
            key = re.sub(r"\d+", "N", re.sub(r"author/project:\S+", "#", why))
            reasons[key] = reasons.get(key, 0) + 1
        for why, n in sorted(reasons.items()):
            print("    kept %3d  %s" % (n, why))
        for b in p.bad:
            print("FAIL %s: %s" % (p.name, b))
        failed += 1 if p.bad else 0
    print("cte-static: %d programs, %d residuals, %d static values, %d static objects, %d verified, %d runs, %d failed" %
          (len(progs), sum(len(p.residuals) for p in progs), sum(p.statics for p in progs), sum(p.objects for p in progs),
           sum(p.checks for p in progs), sum(p.runs for p in progs), failed))
    if not args.work:
        shutil.rmtree(work, ignore_errors=True)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
