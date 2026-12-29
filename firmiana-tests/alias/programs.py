"""The programs of the step `alias` (run.py): where their sources are and how they run. A Program is
  name     GROUP/NAME
  project  a directory with elm.json and src/, copied before the build, or a function that fills an empty directory
  main     the module file under src/
  runs     [(arguments, more environment, stdin bytes)]
  sources  C files linked with it (a host of ports, a shim); defines: their -D flags"""
import collections, glob, importlib.util, json, os, random, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.dirname(HERE)
ROOT = os.path.dirname(TESTS)
WORK = os.path.dirname(ROOT)          # the workspace: targets/elm, elm-home-difftest
Program = collections.namedtuple("Program", "name project main runs sources defines")
ONCE = [([], {}, b"")]


def load(path, name):
    """a test script as a module, for its lists of cases"""
    sys.path.insert(0, os.path.dirname(path))
    spec = importlib.util.spec_from_file_location(name, path); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
    return m


def has_main(path):
    return "\nmain " in "\n" + open(path, encoding="utf-8").read()


def target(d, name):
    """the Elm project of a target program, with the version of this compiler (its elm.json says 0.19.1)"""
    shutil.copytree(os.path.join(WORK, "targets", "elm", name), d, dirs_exist_ok=True, ignore=shutil.ignore_patterns("elm-stuff", "*.js"))
    f = os.path.join(d, "elm.json"); j = json.load(open(f)); j["elm-version"] = "0.19.3"; json.dump(j, open(f, "w"))


def targets():
    suite = json.load(open(os.path.join(WORK, "targets", "suite.json")))
    return [Program("targets/" + t["name"], lambda d, n=t["elm"]["dir"]: target(d, n), t["elm"]["main"], ONCE, [], []) for t in suite["tests"]]


def examples():
    ex = load(os.path.join(TESTS, "examples.py"), "alias_examples")
    out = []
    for n in dict.fromkeys(ex.RUN):
        src = os.path.join(TESTS, n, "src")
        mod = sorted(f for f in os.listdir(src) if f.endswith(".fmn"))[0]       # as examples.py
        out.append(Program("examples/" + n, os.path.join(TESTS, n), "src/" + mod, ONCE, [], []))
    return out


def io():
    m = load(os.path.join(TESTS, "io", "run.py"), "alias_io")
    out = []
    for c in sorted(glob.glob(os.path.join(TESTS, "io", "cases", "*"))):
        f = os.path.join(c, "case.json"); spec = json.load(open(f)) if os.path.exists(f) else {}
        if spec.get("kind", "run") not in ("run", "pipe"): continue
        stdin = spec.get("stdin", "null"); data = b""
        if isinstance(stdin, dict):
            data = stdin["text"].encode() if "text" in stdin else bytes.fromhex(stdin["hex"]) if "hex" in stdin else m.gen_lines(stdin["gen"]) if "gen" in stdin else b""
        def fill(d, c=c, spec=spec): shutil.rmtree(d); m.setup(c, d, deps=spec.get("deps", ()))
        main = "src/Main.fmn" if os.path.exists(os.path.join(c, "Main.fmn")) else "src/Main.elm"
        out.append(Program("io/" + os.path.basename(c), fill, main, [(m.args_of(spec), spec.get("env", {}), data)], [], []))
    return out


def strgrow():
    def fill(d):
        shutil.copytree(os.path.join(TESTS, "strgrow"), d, dirs_exist_ok=True, ignore=shutil.ignore_patterns("elm-stuff", "run.py"))
        shutil.copy(os.path.join(d, "growth", "Turns.fmn"), os.path.join(d, "src"))
    shapes = load(os.path.join(TESTS, "strgrow", "run.py"), "alias_strgrow").LINEAR
    return [Program("strgrow/Grow", fill, "src/Grow.fmn", ONCE, [], []),
            Program("strgrow/Turns", fill, "src/Turns.fmn", [([s, "300"], {}, b"") for s in shapes], [], [])]


