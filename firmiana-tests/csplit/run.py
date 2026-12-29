#!/usr/bin/env python3
"""CS-2 (docs/notes/CS-2.md): the C of a program as one file and as N files gives the same program.

Every program of the test directories below is built with `make --debug --output=EXE` (--optimize refuses Debug.log; the C compiler
gets -O1), once as one file and once divided (FIRMIANA_SPLIT_LIMIT=0), and run: exit status, stdout and stderr must be equal. It defines FMN_STATS and FMN_DROP_ALL, so
stderr holds the counts of allocations, dups and drops: they differ when a file has its own copy of a counter or of the pool.
Where they differ from run to run (processes), the exit status, the lines of stdout and the last number of live objects are compared.
Then the symbols of the divided program are read: no variable that can be written may exist twice.
A program that ends by a signal or with status 124, 134 or 139 fails, also when both builds end so (../crashes.py). The programs whose order
of lines depends on threads (../t1c3/interleaved.py) are compared with FMN_WORKERS=0, and with worker threads by their sorted lines.

  python3 firmiana-tests/csplit/run.py --elm bin/elmficCS2 --elm-home H [--cc clang] [--san] [--plain] [--only DIR,..] [--part 0/4] [-j 2]
"""
import argparse, collections, glob, json, os, re, shutil, subprocess, sys, tempfile
import concurrent.futures as cf

HERE = os.path.dirname(os.path.abspath(__file__)); TESTS = os.path.dirname(HERE)
sys.path += [TESTS, os.path.join(TESTS, "t1c3")]
from crashes import crashed
from interleaved import INTERLEAVED
# programs that run for long, or print times or addresses, or only refuse; their directory, or DIR/Name.fmn
SKIP = {"csplit", "t5", "eco", "bench", "timing1", "elmmode", "site", "guide", "playground", "lsp", "dist", "jsondeep1m", "p1", "bigmod"}
MT = "FMN_WORKERS"
WRITABLE = re.compile(r"^(\w+) *\|.*\|(\.data|\.bss|\.tdata|\.tbss)\S* *$")      # but not .data.rel.ro: constants that hold an address


def sh(cmd, cwd, env, timeout, stdin=""):
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, input=stdin, capture_output=True, text=True, errors="replace", timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"


def programs(only):
    for ej in sorted(glob.glob(TESTS + "/**/elm.json", recursive=True)):
        d = os.path.dirname(ej); rel = os.path.relpath(d, TESTS); parts = rel.split("/")
        if "stuff" in d or SKIP & set(parts) or (only and not any(rel == o or rel.startswith(o + "/") for o in only)): continue
        for f in sorted(glob.glob(d + "/src/*.fmn")):
            if re.search(r"^main\b", open(f, errors="replace").read(), re.M): yield d, os.path.relpath(f, d)


RT = os.path.join(TESTS, "..", "runtime")
CORE = {"elm/core": "1.0.5"}


def cases(only):
    """the examples without an elm.json: ffi/cases, io/cases (case.json: "deps") and guide/ (deps, cffi.json)"""
    versions = {"elm/json": "1.1.3", "elm/parser": "1.1.0", "elm/bytes": "1.0.8", "elm/regex": "1.0.0", "elm/random": "1.0.0", "elm/time": "1.0.0"}
    for m in sorted(glob.glob(TESTS + "/ffi/cases/*/Main.fmn") + glob.glob(TESTS + "/io/cases/*/Main.fmn") + glob.glob(TESTS + "/guide/*/Main.fmn")):
        d = os.path.dirname(m); rel = os.path.relpath(d, TESTS)
        if only and not any(rel == o or rel.startswith(o + "/") for o in only): continue
        read = lambda n: json.load(open(os.path.join(d, n))) if os.path.exists(os.path.join(d, n)) else {}
        deps = dict(x.split("@") for x in read("case.json").get("deps", []))
        if os.path.exists(d + "/deps"): deps.update({x: versions[x] for x in open(d + "/deps").read().split()})
        if "elm/random" in deps: deps["elm/time"] = "1.0.0"
        ej = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "test-dependencies": {"direct": {}, "indirect": {}},
              "dependencies": {"direct": dict(CORE, **deps), "indirect": {} if "elm/json" in deps else {"elm/json": "1.1.3"}}}
        ej.update(read("cffi.json"))
        if rel.startswith("ffi/"): ej["firmiana"] = {"c-ffi": {"sources": ["c/fixture.c"]}}
        if "firmiana" in ej: ej["firmiana"]["c-ffi"].setdefault("include-dirs", []).append(os.path.abspath(RT))
        yield d, "src/Main.fmn", ej


