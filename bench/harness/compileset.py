#!/usr/bin/env python3
"""compileset.py --dir DIR --compiler BIN [--only compile-a,compile-b] [--self-project DIR] -- the cases of the set
[compile] of benchtime.txt (BENCH-PREP): time and peak memory of the compiler itself.

Compilers: BIN (the Haskell compiler under test) and PINNED (the self-hosted one). For each case there is a row for the
time to C of each compiler, and a row per C compiler for the time from that C to an executable (of BIN's C; the label says
whether PINNED wrote the same bytes). Every run is cold: before it, untimed, a new project folder (no elm-stuff) and a new
package home without compiled artifacts.

MODES is the one place for modes: what the Firmiana side is given and which C compiler turns its C into an executable. A
later development mode is one more line here.

Cases: test1 (the runner `fmn test` writes for firmiana-tests/test1/project, as e1smoke.py), dx0 (firmiana-tests/dx0:
Hello to C, and the counter to HTML, which has no C step) and self (the compiler's own source, translated from this tree by
firmiana-tests/t5; --self-project names an existing translation: the `translated`, `lib` and `t5_assets.c` of an e1build.py
work folder, instead of building the HIE files and the translator, about 15 min untimed), and spa and elmc (two
applications of the corpus to JavaScript, by elm0193, BIN and PINNED; corpusjs.py).

Mode dev: `--dev` C by each compiler (production is --output=x.c), then the C compiler that `fmn make` picks for a
development build (terminal/src/DevMode.hs), with its flags. It has no row for an HTML product, which has no such build.

The compiler's own C is large enough that `fmn make --optimize` divides it (terminal/src/NativeSplit.hs). So for the case
self the gcc and clang rows compile the parts side by side and link them (ccdivided.py), -std=c99 -O2 as `fmn make`, with its
default number of jobs, which the label says; their peak memory is that of all C compilers together. The row
compile-self-gcc-onefile is one file, gcc -O1, for comparison with older figures. TinyC and development builds are not
divided, here as in `fmn make`. Its other C (the kernels and the pages' files, which only e1build.py knows) and its one-file
rows are compiled without -std=c99, as firmiana-tests/t5/e1build.py does: the kernels use POSIX calls that -std=c99 hides.

Peak memory of every other row is that of the largest process.

Every row that runs a compiler runs it without a network, its untimed builds too (nonet.py); C compiler rows do not.

A row whose untimed check fails is left out, with the rows that need its product; the list goes to DIR/failed.json
(rowfail.py).

Writes DIR/cases.json: {"compile-NAME": [case, ...]}. `compileset.py --fresh SPEC.json` is the untimed step before a run."""
import argparse, filecmp, glob, json, os, shlex, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WORK = os.path.dirname(REPO)
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import ccdivided
import corpusjs
import fmnflags
import nonet
import rowfail
T5 = os.path.join(REPO, "firmiana-tests", "t5")