def utf8():
    m = load(os.path.join(TESTS, "utf8", "run.py"), "alias_utf8")
    def fill(d):
        sources = {"Utf8Test.fmn": open(os.path.join(TESTS, "utf8", "src", "Utf8Test.fmn")).read(), "Cases.fmn": m.cases_module(*m.cases(1))}
        m.project(d, sources)
    return [Program("utf8/Utf8Test", fill, "src/Utf8Test.fmn", ONCE, [], [])]


def workers():
    m = load(os.path.join(TESTS, "workers", "run.py"), "alias_workers")
    out = []
    for p, mod in m.PROGRAMS:
        d = p if os.path.isabs(p) else os.path.join(TESTS, p)
        mod = mod or sorted(f[:-4] for f in os.listdir(d + "/src") if f.endswith(".fmn") and has_main(d + "/src/" + f))[0]
        out.append(Program("workers/%s-%s" % (p.replace("/", "_"), mod), d, "src/%s.fmn" % mod, ONCE, [], []))
    return out + [Program("workers/Names", os.path.join(TESTS, "workers"), "src/Names.fmn", ONCE, [], [])]


def effects():
    out = []
    e1 = os.path.join(TESTS, "effects")
    for f in sorted(os.listdir(e1 + "/src")):
        if has_main(e1 + "/src/" + f): out.append(Program("effects/" + f[:-4], e1, "src/" + f, ONCE, [], ["-DFMN_STEP_TEST=300"] if f.startswith("G17") else []))
    m2 = load(os.path.join(TESTS, "effects_e2.py"), "alias_e2")
    for n, t in m2.TESTS.items(): out.append(Program("effects2/" + n, os.path.join(TESTS, "effects2"), "src/%s.fmn" % n, [([], m2.envOf(t[0]), b"")], [], []))
    m3 = load(os.path.join(TESTS, "effects_e3.py"), "alias_e3")
    script = os.path.join(TESTS, "effects3")
    by = collections.OrderedDict()
    for n, (prog, mode, env, _, _) in m3.TESTS.items(): by.setdefault((prog, mode), []).append(([], env, b""))
    host = {"runner": ([], []), "host": ([script + "/host/host3.c"], ["-DFMN_HOST_MAIN=fmn_test_host_main", "-DFMN_RC"]), "api": ([script + "/host/host_api.c"], ["-DFMN_HOST_MAIN=api_main", "-DFMN_RC"])}
    for (prog, mode), runs in by.items(): out.append(Program("effects3/%s-%s" % (prog, mode), script, "src/%s.fmn" % prog, runs, *host[mode]))
    return out


GROUPS = collections.OrderedDict([("targets", targets), ("examples", examples), ("io", io), ("strgrow", strgrow), ("utf8", utf8), ("workers", workers), ("effects", effects)])


def test1_runner(compiler, home, d):
    """the C of the test runner that `fmn test` writes for firmiana-tests/test1/project (the program of bench/notes/GCC-O2-TEST1.md); it ends with
    status 2: the project has tests that fail"""
    proj = os.path.join(d, "project")
    shutil.copytree(os.path.join(TESTS, "test1", "project"), proj, ignore=shutil.ignore_patterns("elm-stuff"))
    env = dict(os.environ, ELM_HOME=home, CC="gcc")
    p = subprocess.run([compiler, "test", "--seed", "42", "--fuzz", "25"], cwd=proj, env=env, capture_output=True, text=True, timeout=300)
    if p.returncode != 2: raise RuntimeError("fmn test ended with %d\n%s" % (p.returncode, (p.stdout + p.stderr)[-1500:]))
    gen = os.path.join(proj, "elm-stuff", "firmiana-test")
    main = os.path.relpath(glob.glob(os.path.join(gen, "src", "*.fmn"))[0], gen)
    c = os.path.join(d, "runner.c")
    p = subprocess.run([compiler, "make", main, "--output=" + c], cwd=gen, env=env, capture_output=True, text=True, timeout=300)
    if p.returncode: raise RuntimeError("the runner's C: " + (p.stdout + p.stderr)[-1500:])
    return c