def assembled(d, w, ej):
    shutil.copytree(d, w + "/src", ignore=shutil.ignore_patterns("*.json", "*.md", "expected*", "expect*", "elm-stuff"))
    if os.path.isdir(d + "/c"): shutil.copytree(d + "/c", w + "/c")
    elif "firmiana" in ej: os.makedirs(w + "/c"); shutil.copy(TESTS + "/ffi/fixture/fixture.c", w + "/c")
    json.dump(ej, open(w + "/elm.json", "w"))


def said(text, work):
    """without what differs from run to run: the directory, the milliseconds, the pointers"""
    return re.sub(r"0x[0-9a-f]+|\d+(\.\d+)? ?(ms|milliseconds)|==\d+==", "#", text.replace(work, ""))


def one(job):
    a, home, root, i, d, f, ej = job
    w = os.path.join(root, str(i))
    if ej: assembled(d, w, ej)
    else: shutil.copytree(d, w, ignore=shutil.ignore_patterns("elm-stuff", "firmiana-stuff", "node_modules"), symlinks=True)
    rel = os.path.relpath(d, TESTS); name = "%s %s" % (rel, f)
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_CC_JOBS="1", CC=os.path.join(root, "cc.sh")); env.pop("FIRMIANA_HOME", None)
    try:
        built = {}
        for kind, limit in (("one", "1000000000000"), ("many", "0")):
            built[kind] = sh([a.elm, "make", f, "--debug", "--output=prog-" + kind], w, dict(env, FIRMIANA_SPLIT_LIMIT=limit), 600)
        if built["one"][0] or built["many"][0]:
            if built["one"][0] and built["many"][0] and not any(crashed(rel, built[k][0]) for k in built): return "refused", name, " ".join(re.findall(r"^-- ([A-Z][^-]*?) -", built["one"][1] + built["one"][2], re.M)[:2])
            k = "one" if built["one"][0] else "many"
            what = "both builds fail, one by a signal or status" if built["one"][0] and built["many"][0] else "only the build of %s fails" % k
            return "FAIL", name, "%s: %s" % (what, (built[k][1] + built[k][2])[-1500:])
        parts = glob.glob(w + "/elm-stuff/firmiana-native/prog-many.parts/part*.c")
        left = glob.glob(w + "/elm-stuff/firmiana-native/prog-many.parts/*.o") + glob.glob(w + "/elm-stuff/firmiana-native/prog-many.parts/*.err")
        if left: return "FAIL", name, "left behind: %s" % left
        if not parts: return "whole", name, ""
        count = collections.Counter()
        for l in subprocess.run(["nm", "-f", "sysv", w + "/prog-many"], capture_output=True, text=True).stdout.split("\n"):
            m = WRITABLE.match(l)
            if m and ".rel.ro" not in l and not m.group(1).startswith("fmn_slit"): count[m.group(1)] += 1
        twice = sorted(n for n, k in count.items() if k > 1 and re.match(r"fmn_|cte|clo|g\d", n))
        if twice: return "FAIL", name, "in more than one file: " + ", ".join(twice[:8])
        died = []

        def run(kind, **more):
            r = sh(["timeout", "30", "./prog-" + kind], w, dict(env, ASAN_OPTIONS="detect_leaks=1", **more), 40, "")
            if crashed(rel, r[0]): died.append("%s: exit %d %r %r" % (kind, r[0], r[1][-300:], r[2][-300:]))
            return r

        def ended(result):
            return ("FAIL", name, "ends by a signal or with status 124, 134 or 139\n  " + "\n  ".join(died[:2])) if died else result
        r1, rn = run("one"), run("many")
        same = lambda x, y: x[0] == y[0] and said(x[1], w) == said(y[1], w) and said(x[2], w).replace("prog-one", "P") == said(y[2], w).replace("prog-many", "P")
        if os.path.splitext(os.path.basename(f))[0] in INTERLEAVED:
            a0, b0 = run("one", FMN_WORKERS="0"), run("many", FMN_WORKERS="0")
            lines = lambda x: (x[0], sorted(said(x[1], w).split("\n")), re.findall(r"\blive\S* *[=:]? *\d+", x[2]))
            for how, x, y, ok in (("without workers", a0, b0, same(a0, b0)), ("with workers, sorted lines", r1, rn, lines(r1) == lines(rn))):
                if not ok: return ended(("FAIL", name, "%s:\n  one file: exit %d %r %r\n  N files:  exit %d %r %r" % (how, x[0], x[1][-300:], x[2][-300:], y[0], y[1][-300:], y[2][-300:])))
            return ended(("same", name, len(parts)))
        if same(r1, rn): return ended(("same", name, len(parts)))
        if not any(same(r1, run("many")) for _ in range(3)):
            if any(not same(r1, run("one")) for _ in range(4)):     # the program differs from itself: times, or processes, whose counts depend on their order
                part = lambda x: (x[0], sorted(said(x[1], w).split("\n")), re.findall(r"\blive\S* *[=:]? *\d+", x[2]))
                ones = [part(run("one")) for _ in range(6)] + [part(r1)]
                if any(part(run("many")) in ones for _ in range(4)): return ended(("output", name, ""))
                return ended(("varies", name, ""))
            return ended(("FAIL", name, "one file: exit %d %r %r\n  N files:  exit %d %r %r" % (r1[0], r1[1][-300:], r1[2][-300:], rn[0], rn[1][-300:], rn[2][-300:])))
        return ended(("same", name, len(parts)))
    finally:
        shutil.rmtree(w, ignore_errors=True)