# SET AT THE MERGE: the self-hosted twin of the BIN that is timed (bin/BUILDS.txt).
PINNED = os.path.join(WORK, "bin", "elmficINTEG44-self")
HOME_SRC = os.path.join(WORK, "elm-home-difftest", "0.19.3")
HOME_APPS = os.path.join(WORK, "elm-home-difftest-apps", "0.19.3")     # the packages of the corpus applications
CC_STD = fmnflags.STD     # a case with "std": [] is built without
CC_FLAGS = fmnflags.FP + ["-w"]     # then the mode's flags
MODES = [  # name, arguments and environment of `fmn make`, C compiler, its optimization ({opt}: the case's gcc level)
    {"name": "gcc", "firmiana": [], "env": {}, "cc": "gcc", "flags": ["{opt}", fmnflags.NO_ALIAS, fmnflags.POPCNT], "divides": True},
    {"name": "clang", "firmiana": [], "env": {}, "cc": "/usr/bin/clang-23", "flags": fmnflags.OPTIMIZED + [fmnflags.POPCNT], "divides": True},
    {"name": "tcc", "firmiana": [], "env": {}, "cc": "tcc", "flags": fmnflags.OPTIMIZED},     # as `fmn make --cc=tcc`, which TinyC takes
    # cc None: as DevMode.compiler chooses; flags: devCcFlags of terminal/src/Native.hs (no -mpopcnt)
    {"name": "dev", "firmiana": ["--dev"], "env": {}, "cc": None, "flags": fmnflags.DEV},
]
# opt: what `fmn make` uses (-O2). divided: the modes that divide compile the parts of the C; one_file: (mode, level) of one
# more row, that mode on the one file (-O1: e1build.py's recipe for one file, and the self figures before 28 Dec 2026)
CASES = {
    "test1": {"opt": "-O2", "runs": 5, "timeout": 900},
    "dx0": {"opt": "-O2", "runs": 5, "timeout": 900},
    "self": {"opt": "-O2", "std": [], "divided": True, "one_file": ("gcc", "-O1"), "runs": 3, "timeout": 1800,
             "rts": ["+RTS", "-xn", "-A16m", "-M9g", "-RTS"]},
    "spa": {"corpus": True, "runs": 5, "timeout": 900},
    "elmc": {"corpus": True, "runs": 5, "timeout": 900},
}
HELLO = """port module Hello exposing (main)


port output : String -> Cmd msg


main : Program (List String) () ()
main =
    Platform.worker
        { init = \\args -> ( (), output ("Hello from Firmiana! " ++ String.join "|" args) )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""
# run in the folder $0; the compiler's messages to stderr; `ok` on stdout when the product is there
SCRIPT = 'cd "$0" && p=$1 && shift && "$@" >&2 && test -s "$p" && echo ok'


class Failed(Exception):
    pass


def sh(cmd, cwd=None, env=None, limit=3600, ok=(0,)):
    """stdout and stderr of a command that must succeed"""
    p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, errors="replace", timeout=limit)
    if p.returncode not in ok:
        raise Failed("%s: exit %d: %s" % (" ".join(cmd[:4]), p.returncode, (p.stdout + p.stderr)[-1500:]))
    return p.stdout + p.stderr


def strip_home(home):
    """no compiled artifacts in the package home: the packages are compiled again, as on a first build"""
    for f in glob.glob(os.path.join(home, "**", "artifacts*.dat"), recursive=True):
        os.remove(f)


def fresh(spec_path):
    """the folder of a run: DIR/run with project/ (a copy of spec["project"]) and home/ (a copy of spec["home"])"""
    with open(spec_path) as f:
        spec = json.load(f)
    run = spec["run"]
    shutil.rmtree(run, ignore_errors=True)
    os.makedirs(run)
    shutil.copytree(spec["project"], os.path.join(run, "project"), ignore=shutil.ignore_patterns("elm-stuff"))
    shutil.copytree(spec["home"], os.path.join(run, "home"))
    if spec.get("build"):
        proj = os.path.join(run, "project")
        sh(spec["build"], proj, clean_env(spec["env"]))
        os.utime(os.path.join(proj, spec["touch"]))


def clean_env(extra):
    env = {k: v for k, v in os.environ.items() if k not in ("FIRMIANA_HOME", "FMN_FLAGS", "FMN_FLAGS_FILE", "FIRMIANA_SELFHOST", "ELM_HOME")}
    env["PATH"] = ":".join(p for p in env.get("PATH", "").split(":") if "wasi-sdk" not in p)
    return dict(env, **extra)


def package_home(d, source=HOME_SRC):
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d)
    shutil.copytree(source, os.path.join(d, "0.19.3"))
    strip_home(d)
    return d


def version(cc):
    path = shutil.which(cc)
    if not path:
        raise Failed("no C compiler %s" % cc)
    p = subprocess.run([path, "-v" if os.path.basename(cc) == "tcc" else "--version"], capture_output=True, text=True)
    return (p.stdout or p.stderr).strip().split("\n")[0]


def sha8(path):
    import hashlib
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()[:8]


# ---- the programs -------------------------------------------------------------------------
# each gives [(row part, project dir, package home, make arguments, product, {link} or None)]; link: extra C sources,
# include and library flags, and a check of the executable

def prog_test1(out, compiler, a):
    proj = os.path.join(out, "test1-project")
    shutil.rmtree(proj, ignore_errors=True)
    shutil.copytree(os.path.join(REPO, "firmiana-tests", "test1", "project"), proj, ignore=shutil.ignore_patterns("elm-stuff"))
    home = package_home(os.path.join(out, "test1-gen-home"))
    sh([compiler, "test", "--seed", "42", "--fuzz", "25"], proj, clean_env({"ELM_HOME": home, "CC": "gcc"}), ok=(2,))
    gen = os.path.join(out, "test1-gen")
    shutil.rmtree(gen, ignore_errors=True)
    shutil.copytree(os.path.join(proj, "elm-stuff", "firmiana-test"), gen, ignore=shutil.ignore_patterns("elm-stuff", "runner"))
    with open(os.path.join(gen, "elm.json")) as f:
        j = json.load(f)
    # its own src relative: each run has its own copy (the project's src and tests stay absolute)
    j["source-directories"] = ["src" if d.endswith(os.path.join("elm-stuff", "firmiana-test", "src")) else d
                               for d in j["source-directories"]]
    with open(os.path.join(gen, "elm.json"), "w") as f:
        json.dump(j, f, indent=4)
    main = os.path.relpath(glob.glob(os.path.join(gen, "src", "*.fmn"))[0], gen)
    return [("test1", gen, package_home(os.path.join(out, "test1-home")), [main], "runner.c",
             {"sources": [], "flags": [], "libs": ["-lm", "-lpthread"], "status": 2})]


def prog_dx0(out, compiler, a):
    proj = os.path.join(out, "dx0-project")
    shutil.rmtree(proj, ignore_errors=True)
    os.makedirs(proj)
    home = package_home(os.path.join(out, "dx0-home"))
    p = subprocess.run([compiler, "init"], cwd=proj, env=clean_env({"ELM_HOME": home}), input="y\n",
                       capture_output=True, text=True, timeout=600)
    if p.returncode:
        raise Failed("fmn init: %s" % (p.stdout + p.stderr)[-800:])
    shutil.rmtree(os.path.join(proj, "elm-stuff"), ignore_errors=True)
    with open(os.path.join(proj, "src", "Hello.fmn"), "w") as f:
        f.write(HELLO)
    strip_home(home)
    return [("dx0-hello", proj, home, ["src/Hello.fmn"], "hello.c",
             {"sources": [], "flags": [], "libs": ["-lm", "-lpthread"], "status": 0}),
            ("dx0-counter-html", proj, home, ["src/Main.fmn"], "main.html", None)]


def prog_self(out, compiler, a):
    sys.path.insert(0, os.path.join(REPO, "firmiana-tools", "t5", "check"))
    sys.path.insert(0, os.path.join(REPO, "firmiana-tools", "t5"))
    sys.path.insert(0, T5)
    import kernels, assets
    built = a.self_project
    if not built:
        import fixedpoint_gate
        work = os.path.join(out, "self-build")
        os.makedirs(work, exist_ok=True)
        hie, t5 = fixedpoint_gate.build(argparse.Namespace(hie=None, t5=None), work)
        if not hie:
            raise Failed("the HIE files or the translator could not be built")
        built = os.path.join(work, "e1")
        sh([sys.executable, os.path.join(T5, "e1build.py"), "--compiler", compiler, "--hie", hie, "--t5", t5,
            "--work", built, "--to", "translate"], limit=3600)
    proj = os.path.join(out, "self-project")
    kernels.project(proj, [os.path.join(built, "translated"), os.path.join(built, "lib")])
    home = kernels.home(os.path.join(out, "self-home"))
    strip_home(home)
    blob = os.path.join(out, "t5_assets.c")
    assets.make(compiler, blob, os.path.join(out, "assets"))
    return [("self", proj, home, ["src/Terminal/SelfMain.fmn"], "firmiana-e1.c",
             {"sources": kernels.sources() + [blob], "flags": ["-I" + os.path.join(REPO, "runtime")],
              "libs": ["-lm", "-lpthread", "-lz", "-lcurl"], "status": None})]


PROGRAMS = {"test1": prog_test1, "dx0": prog_dx0, "self": prog_self}


# ---- the rows -------------------------------------------------------------------------------

def dev_cc(c_file, project, link):
    """the C compiler of a development build, in the order of DevMode.compiler: TinyC first, but last for a program with
    threads or with C of its own"""
    with open(c_file, errors="replace") as f:
        threads = "#define FMN_MT 1\n" in f.read()
    with open(os.path.join(project, "elm.json")) as f:
        shims = "c-ffi" in f.read()
    names = ["clang", "gcc", "cc", "tcc"] if threads or shims or link["sources"] else ["tcc", "clang", "gcc"]
    path = clean_env({})["PATH"]
    for n in names:
        if shutil.which(n, path=path):
            return n
    raise Failed("no C compiler for a development build")


def spec(out, row, project, home, extra={}):
    run = os.path.join(out, "runs", row)
    path = os.path.join(out, "spec-%s.json" % row)
    with open(path, "w") as f:
        json.dump(dict(extra, run=run, project=project, home=home), f)
    return run, [sys.executable, "-B", os.path.abspath(__file__), "--fresh", path]


def variants(case, mode):
    """the rows of one C compiler: [(row name part, divided, gcc level)]"""
    divided = bool(case.get("divided") and mode.get("divides"))
    res = [(mode["name"], divided, case["opt"])]
    if case.get("one_file", ("",))[0] == mode["name"]:
        res.append((mode["name"] + "-onefile", False, case["one_file"][1]))
    return res


def divided_command(prog, mode_flags, std, parts, link, most, peak):
    """the command of a divided row: ccdivided.py on the parts, then the other C sources"""
    head = [prog] + std + CC_FLAGS
    tail = mode_flags + link["flags"]
    return ([sys.executable, "-B", os.path.join(HERE, "ccdivided.py"), "--cc=" + shlex.join(head + tail),
             "--own-cc=" + shlex.join([prog] + CC_FLAGS + tail), "--jobs=%d" % most, "--out=exe",
             "--link=" + " ".join(link["libs"]), "--peak=" + peak] + parts + ["--own"] + link["sources"])


def rows(out, compiler, name, a, fails):
    """the rows of one case; a row that fails goes to `fails`"""
    case = CASES[name]
    if case.get("corpus"):
        return corpusjs.rows(sys.modules[__name__], out, compiler, name, case, fails)
    res = []
    std = case.get("std", CC_STD)
    one_how = "" if std else ", no -std"
    most = ccdivided.jobs() if case.get("divided") else 0
    comps = [("haskell", compiler, case.get("rts", [])), ("selfhost", PINNED, [])]
    common = {"runs": case["runs"], "timeout": case["timeout"], "expect": "ok\n"}
    for part, project, home, main, product, link in PROGRAMS[name](out, compiler, a):
        fronts = []
        for m in MODES:     # one time-to-C row per distinct Firmiana side of the modes
            if (m["firmiana"], m["env"]) not in fronts:
                fronts.append((m["firmiana"], m["env"]))
        for n, (fargs, fenv) in enumerate(fronts):
            if link is None and fargs:
                continue
            tag = "" if n == 0 else "-" + next(m["name"] for m in MODES if (m["firmiana"], m["env"]) == (fargs, fenv))
            written = {}
            for who, exe, rts in comps:
                row = "compile-%s-%s%s" % (part, who, tag)
                run, prepare = spec(out, row, project, home)
                env = dict(fenv, ELM_HOME=os.path.join(run, "home"), **nonet.ENV,
                           **({"FIRMIANA_SELFHOST": "1"} if name == "self" else {}))
                make = [exe, "make"] + main + ["--output=" + product] + fargs + rts
                # one untimed build: it checks the case before the timing, and gives the C
                got = os.path.join(out, row + "." + product.rsplit(".", 1)[1])
                # a divided case: BIN's untimed build also writes the parts beside its C (the timed runs do not)
                split = bool(case.get("divided") and who == "haskell" and not fargs and link is not None)
                def build():
                    sh(prepare)
                    sh(nonet.PREFIX + make, os.path.join(run, "project"), clean_env(dict(env, **({"FIRMIANA_SPLIT_C": "1"} if split else {}))),
                       case["timeout"])
                    shutil.copy(os.path.join(run, "project", product), got)
                    if split:
                        parts = os.path.join(out, row + ".parts")
                        shutil.rmtree(parts, ignore_errors=True)
                        shutil.copytree(os.path.join(run, "project", os.path.splitext(product)[0] + ".parts"), parts)
                if not fails.check(row, build):
                    continue
                written[who] = got
                res.append(dict(common, name=row, prepare=prepare, env=env,
                                label="%sto %s; %s, sha8 %s%s; %s" % ("dev (--dev) " if "--dev" in fargs else "",
                                                              product.rsplit(".", 1)[1].upper(), os.path.basename(exe),
                                                              sha8(os.path.realpath(exe)), " " + " ".join(rts) if rts else "",
                                                              nonet.LABEL),
                                cmd=["sh", "-c", nonet.SCRIPT, os.path.join(run, "project"), product] + make))
            if link is None:
                continue
            if "haskell" not in written:
                for m in MODES:
                    if (m["firmiana"], m["env"]) == (fargs, fenv):
                        fails.add("compile-%s-%s" % (part, m["name"]), "left out: BIN wrote no C for it")
                continue
            if "selfhost" not in written:
                same = "wrote none"
            else:
                same = "wrote " + ("the same bytes" if filecmp.cmp(written["haskell"], written["selfhost"], shallow=False)
                                   else "OTHER bytes")
            for m in MODES:
                if (m["firmiana"], m["env"]) != (fargs, fenv):
                    continue
                for tag_m, divided, level in variants(case, m):
                    row = "compile-%s-%s" % (part, tag_m)
                    flags = [w.replace("{opt}", level) for w in m["flags"]]
                    run = os.path.join(out, "runs", row)
                    prepare = ["sh", "-c", 'rm -rf "$0" && mkdir -p "$0"', run]
                    peak = os.path.join(out, row + ".peak")
                    made = {}
                    def build():
                        prog = m["cc"] or dev_cc(written["haskell"], project, link)
                        if divided:
                            parts = sorted(glob.glob(os.path.join(out, "compile-%s-haskell.parts" % part, "*.c")))
                            if not parts:
                                raise Failed("BIN wrote no parts of its C")
                            made["cc"] = divided_command(prog, flags, CC_STD, parts, link, most, peak)
                            made["how"] = "%d parts, %s, %d jobs, peak of all compilers together" % (
                                len(parts), " ".join(flags), most)
                        else:
                            made["cc"] = ([prog] + std + CC_FLAGS + flags + [written["haskell"]] + link["sources"]
                                          + link["flags"] + ["-o", "exe"] + link["libs"])
                            made["how"] = ("one file, " if case.get("divided") else "") + (" ".join(flags) or "no flags") + one_how
                        made["version"] = version(prog)
                        sh(prepare)
                        sh(made["cc"], run, clean_env({}), case["timeout"])
                        if link["status"] is not None:     # the program built works
                            sh(["./exe"], run, clean_env({}), 600, ok=(link["status"],))
                    if not fails.check(row, build):
                        continue
                    res.append(dict(common, name=row, prepare=prepare, env={},
                                    label="C to executable; %s; %s; C of haskell, selfhost %s" %
                                          (("dev build: " if m["cc"] is None else "") + made["version"], made["how"], same),
                                    cmd=["sh", "-c", SCRIPT, run, "exe"] + made["cc"],
                                    **({"jobs": most, "peak_file": peak} if divided else {})))
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--fresh")
    ap.add_argument("--dir")
    ap.add_argument("--compiler")
    ap.add_argument("--only")
    ap.add_argument("--self-project")
    a = ap.parse_args()
    if a.fresh:
        fresh(a.fresh)
        return 0
    out = os.path.abspath(a.dir)
    os.makedirs(out, exist_ok=True)
    bad = nonet.problem()
    if bad:
        print("compileset: FAILED %s" % bad)
        return 1
    names = a.only.split(",") if a.only else ["compile-" + n for n in CASES]
    unknown = [g for g in names if g[len("compile-"):] not in CASES]
    if unknown:
        print("compileset: FAILED no case %s" % ", ".join(unknown))
        return 1
    res, fails = {}, rowfail.Failures([Failed])
    for group in names:     # a case that cannot be set up is one failure, with no rows
        res[group] = []
        def build():
            res[group] = rows(out, os.path.abspath(a.compiler), group[len("compile-"):], a, fails)
        fails.check(group, build)
        print("compileset: built %s, %d rows" % (group, len(res[group])), flush=True)
    with open(os.path.join(out, "cases.json"), "w") as f:
        json.dump(res, f, indent=1)
    fails.write(out)
    return 0     # the rows that failed are in failed.json


if __name__ == "__main__":
    sys.exit(main())
