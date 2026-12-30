#!/usr/bin/env python3
"""attach.py -- tests of the members attached to custom types (stage A1 of docs/ABILITIES-PROPOSAL.md, branch feat/attach).
Standard library only.  Needs `node` for the JS runs and gcc (clang if present) for the C runs.

  python3 tests/attach/attach.py --elm bin/elmficA2                 # all cases
  python3 tests/attach/attach.py --elm bin/elmficA2 --only dup-member,unknown-member

Each case is a directory cases/<id>/ with its sources (Main.fmn or Main.elm, other modules; Firmiana code in .fmn files), optional case.json
{"desc": "...", "main": "Main.elm", "deps": ["firmiana/money@1.0.0"]} and, for a RUN case, expected.out.
The expected results are the table expected.tsv (tab separated: id, outcome, error titles, text the output must contain):
  ACCEPT   `elm make` succeeds
  REJECT   `elm make` fails; the titles ("-- TITLE ----") are the third column, ';' separated
  REJECTC  `elm make --output=x.c` fails with the `-- FIRMIANA: the program cannot be compiled to C yet` report only (third column: the title of another report when it is not that one, fourth: text it must contain)
  RUN      ACCEPT, and the program (a Platform.worker that prints with Debug.log) gives expected.out when run as JavaScript
           (node) and as C (`--output=x.c`, gcc/clang); the third column says which: js, c or js+c
Packages of the cases (firmiana/*) live in packages/<author>/<name>/<version>/ and are entered in a private ELM_HOME (mkhome.py),
so nothing is downloaded and the real ELM_HOME is not touched.
Exit status 1 when any case differs from the table."""
import signal, argparse, concurrent.futures as cf, difflib, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
def _find_root():
    # workspace root = the directory with elm-home-difftest and bin; works through the tests/attach symlink and from the repo
    for base in (HERE, os.path.dirname(os.path.realpath(__file__))):
        d = base
        while d != os.path.dirname(d):
            if os.path.isdir(os.path.join(d, "elm-home-difftest")) and os.path.isdir(os.path.join(d, "bin")): return d
            d = os.path.dirname(d)
    return os.path.abspath(os.path.join(HERE, "..", ".."))