def refusal(a, home, root):
    """a C compiler that fails on one file: its message and the command are shown, and nothing is left"""
    w = os.path.join(root, "refusal"); shutil.copytree(os.path.join(TESTS, "fib"), w, ignore=shutil.ignore_patterns("elm-stuff"))
    cc = os.path.join(w, "cc.sh")
    open(cc, "w").write('#!/bin/sh\ncase "$*" in *part01.c*) echo "part01.c:7:1: error: made to fail" >&2; exit 3;; esac\nexec %s "$@"\n' % a.cc); os.chmod(cc, 0o755)
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_SPLIT_LIMIT="0", CC=cc); env.pop("FIRMIANA_HOME", None)
    rc, out, err = sh([a.elm, "make", "src/Fibonacci.fmn", "--debug", "--output=prog"], w, env, 300)
    text = out + err
    good = rc != 0 and "made to fail" in text and "exit code 3" in text and "C COMPILER FAILED" in text and "part01.c -o" in text.replace("\n", " ") and not os.path.exists(w + "/prog")
    return "same" if good else "FAIL", "a C compiler that fails", 2 if good else text[-1500:]


WORKER = """module Main exposing (main)

main : Program () () ()
main =
    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }
"""


def choice(a, home, root):
    """the C compiler of a divided production program: --cc, CC, the newest clang on the PATH from 17, gcc; one file: cc"""
    w = os.path.join(root, "choice"); os.makedirs(w + "/src"); open(w + "/src/Main.fmn", "w").write(WORKER)
    json.dump({"type": "application", "source-directories": ["src"], "elm-version": "0.19.3", "test-dependencies": {"direct": {}, "indirect": {}},
               "dependencies": {"direct": CORE, "indirect": {"elm/json": "1.1.3"}}}, open(w + "/elm.json", "w"))
    real = shutil.which(a.cc) or a.cc

    def fake(d, name, version):
        p = os.path.join(w, d); os.makedirs(p, exist_ok=True); p += "/" + name
        open(p, "w").write('#!/bin/sh\n[ "$1" = --version ] && { echo "Some clang version %s.1.2 (x)"; exit 0; }\necho %s >> "%s/used"\nexec %s "$@"\n' % (version, d + "/" + name, w, real))
        os.chmod(p, 0o755)
    for d, name, version in (("old", "clang", 16), ("mid", "clang", 17), ("new", "clang", 23), ("base", "gcc", 0), ("base", "cc", 0)): fake(d, name, version)
    bad = []
    for what, dirs, cc, flags, limit, want, said in (
            ("no clang", ["base"], None, [], "0", "base/gcc", "compiled by gcc."), ("clang 16", ["old", "base"], None, [], "0", "base/gcc", "compiled by gcc."),
            ("clang 17", ["old", "mid", "base"], None, [], "0", "mid/clang", "compiled by clang 17 (" + w + "/mid/clang)."),
            ("the newest", ["mid", "new", "base"], None, [], "0", "new/clang", "compiled by clang 23 (" + w + "/new/clang)."),
            ("CC", ["new", "base"], w + "/old/clang", [], "0", "old/clang", "compiled by " + w + "/old/clang."),
            ("--cc", ["new", "base"], w + "/mid/clang", ["--cc=" + w + "/old/clang"], "0", "old/clang", "compiled by " + w + "/old/clang."),
            ("one file", ["new", "base"], None, [], "1000000000", "base/cc", None)):
        env = dict(os.environ, ELM_HOME=home, FIRMIANA_SPLIT_LIMIT=limit)
        for k in ("CC", "FIRMIANA_HOME"): env.pop(k, None)
        if cc: env["CC"] = cc
        # the PATH has no other clang or gcc: the real compiler finds its own as and ld by full paths, or in `tools`
        os.makedirs(w + "/tools", exist_ok=True)
        for t in ("as", "ld", "sh"):
            if not os.path.exists(w + "/tools/" + t): os.symlink(shutil.which(t), w + "/tools/" + t)
        env["PATH"] = ":".join([w + "/" + d for d in dirs] + [w + "/tools"])
        open(w + "/used", "w").close(); shutil.rmtree(w + "/prog", ignore_errors=True)
        rc, out, err = sh([a.elm, "make", "src/Main.fmn", "--optimize", "--output=prog", *flags], w, env, 300)
        used = set(open(w + "/used").read().split()); text = out + err
        if rc or used != {want} or (said not in text if said else "compiled by" in text): bad.append("%s: exit %d, used %s, %s" % (what, rc, sorted(used), text[-300:]))
    return "FAIL" if bad else "same", "the choice of the C compiler", "\n".join(bad)


