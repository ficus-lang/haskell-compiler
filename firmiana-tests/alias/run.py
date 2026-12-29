#!/usr/bin/env python3
"""ALIAS-1: the generated C has no fault that needs -fno-strict-aliasing (the runtime's mark FMN_ALIAS, runtime/fmn_rt.h). Gate step `alias`.

  python3 firmiana-tests/alias/run.py --elm BIN --elm-home H                    the step
  python3 firmiana-tests/alias/run.py --elm BIN --elm-home H --audit [--only GROUP,GROUP/NAME] [--list]     TypeSanitizer over every program

  O2, O3   the test runner of firmiana-tests/test1/project, built by gcc at -O0, -O2 and -O3 WITHOUT the flag that `fmn make` passes: the same output
           and the same exit status (bench/notes/GCC-O2-TEST1.md: at -O2 it crashed)
  tysan    clang's TypeSanitizer (-O1 -g -fsanitize=type -DFMN_NO_POOL: the pool gives a cell to an object of another type without the
           sanitizer seeing a free) over the runner and the programs of STEP: no report; and one of them without the marks: reports. clang is --clang, else /usr/bin/clang (the clang on the PATH
           may be another); its library libclang_rt.tysan is clang's own (compiler-rt), else that of a clang of the same major version in
           an llvm-mingw below firmiana-tools/win-host or tools of the workspace. Without one the line says that this part was SKIPPED
           (reports that come only from a cell used again in place are not counted: -DFMN_NO_REUSE; the comment of fmn_reuse, runtime/fmn_rt.h, has the
           reason why gcc keeps the order there. --reuse: with them)
Programs run in a 4 GB cgroup, two at a time (-j)."""
import argparse, collections, glob, json, os, re, shutil, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import programs
ROOT, WORK = programs.ROOT, programs.WORK
RUNTIME = os.path.join(ROOT, "runtime")
FLAGS = ["-std=c99", "-ffp-contract=off", "-fno-math-errno", "-w"]
LIBS = ["-lm", "-lpthread"]
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "--"] if shutil.which("systemd-run") and os.environ.get("XDG_RUNTIME_DIR") else []
# the programs of the step: closures, lists and Json.Decode's errors, Bytes, ports, tasks, views of strings
STEP = ["examples/indirectjson", "examples/lists", "utf8/Utf8Test", "effects2/E2PortsIn", "effects3/E3Errors-host", "strgrow/Grow"]
CONTROL = "examples/indirectjson"      # this one is also run without the marks: TypeSanitizer must see the fault then
# reports that are no fault: (pattern of a report's line, the reason)
KNOWN = []
MORE = ["-DFMN_NO_REUSE"]
MARK = "#  define FMN_ALIAS __attribute__((may_alias))\n"
REPORT = re.compile(r"ERROR: TypeSanitizer: [^\n]*\n([^\n]*)\n((?:\s+#\d[^\n]*\n)*)")


def sh(cmd, limit, **kw):
    try: return subprocess.run(cmd, capture_output=True, timeout=limit, **kw)
    except subprocess.TimeoutExpired as e: return subprocess.CompletedProcess(cmd, "timeout", e.stdout or b"", e.stderr or b"")


def tysan_library(clang):
    """(the archive, None) or (None, why not)"""
    if not shutil.which(clang): return None, "no " + clang
    own = sh([clang, "-print-file-name=libclang_rt.tysan.a"], 20).stdout.decode().strip()
    if os.path.isabs(own) and os.path.exists(own): return own, None
    major = re.search(r"version (\d+)", sh([clang, "--version"], 20).stdout.decode())
    major = major.group(1) if major else "?"
    main = os.path.join(WORK, "ficcus-haskell-compiler")
    for top in dict.fromkeys([ROOT, main]):
        found = sorted(glob.glob(os.path.join(top, "firmiana-tools", "win-host", "llvm-mingw-*", "lib", "clang", major, "lib", "linux", "libclang_rt.tysan-x86_64.a")))
        if found: return found[-1], None
    found = sorted(glob.glob(os.path.join(WORK, "tools", "llvm-mingw-*", "lib", "clang", major, "lib", "linux", "libclang_rt.tysan-x86_64.a")))
    return (found[-1], None) if found else (None, "no libclang_rt.tysan for clang %s (package compiler-rt)" % major)