ROOT = _find_root()
REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__))))      # the checkout: targets/
sys.path.insert(0, os.path.join(HERE, "..")); import safepath  # noqa: E402
SAFE = safepath.safe()
CASES = os.path.join(HERE, "cases")
TITLE_RE = re.compile(r"-- ([A-Z][A-Z0-9 '\-/]+?) -{10,}")
RT = os.path.join(REPO, "targets", "c")
RC_SAN = False
sys.path.insert(0, HERE)
import mkhome
import workerhome   # GATES-speed: one ELM_HOME per worker thread
import gatecache       # GATES-speed: passes of the JS run, the C builds and runs and the --rc ASan run, keyed by content
CACHED = gatecache.Counter()
C_FLAGS = ["-std=c99", "-pedantic", "-Wall", "-Wextra", "-Wno-unused-function", "-ffp-contract=off", "-O2"]
RC_FLAGS = ["-std=c99", "-O1", "-ffp-contract=off", "-w", "-DFMN_STATS", "-DFMN_NO_POOL", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-g"]


def run(cmd, cwd, env, limit=120):
    env = dict(env, SAFE_TIMEOUT=str(limit))
    p = subprocess.run([SAFE] + cmd, cwd=cwd, env=env, capture_output=True, text=True, errors="replace")
    return p.returncode, p.stdout + p.stderr


def elm_json(deps):
    direct = {"elm/core": "1.0.5"}
    for d in deps:
        name, ver = d.split("@"); direct[name] = ver
    return {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": direct, "indirect": {"elm/json": "1.1.3"}}, "test-dependencies": {"direct": {}, "indirect": {}}}


def titles(out):
    return TITLE_RE.findall(out)


def main_file(src, meta=None):
    """fix/elm-strict: the main module of a case: case.json "main", else Main.fmn when the case has one (Firmiana code), else Main.elm"""
    if meta and meta.get("main"): return meta["main"]
    return "Main.fmn" if os.path.exists(os.path.join(src, "Main.fmn")) else "Main.elm"


def one(case, elm, home, want):
    src = os.path.join(CASES, case)
    meta = json.load(open(os.path.join(src, "case.json"))) if os.path.exists(os.path.join(src, "case.json")) else {}
    main = "src/" + main_file(src, meta)
    work = tempfile.mkdtemp(prefix="attach-")
    try:
        dst = os.path.join(work, "p"); os.makedirs(dst)
        shutil.copytree(src, os.path.join(dst, "src"))          # sources in src/: the C path puts its overlay next to it
        if os.path.exists(os.path.join(src, "expected.out")): shutil.copy(os.path.join(src, "expected.out"), dst)
        json.dump(elm_json(meta.get("deps", [])), open(os.path.join(dst, "elm.json"), "w"))
        env = dict(os.environ, ELM_HOME=home)
        if want[0] == "REJECTC":       # a program the C path refuses (decision 5): the FIRMIANA report, exit status 1, no crash box, no "Success" after it
            rc, out = run([elm, "make", main, "--output=x.c", "--no-rc"], dst, env)
            head = "-- " + (want[1] or "FIRMIANA: the program cannot be compiled to C yet")      # SIZED: a title in the second column is the report expected (INTEGER OUT OF RANGE, TYPE MISMATCH)
            bad = []
            if rc == 0: bad.append("exit 0")
            if head not in out: bad.append("no FIRMIANA report")
            else:
                if "bypassed the normal error reporting" in out: bad.append("crash box")
                if "Success" in out.split(head, 1)[1]: bad.append("Success line after the report")
            if want[2] and want[2] not in out: bad.append("text %r missing" % want[2])
            return (("REJECTC", want[1]) if not bad else ("REJECTC-FAIL", ", ".join(bad))), not bad, out
        js = not (want[0] == "RUN" and "js" not in want[1].split("+"))     # a C-only RUN case is only checked, not generated as JavaScript
        if meta.get("c_only"):       # a program that needs the Firmiana overlay (a package importing Vector): there is no build without --output=x.c
            rc, out = 0, ""
        else:
            rc, out = run([elm, "make", main, "--output=" + ("out.js" if js else "/dev/null")], dst, env)
        got_titles = titles(out)
        if "$$" in out or "$where" in out:
            return ("MANGLED", "a mangled name in the compiler output"), False, out
        if rc != 0:
            got = ("REJECT", ";".join(got_titles) if got_titles else "(exit %d: %s)" % (rc, out.strip()[-200:].replace("\n", " ")))
            ok = want[0] == "REJECT" and want[1] == got[1] and (not want[2] or want[2] in out)
            return got, ok, out
        if want[0] == "REJECT":
            return ("ACCEPT", ""), False, out
        if want[0] == "ACCEPT":
            return ("ACCEPT", ""), True, out
        # RUN
        exp = open(os.path.join(dst, "expected.out"), encoding="utf-8").read()
        problems = []
        kinds = want[1].split("+")
        nocache = gatecache.uses_host_state(src)
        hits = []          # per part run: True when the cache passed it
        def ckey(kind, parts):
            return None if nocache else gatecache.key(kind, parts + [("exp", exp), ("want", repr(want)), ("harness", ("file", os.path.abspath(__file__)))])
        if "js" in kinds:
            k = ckey("attach-js", [("js", ("file", os.path.join(dst, "out.js"))), ("main", main), ("node", ("tool", "node"))])
            hits.append(bool(gatecache.hit(k)))
        if "js" in kinds and not hits[-1]:
            n0 = len(problems)
            p = subprocess.run(["node", "-e", "require('./out.js').Elm.%s.init()" % os.path.splitext(os.path.basename(main))[0]], cwd=dst, capture_output=True, text=True, timeout=60)
            if p.stdout != exp or p.returncode != 0: problems.append("js: exit %d, output %r" % (p.returncode, (p.stdout + p.stderr)[:300]))
            if len(problems) == n0: gatecache.put(k, case=case)
        if "c" in kinds:
            rc, cout = run([elm, "make", main, "--output=x.c", "--no-rc"], dst, env)
            if rc != 0: problems.append("c: compiler exit %d: %s" % (rc, cout.strip()[-300:]))
            else:
                ccs = [cc for cc in ("gcc", "clang") if shutil.which(cc) is not None]
                k = ckey("attach-c", [("c", ("cfile", os.path.join(dst, "x.c"), [RT])), ("flags", C_FLAGS)] + [("cc", ("tool", cc)) for cc in ccs])
                hits.append(bool(gatecache.hit(k))); n0 = len(problems)
                for cc in ([] if hits[-1] else ccs):
                    exe = os.path.join(dst, "x_" + cc)
                    b = subprocess.run([cc] + C_FLAGS + ["-I", RT, os.path.join(dst, "x.c"), "-o", exe, "-lm"], capture_output=True, text=True)
                    if b.returncode != 0 or b.stderr: problems.append("c %s: %s" % (cc, b.stderr[-300:])); continue
                    r = subprocess.run([exe], capture_output=True, text=True)
                    if r.stdout != exp or r.returncode != 0: problems.append("c %s: exit %d, output %r" % (cc, r.returncode, (r.stdout + r.stderr)[:300]))
                if not hits[-1] and len(problems) == n0: gatecache.put(k, case=case)
        if "c" in kinds and RC_SAN and not problems:
            # counted build under ASan+UBSan with the counters: same output, clean exit, 0 live objects at the end
            rc, cout = run([elm, "make", main, "--output=xr.c", "--rc"], dst, env)
            if rc != 0: problems.append("rc: compiler exit %d: %s" % (rc, cout.strip()[-300:]))
            else:
                exe = os.path.join(dst, "x_rcsan")
                k = ckey("attach-rcsan", [("c", ("cfile", os.path.join(dst, "xr.c"), [RT])), ("flags", RC_FLAGS), ("cc", ("tool", "gcc"))])
                hits.append(bool(gatecache.hit(k)))
                b = None if hits[-1] else subprocess.run(["gcc"] + RC_FLAGS + ["-I", RT, os.path.join(dst, "xr.c"), "-o", exe, "-lm"], capture_output=True, text=True)
                if b is None: pass
                elif b.returncode != 0: problems.append("rc cc: %s" % b.stderr[-300:])
                else:
                    r = subprocess.run([exe], capture_output=True, text=True, timeout=120)
                    if r.stdout != exp or r.returncode != 0: problems.append("rc+asan: exit %d, output %r" % (r.returncode, (r.stdout + r.stderr)[:300]))
                    elif " live 0 " not in r.stderr: problems.append("rc+asan: live objects at the end: %s" % r.stderr[-200:])
                    else: gatecache.put(k, case=case)
        if hits and all(hits) and not problems: CACHED.add()
        return ("RUN", want[1]) if not problems else ("RUN-FAIL", "; ".join(problems)), not problems, out
    finally:
        if not KEEP: shutil.rmtree(work, ignore_errors=True)
        else: print("KEEP=1: %s kept" % work)


def first_paragraph(out):
    """the title line and the first paragraph after it of the first report in a compiler output"""
    lines = out.splitlines()
    for k, line in enumerate(lines):
        if TITLE_RE.match(line):
            para, started = [line], False
            for rest in lines[k + 1:]:
                if rest.strip(): para.append(rest); started = True
                elif started: break
            return "\n".join(para)
    return out.strip()[-300:]


KEEP = bool(os.environ.get("KEEP"))       # KEEP=1: the private ELM_HOME and the work directories of the cases stay, for a look at a failure


def main():
    sys.path.insert(0, os.path.dirname(HERE)); import native_cc; native_cc.require_native()     # W1: no wasm32 clang
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--only"); ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--rc", action="store_true", help="also build every C RUN case counted (--rc) under ASan+UBSan with FMN_STATS: same output, 0 live")
    ap.add_argument("-v", action="store_true", help="show the compiler output of failing cases")
    ap.add_argument("--print-reports", action="store_true", help="(A5c) print the title and the first paragraph of the report of every REJECT case")
    a = ap.parse_args()
    global RC_SAN
    RC_SAN = a.rc
    elm = os.path.abspath(a.elm)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))      # so that the finally clauses (the removal of the private ELM_HOME and of the work directories) run
    table = {}
    for line in open(os.path.join(HERE, "expected.tsv"), encoding="utf-8"):
        if line.startswith("#") or not line.strip(): continue
        f = line.rstrip("\n").split("\t") + ["", "", ""]
        table[f[0]] = (f[1], f[2], f[3])
    ids = sorted(os.listdir(CASES)) if not a.only else a.only.split(",")
    missing = [i for i in ids if i not in table]
    if missing: sys.exit("not in expected.tsv: " + ", ".join(missing))
    stale = [i for i in table if not os.path.isdir(os.path.join(CASES, i))]
    if stale and not a.only: sys.exit("in expected.tsv without a directory: " + ", ".join(stale))
    home = tempfile.mkdtemp(prefix="attach-home-")
    mkhome.make(home)
    bad = 0; failed = []
    wh = workerhome.Homes(home)
    try:
        with cf.ThreadPoolExecutor(a.j) as ex:
            futs = {i: ex.submit(wh.wrap(one), i, elm, home, table[i]) for i in ids}
            for i in ids:
                got, ok, out = futs[i].result()
                print("%-5s %-28s expected %s %-14s got %s %s" % ("ok" if ok else "FAIL", i, table[i][0], table[i][1], got[0], got[1]))
                if not ok:
                    bad += 1; failed.append(i)
                    if a.v: print("      " + out.strip().replace("\n", "\n      ")[:1500])
                if a.print_reports and table[i][0].startswith("REJECT"):
                    print("      " + first_paragraph(out).replace("\n", "\n      "))
    finally:
        wh.cleanup()
        if not KEEP: shutil.rmtree(home, ignore_errors=True)
        else: print("KEEP=1: %s kept" % home)
    # the names of the differing cases on the summary line (nq shows only the tail of the output)
    print("%d cases, %d differ from expected.tsv%s%s" % (len(ids), bad, (": " + ", ".join(failed[:10]) + (" ..." if len(failed) > 10 else "")) if failed else "", CACHED.suffix()))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