def beside(a, home, root):
    """KNOWN-OWN: FIRMIANA_SPLIT_C=1 with --output=x.c: x.c is the same as without it, x.parts/ makes the same program (t5/ccparts.py), and a
    C compiler that fails stops ccparts.py"""
    w = os.path.join(root, "beside"); shutil.copytree(os.path.join(TESTS, "fib"), w, ignore=shutil.ignore_patterns("elm-stuff"))
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_SPLIT_LIMIT="0"); env.pop("FIRMIANA_HOME", None); env.pop("FIRMIANA_SPLIT_C", None)
    make = lambda c, e: sh([a.elm, "make", "src/Fibonacci.fmn", "--output=" + c], w, e, 300)
    r1, r2 = make("one.c", env), make("x.c", dict(env, FIRMIANA_SPLIT_C="1"))
    if r1[0] or r2[0]: return "FAIL", "the parts beside x.c", (r1[1] + r1[2] + r2[1] + r2[2])[-1500:]
    parts = sorted(glob.glob(w + "/x.parts/*.c")); bad = []
    if os.path.exists(w + "/one.parts"): bad.append("parts without the switch")
    if not parts: bad.append("no parts")
    if open(w + "/one.c").read() != open(w + "/x.c").read(): bad.append("x.c differs")
    cc = "%s -O1 -w -ffp-contract=off -fno-math-errno" % a.cc
    link = lambda c, files: sh([sys.executable, TESTS + "/t5/ccparts.py", "--cc=" + c, "--link=-lm -lpthread", "--out=prog", "--"] + files, w, env, 300)
    r = link(cc, parts) if parts else (1, "", "")
    one = sh(cc.split() + ["one.c", "-o", "prog1", "-lm", "-lpthread"], w, env, 300)
    ran = [sh(["./" + p], w, env, 40) for p in ("prog", "prog1")] if not (r[0] or one[0]) else []
    if not ran or ran[0] != ran[1] or crashed("fib", ran[0][0]): bad.append("the programs differ: %s" % (r[1] + r[2])[-500:])
    r = link(cc + " -include missing.h", parts)
    if r[0] != 1 or "ccparts: exit" not in r[1]: bad.append("a C compiler that fails: exit %d" % r[0])
    return "FAIL" if bad else "same", "the parts beside x.c", "; ".join(bad)


def main():
    p = argparse.ArgumentParser(); p.add_argument("--elm", required=True); p.add_argument("--elm-home", required=True); p.add_argument("--cc", default="gcc")
    p.add_argument("--san", action="store_true"); p.add_argument("--plain", action="store_true", help="without the counters, which turn the page pool off"); p.add_argument("--refused", action="store_true", help="show them"); p.add_argument("--only", default=""); p.add_argument("--part", default="0/1", help="K/N: every Nth program"); p.add_argument("-j", type=int, default=2); a = p.parse_args()
    a.elm = os.path.abspath(a.elm); home = os.path.abspath(a.elm_home)
    with tempfile.TemporaryDirectory(prefix="csplit") as root:
        flags = ("-O2 -g0" if a.plain else "-O1 -g0 -DFMN_STATS -DFMN_DROP_ALL") + (" -g1 -fsanitize=address,undefined -fno-sanitize-recover=undefined" if a.san else "")
        open(root + "/cc.sh", "w").write('#!/bin/sh\nexec %s "$@" %s\n' % (a.cc, flags)); os.chmod(root + "/cc.sh", 0o755)
        only = [x for x in a.only.split(",") if x]; k, n = map(int, a.part.split("/"))
        jobs = [(a, home, root, i, *x) for i, x in enumerate([(d, f, None) for d, f in programs(only)] + list(cases(only))) if i % n == k]
        with cf.ThreadPoolExecutor(a.j) as ex: results = list(ex.map(one, jobs))
        results += [refusal(a, home, root), choice(a, home, root), beside(a, home, root)]
    for kind, name, more in results:
        if kind in ("FAIL", "whole", "varies") or a.refused and kind == "refused": print("%s %s %s" % (kind, name, more))
    c = collections.Counter(r[0] for r in results)
    print("csplit: %d same, %d the same but for counts that vary, %d not divided, %d vary by themselves, %d refused, %d failed" % (c["same"], c["output"], c["whole"], c["varies"], c["refused"], c["FAIL"]))
    sys.exit(1 if c["FAIL"] or c["same"] < 2 else 0)


main()