def tysan_build(clang, lib, c, exe, more=()):
    p = sh([clang, *FLAGS, "-O1", "-g", "-fsanitize=type", "-DFMN_NO_POOL", *MORE, *more, "-c", c, "-o", exe + ".o"], 300)
    if p.returncode: return p.stderr.decode()[-600:]
    return None


def tysan_link(clang, lib, objects, exe):
    p = sh([clang, *objects, "-o", exe, "-Wl,--whole-archive", lib, "-Wl,--no-whole-archive", "-Wl,--export-dynamic", *LIBS, "-ldl", "-lrt", "-lresolv"], 120)
    return p.stderr.decode()[-600:] if p.returncode else None


def reports(err):
    """[(what, where)]: the line of the two types, and the innermost frames"""
    out = []
    for m in REPORT.finditer(err):
        what = re.sub(r"0x[0-9a-f]+", "ADDR", m.group(1).strip()); what = re.sub(r" (at|thread) ADDR| thread T\d+", "", what)
        frames = re.findall(r"#\d+ (?:0x[0-9a-f]+ )?(?:in )?(\S+)", m.group(2))
        out.append((what, " < ".join(frames[:3])))
    return out


def known(what, where):
    return next((why for pat, why in KNOWN if re.search(pat, what + " @ " + where)), None)


def unmark(c):
    """the C without the marks (FMN_ALIAS empty)"""
    text = open(c, encoding="utf-8", errors="surrogateescape").read()
    if text.count(MARK) != 1: raise RuntimeError("the definition of FMN_ALIAS is not in " + c)
    open(c, "w", encoding="utf-8", errors="surrogateescape").write(text.replace(MARK, "#  define FMN_ALIAS\n"))


