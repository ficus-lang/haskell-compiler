#!/usr/bin/env python3
"""kernels.py -- for the checks that run a translated program with the hand-written kernels (firmiana-tools/t5/kernel: .fmn and
the C part): the ELM_HOME with elm/bytes, the project, and the build beside the Haskell program."""
import glob, json, os, re, shutil, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
ROOT = os.path.dirname(os.path.dirname(TOOL))
KERNEL = os.path.join(TOOL, "kernel")
NAMES = os.path.join(TOOL, "t5-names.tsv")
sys.path.insert(0, os.path.join(ROOT, "firmiana-tests", "attach"))
import mkhome

# the compiler knows the cells of Kernel.IORef only then (Firmiana.Mono.Cell); every check that compiles a kernel imports this module
os.environ["FIRMIANA_SELFHOST"] = "1"

ELM = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
       "dependencies": {"direct": {"elm/bytes": "1.0.8", "elm/core": "1.0.5"}, "indirect": {"elm/json": "1.1.3"}},
       "test-dependencies": {"direct": {}, "indirect": {}}}


def home(work):
    """mkhome's, with elm/bytes: the kernels need it, a Vector cannot cross in an extern task"""
    h = os.path.join(work, "home-bytes"); mkhome.make(h)
    to = os.path.join(h, "0.19.3", "packages")
    shutil.copytree(os.path.join(mkhome.SRC, "elm", "bytes", "1.0.8"), os.path.join(to, "elm", "bytes", "1.0.8"),
                    ignore=shutil.ignore_patterns("artifacts.dat", "artifacts-firmiana.dat"))
    _, known = mkhome.read_registry(os.path.join(to, "registry.dat"))
    more = [e for e in mkhome.read_registry(os.path.join(mkhome.SRC, "registry.dat"))[1] if (e[0], e[1]) == (b"elm", b"bytes")]
    mkhome.write_registry(os.path.join(to, "registry.dat"), len(known) + 1, known + more)
    return h


def sources():
    """the C of the kernels"""
    return sorted(glob.glob(os.path.join(KERNEL, "*.c")))


def project(d, sources):
    """a project in `d` from the directories `sources`, the library and the kernels"""
    shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    for s in sources + [os.path.join(TOOL, "lib"), KERNEL]:
        if os.path.isdir(s): shutil.copytree(s, os.path.join(d, "src"), dirs_exist_ok=True, ignore=shutil.ignore_patterns("*.c", "t5-report.txt"))
    # the package module that T5.Integer uses, as a source file
    shutil.copy(os.path.join(ROOT, "core-packages", "cmditch", "elm-bigint", "BigInt.fmn"), os.path.join(d, "src"))
    json.dump(ELM, open(os.path.join(d, "elm.json"), "w"))
    return d


def make(run, compiler, env, d, main):
    """`main` (a path below src) as the program d/main: (exit code, what was said)"""
    rc, out = run([compiler, "make", "src/" + main, "--output=main.c"], d, env)
    if rc: return rc, out
    # the sections: a small program does not have the runtime functions (fmn_ffi_bytes ...) of the C functions that it does not use
    return run(["gcc", "-O1", "-w", "-ffp-contract=off", "-ffunction-sections", "-Wl,--gc-sections", "-I", os.path.join(ROOT, "runtime"), "main.c"]
               + sources() + ["-o", "main", "-lm", "-lpthread", "-lz"], d)


def packages(run, cwd):
    """for ghc: the packages in cabal's store, which GHC's own do not have"""
    version = run(["ghc", "--numeric-version"], cwd)[1].strip()
    dbs = [x for d in ("~/.cabal/store", "~/.local/state/cabal/store") for x in sorted(glob.glob(os.path.expanduser("%s/ghc-%s*/package.db" % (d, version))))]
    return ["-package-db", dbs[0]] if dbs else []


def haskell(run, r, files, needed):
    """the Haskell program r/want from {path below the root of the compiler, or a path of its own: where in r}, and r/hie"""
    for x in ("compiler/src", "builder/src", "src/utils", "terminal/impl", "terminal/src"): os.makedirs(os.path.join(r, x))
    for a, b in files.items():
        os.makedirs(os.path.dirname(os.path.join(r, b)), exist_ok=True); shutil.copy(os.path.join(ROOT, a), os.path.join(r, b))
    return run(["ghc", "-v0", "-w", "-O0", "-hide-all-packages"] + packages(run, r) + [x for p in ["base"] + needed for x in ("-package", p)]
               + ["-icompiler/src:builder/src:src/utils:src/sequential", "-fwrite-ide-info", "-outputdir", "o", "-hiedir=hie", "compiler/src/Main.hs", "-o", "want", "+RTS", "-M6g"], r)


def program(say, run, t5, compiler, env, work, name, files, needed, modules):
    """the program of check/NAME in both languages: the paths of (the Haskell program, the translated one), or None"""
    r = os.path.join(work, name); shutil.rmtree(r, ignore_errors=True)
    rc, out = haskell(run, r, files, needed)
    if rc: say(False, "%s program: Haskell" % name); print(out); return None
    rc, out = run([t5, "translate", "--hie", "hie", "--out", "fmn", "--names", NAMES] + modules, r)
    say(rc == 0, "%s program: everything is mapped, with main" % name)
    if rc:
        print(out + "\n".join(l for l in open(os.path.join(r, "fmn", "t5-report.txt")).read().split("\n") if "NOTE" not in l)); return None
    d = project(os.path.join(work, name + "-project"), [os.path.join(r, "fmn")])
    rc, out = make(run, compiler, env, d, "Compiler/Main.fmn")
    say(rc == 0, "%s program compiles to C, with the kernels" % name)
    if rc: print(out[-6000:]); return None
    return os.path.join(r, "want"), os.path.join(d, "main")


def table(say, run, t5, compiler, env, work):
    """Kernel.IO has every name of t5-io.tsv, with its type"""
    d = project(os.path.join(work, "table-project"), []); src = os.path.join(d, "src")
    rc, out = run([t5, "kernel-io", "--names", NAMES, "--out", os.path.join(src, "Table.fmn")], d)
    if rc: say(False, "t5 kernel-io"); print(out); return
    parts = open(os.path.join(src, "Table.fmn")).read().split("\n\n\n")
    types = [re.match(r"type (?:alias )?(\w+)", p).group(1) for p in parts if p.startswith("type ")]
    values = [p for p in parts if re.match(r"\w+ : ", p)]
    names = [p.split(" ")[0] for p in values]
    head = "module Table exposing (..)\n\nimport Kernel.Builder exposing (Builder)\nimport Kernel.ByteString exposing (ByteString)\nimport Kernel.IO exposing (%s)\nimport T5.IO exposing (ExitCode, IO)" % ", ".join(types)
    body = [p.split("\n")[0] + "\n%s =\n    Kernel.IO.%s" % (n, n) for p, n in zip(values, names)]
    open(os.path.join(src, "Table.fmn"), "w").write("\n\n\n".join([head] + body) + "\n")
    rc, out = run([compiler, "make", "src/Table.fmn", "--output=/dev/null"], d, env)
    say(rc == 0, "Kernel.IO has the %d functions of t5-io.tsv with their types" % len(names))
    if rc: print(out[-6000:])