def tysan_run(exe, cwd, runs, limit):
    """(the reports, how the runs ended)"""
    found, ends = [], []
    for args, env, data in runs:
        r = sh([*CAP, exe, *args], limit, cwd=cwd, input=data, env=dict(os.environ, **env))
        found += reports(r.stderr.decode("utf-8", "replace")); ends.append(r.returncode)
    return found, ends


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--clang", default="/usr/bin/clang"); ap.add_argument("-j", type=int, default=2)
    ap.add_argument("--audit", action="store_true"); ap.add_argument("--only"); ap.add_argument("--list", action="store_true")
    ap.add_argument("--reuse", action="store_true"); ap.add_argument("--unmarked", action="store_true", help="the C without the marks: what they repair")
    ap.add_argument("--limit", type=int, default=60, help="seconds of one run")
    ap.add_argument("--save", help="the reports of the audit as a JSON file")
    a = ap.parse_args()
    elm, home = os.path.abspath(a.elm), os.path.abspath(a.elm_home)
    tmp = tempfile.mkdtemp(prefix="alias.", dir=os.environ.get("TMPDIR"))
    counts = collections.Counter()

    def say(good, what, detail=""):
        counts["ok" if good else "failed"] += 1
        print(("ok   " if good else "FAIL ") + what + ("" if good or not detail else ": " + detail), flush=True)

    if a.reuse: MORE.clear()
    lib, why = tysan_library(a.clang)

    def one(p, strip=a.unmarked):
        """the program under TypeSanitizer: (its name, the reports or None, a text)"""
        d = os.path.join(tmp, p.name.replace("/", "."))
        try:
            if callable(p.project): os.makedirs(d); p.project(d)
            else: shutil.copytree(p.project, d, ignore=shutil.ignore_patterns("elm-stuff"))
            m = sh([elm, "make", p.main, "--output=x.c", "--rc"], 300, cwd=d, env=dict(os.environ, ELM_HOME=home))
            if m.returncode: return p, None, "no C: " + (m.stdout + m.stderr).decode()[-300:]
            if strip: unmark(os.path.join(d, "x.c"))
            inc = ["-I", RUNTIME, "-I", d]
            exe = os.path.join(d, "x.tysan"); objects = [exe + ".o"]
            bad = tysan_build(a.clang, lib, os.path.join(d, "x.c"), exe, [*p.defines, *inc])
            for i, s in enumerate(p.sources):
                bad = bad or tysan_build(a.clang, lib, s, exe + str(i), [*p.defines, *inc]); objects.append(exe + str(i) + ".o")
            bad = bad or tysan_link(a.clang, lib, objects, exe)
            if bad: return p, None, "no executable: " + bad
            found, ends = tysan_run(exe, d, p.runs, a.limit)
            return p, found, "exit " + " ".join(sorted(set(map(str, ends))))
        finally:
            shutil.rmtree(d, ignore_errors=True)

    def sanitize(ps):
        total = collections.OrderedDict()
        with ThreadPoolExecutor(a.j) as ex:
            for p, found, text in ex.map(one, ps):
                if found is None: say(False, "tysan %s" % p.name, text); continue
                new = [(w, at) for w, at in found if not known(w, at)]
                say(not new, "tysan %s: %d reports%s (%s)" % (p.name, len(new), "" if len(new) == len(found) else ", %d known" % (len(found) - len(new)), text))
                for r in found: total.setdefault(r, []).append(p.name)
        for (w, at), names in total.items():
            print("     %s%s\n        at %s; in %d programs: %s" % ("(known: %s) " % known(w, at) if known(w, at) else "", w, at, len(set(names)), " ".join(sorted(set(names))[:4])))
        if a.save: json.dump([[w, at, sorted(set(n))] for (w, at), n in total.items()], open(a.save, "w"), indent=1)

    try:
        chosen = [p for f in programs.GROUPS.values() for p in f()]
        if a.audit: chosen = [p for p in chosen if not a.only or any(p.name == o or p.name.startswith(o + "/") for o in a.only.split(","))]
        else: chosen = [p for p in chosen if p.name in STEP]
        if a.list:
            print("\n".join(p.name for p in chosen)); return 0
        if a.audit:
            if lib is None: sys.exit("alias: " + why)
            sanitize(chosen)
        else:
            c = programs.test1_runner(elm, home, os.path.join(tmp, "test1"))

            def leg(cc_opt):
                cc, opt = cc_opt
                exe = os.path.join(tmp, "runner-%s%s" % (os.path.basename(cc), opt))
                b = sh([cc, *FLAGS, opt, c, "-o", exe, *LIBS], 500)
                if b.returncode: return "no executable: " + b.stderr.decode()[-300:], None
                r = sh([*CAP, exe], 100, cwd=tmp)
                return r.returncode, re.sub(rb"\d+(\.\d+)? ?ms|Duration: .*", b"", r.stdout)
            legs = [("gcc", "-O0"), ("gcc", "-O2"), ("gcc", "-O3")]

            def tysan_runner():
                if lib is None: return None
                exe = os.path.join(tmp, "runner.tysan")
                return tysan_build(a.clang, lib, c, exe) or tysan_link(a.clang, lib, [exe + ".o"], exe) or tysan_run(exe, tmp, ONE, 100)
            ONE = programs.ONCE
            with ThreadPoolExecutor(a.j) as ex:
                f = ex.submit(tysan_runner); got = list(ex.map(leg, legs)); t = f.result()
            say(got[0][0] == 2 and len(got[0][1]) > 100, "the test1 runner at gcc -O0 ends with status 2", str(got[0])[:300])
            for (cc, opt), g in list(zip(legs, got))[1:]:
                say(g == got[0], "the test1 runner at %s %s without -fno-strict-aliasing = -O0" % (cc, opt), "status %s, not %s%s" % (g[0], got[0][0], "" if g[0] != got[0][0] else "; the output differs"))
            if lib is None: print("alias: TypeSanitizer SKIPPED: " + why)
            else:
                say(isinstance(t, tuple) and not [r for r in t[0] if not known(*r)], "tysan the test1 runner", str(t)[:600])
                if len(chosen) != len(STEP): say(False, "the programs of STEP are there", str([p.name for p in chosen]))
                sanitize(chosen)
                _, found, text = one(next(p for p in chosen if p.name == CONTROL), True)
                say(bool(found), "control: %s without the marks has reports" % CONTROL, text)
        print("alias: %d ok, %d failed%s" % (counts["ok"], counts["failed"], "" if lib or a.audit else ", TypeSanitizer skipped"))
        return 1 if counts["failed"] else 0
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
