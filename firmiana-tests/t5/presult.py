#!/usr/bin/env python3
"""presult.py --compiler FIRMIANA [--t5 EXE] [--work DIR] [--projects N | --all] [--bench ROUNDS] [--corpus DIR ...]
The pilot P-result (T5-rules5): Reporting.Result, Canonicalize.Pattern and Canonicalize.Type, translated and compiled by Firmiana, against
Haskell on the modules of the typed corpus (corpus/pkgs-sample, corpus/apps).

1. FIRMIANA compiles a copy of each project, for the interfaces of its modules and packages; presult/Prep.hs puts them in one file.
2. presult/ResultCases.hs reads and parses each module, makes its environment, and canonicalizes every pattern and every type in it,
   as it is and changed in the ways that give each error. The Haskell program and the C program from t5 must print the same.
run.py calls it with a few projects (gate step t5); --all and --bench are run by hand."""
import argparse, json, os, re, resource, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
import pilots

CASES = os.path.join(HERE, "presult")
CORPUS = [os.path.join("corpus", "pkgs-sample"), os.path.join("corpus", "apps")]
ALSO = ("lenards/elm-pandemic-date", "etaque/elm-transit")          # and these, for INTEGER TOO LARGE and BAD RECORD EXTENSION
GATE = 12          # projects in the gate: every so many of the corpus

MAIN = """module Main exposing (main)

import Compiler.ResultCases as ResultCases
import T5.IO
import Task


type Msg
    = Done (Result T5.IO.Error ())


main : Program () () Msg
main =
    Platform.worker
        { init = \\_ -> ( (), Task.attempt Done ResultCases.run )
        , update =
            \\(Done result) model ->
                let
                    _ =
                        case result of
                            Ok () ->
                                ()

                            Err _ ->
                                Debug.log "exception" ()
                in
                ( model, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""


def workspace():
    """the directory with the corpus, from a worktree beside it or the main checkout"""
    return os.environ.get("T5_CORPUS_ROOT") or os.path.dirname(pilots.ROOT)


def version(s): return tuple(int(x) for x in s.split("."))


def within(what):
    """is a version in this range (1.0.0 <= v < 2.0.0, either sign with or without =), or the exact version"""
    m = re.match(r"(\S+) (<=?) v (<=?) (\S+)$", what)
    if not m: return lambda v: v == version(what)
    low, high = version(m.group(1)), version(m.group(4))
    return lambda v: (low <= v if m.group(2) == "<=" else low < v) and (v <= high if m.group(3) == "<=" else v < high)


def packages(project, home):
    """artifacts-firmiana.dat of each package of the home that the project depends on"""
    j = json.load(open(os.path.join(project, "elm.json"), encoding="utf-8"))
    deps = j["dependencies"]
    want = dict(deps.get("direct", {}), **deps.get("indirect", {})) if j["type"] == "application" else dict(deps)
    base = os.path.join(home, "0.19.3", "packages")
    found, seen, todo = [], set(), list(want.items())
    while todo:
        name, what = todo.pop()
        if name in seen or not os.path.isdir(os.path.join(base, name)): continue
        seen.add(name)
        inside = within(what)
        vs = sorted((v for v in os.listdir(os.path.join(base, name)) if re.match(r"[\d.]+$", v) and os.path.exists(os.path.join(base, name, v, "artifacts-firmiana.dat"))
                     and inside(version(v))), key=version)
        if not vs: continue
        found.append(os.path.join(base, name, vs[-1], "artifacts-firmiana.dat"))
        own = os.path.join(base, name, vs[-1], "elm.json")
        if os.path.exists(own): todo += list(json.load(open(own, encoding="utf-8"))["dependencies"].items())
    return found


def modules_of(p):
    """the modules of a project, in order"""
    found = []
    for s in json.load(open(os.path.join(p, "elm.json"), encoding="utf-8")).get("source-directories", ["src"]):
        for b, ds, fs in os.walk(os.path.join(p, s)):
            ds[:] = sorted(d for d in ds if d != "elm-stuff")
            found += [os.path.join(b, f) for f in sorted(fs) if f.endswith(".elm") and " " not in os.path.join(b, f)]
    return found


def this_version(path):
    """in the copy of a project: an application made for 0.19.1 is refused by 0.19.3"""
    j = json.load(open(path, encoding="utf-8"))
    j["elm-version"] = "0.19.3" if j["type"] == "application" else "0.19.0 <= v < 0.20.0"
    with open(path, "w", encoding="utf-8") as f: json.dump(j, f, indent=4)


def prepare(H, work, compiler, home, projects):
    """the list for the cases; the interface files are kept from run to run"""
    import typed_check
    data = os.path.join(work, "data"); os.makedirs(data, exist_ok=True)
    env = dict(os.environ, ELM_HOME=home); env.pop("FIRMIANA_HOME", None)
    lines, todo, shaders = [], [], []
    for n, p in enumerate(projects):
        name = re.sub(r"[^A-Za-z0-9]+", "-", os.path.relpath(p, workspace()))
        d = os.path.join(data, name)
        if not os.path.exists(os.path.join(d, "done")):
            shutil.rmtree(d, ignore_errors=True)
            shutil.copytree(p, os.path.join(d, "p"), ignore=shutil.ignore_patterns("elm-stuff", ".git", "node_modules"))
            files = typed_check.exposed_files(p) or [os.path.relpath(f, p) for f in modules_of(p)]
            this_version(os.path.join(d, "p", "elm.json"))
            # one that is rejected leaves the interfaces of the modules before it
            H.run(H.limited(["timeout", "120", compiler, "make"] + files + ["--output=/dev/null"]), os.path.join(d, "p"), env)
            elmi = [os.path.join(b, f) for b, _, fs in os.walk(os.path.join(d, "p", "elm-stuff")) for f in sorted(fs) if f.endswith(".elmi")]
            todo.append((d, elmi + packages(p, home)))
        lines.append("i " + os.path.join(d, "interfaces"))
        for f in modules_of(os.path.join(d, "p")):
            if "[glsl|" in open(f, encoding="utf-8", errors="replace").read(): shaders.append(f)
            else: lines.append("m " + f)
    if shaders: print("note t5 presult: %d modules with shaders left out (the GLSL parser is refused until the fixed point)" % len(shaders))
    if todo:
        r = subprocess.run(H.limited([os.path.join(work, "stage", "prep")]), input="".join(" ".join([os.path.join(d, "interfaces")] + fs) + "\n" for d, fs in todo), text=True, capture_output=True)
        if r.returncode: raise H.Failed("Prep.hs failed\n" + r.stderr[-2000:])
        for d, _ in todo: H.write(os.path.join(d, "done"), "")
    path = os.path.join(work, "list.txt"); H.write(path, "".join(l + "\n" for l in lines))
    return path


def timed(cmd, cwd, env, out):
    """(exit code, CPU seconds, the most memory in MB); the output goes into a file"""
    with open(out, "wb") as f:
        p = subprocess.Popen(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=8G", "-p", "MemorySwapMax=0", "--", "/usr/bin/time", "-f", "%U %S %M %e", "-o", out + ".time", "timeout", "1500"] + cmd, cwd=cwd, env=env, stdout=f, stderr=subprocess.PIPE)
        err = p.communicate()[1].decode("utf-8", "replace")
    t = open(out + ".time").read().strip().split("\n")[-1].split()
    return p.returncode, float(t[0]) + float(t[1]), int(t[2]) // 1024, float(t[3]), err


def check(H, t5, compiler, work, packages_, home, projects, rounds=0):
    work = os.path.join(work, "presult"); os.makedirs(work, exist_ok=True)
    stage = pilots.sources(H, work, CASES)
    H.must("compiling the Haskell cases", pilots.ghc(packages_) + ["compiler/src/Main.hs", "-o", "want", "+RTS", "-M6g", "-RTS"], stage)
    # no HIE file: t5 translates all that have one
    H.must("compiling Prep.hs", ["ghc", "-v0", "-w", "-j1", "-O1", "-DFIRMIANA_PERSISTENT_TYPES", "-outputdir", "o-prep", "-i" + ":".join(pilots.DIRS + [pilots.AUTOGEN])] + packages_ + [os.path.join(CASES, "Prep.hs"), "-o", "prep", "+RTS", "-M6g", "-RTS"], stage)
    listed = prepare(H, work, compiler, home, projects)
    p = pilots.firmiana(H, work, stage, t5, compiler, pilots.environment(work), MAIN, "-O2")

    def both(r, name):
        env = dict(os.environ, T5_RESULT="%s %s" % (listed, r))
        return [timed(cmd, d, env, os.path.join(work, name + "-" + side)) for side, d, cmd in (("haskell", stage, ["./want"]), ("firmiana", p, ["./main"]))]

    (rc1, _, _, _, err1), (rc2, _, _, _, err2) = both(0, "lines")
    if rc1: raise H.Failed("the Haskell program: exit %d %s" % (rc1, err1[-300:]))
    if rc2: print("FAIL presult: exit %d %s" % (rc2, err2.strip()[-300:]))
    n = bad = errors = modules = 0
    with open(os.path.join(work, "lines-haskell"), encoding="utf-8") as a, open(os.path.join(work, "lines-firmiana"), encoding="utf-8") as b:
        for w in a:
            g = b.readline(); n += 1
            modules += w.startswith("module ") and " patterns, " in w
            if w.startswith("all: "): errors = int(w.split()[3])
            if w == g: continue
            bad += 1
            if bad <= 3:
                at = next((j for j, (x, y) in enumerate(zip(w, g)) if x != y), min(len(w), len(g)))
                print("FAIL presult line %d at %d\n  haskell %s\n  fmn   %s" % (n, at, w[max(0, at - 80):at + 100], g[max(0, at - 80):at + 100]))
        bad += sum(1 for _ in b)
    print("t5 presult: %d projects, %d modules, %d lines, %d errors, %d differing" % (len(projects), modules, n, errors, bad))
    if rounds and not bad:
        for r in ("g1", "g%d" % (10 * rounds), "1", str(rounds)):
            h, f = both(r, "count")
            same = open(os.path.join(work, "count-haskell")).read() == open(os.path.join(work, "count-firmiana")).read()
            print("rounds %s: haskell %.2f s, %d MB; fmn %.2f s, %d MB; %s" % (r, h[1], h[2], f[1], f[2], "same counts" if same and not f[0] else "DIFFERENT")); bad += not same
    return bad + (rc2 != 0)


def corpus(paths):
    sys.path.insert(0, os.path.join(pilots.ROOT, "firmiana-tests"))
    import typed_check
    paths = [os.path.join(workspace(), p) for p in paths]
    return typed_check.find_projects([p for p in paths if os.path.isdir(p)])


def spread(projects, n):
    return projects if n <= 0 or len(projects) <= n else [projects[i * len(projects) // n] for i in range(n)]


def gate(H, t5, compiler, work, packages_):
    """for run.py: a few projects of the corpus, with a copy of the workspace's home that has their packages, so nothing is downloaded"""
    projects, home = corpus(CORPUS), os.path.join(workspace(), "elm-home-difftest")
    if not projects or not os.path.isdir(home):
        print("note t5 presult: not run, no corpus or no elm-home-difftest in %s (T5_CORPUS_ROOT)" % workspace()); return 0
    own = os.path.join(work, "presult-home")
    if not os.path.isdir(own): H.must("copying the home", ["cp", "-r", "--reflink=auto", home, own], work)
    return check(H, t5, compiler, work, packages_, own, spread(projects, GATE) + [p for p in projects if p.endswith(ALSO)])


def main():
    import run as H
    ap = argparse.ArgumentParser()
    ap.add_argument("--compiler", required=True); ap.add_argument("--t5")
    ap.add_argument("--elm-home", required=True, help="a home with the packages of the corpus; it is written to, so give a copy")
    ap.add_argument("--projects", type=int, default=GATE); ap.add_argument("--all", action="store_true")
    ap.add_argument("--bench", type=int, default=0, metavar="ROUNDS")
    ap.add_argument("--corpus", nargs="*", default=CORPUS)
    ap.add_argument("--work", default=os.path.join(pilots.ROOT, "dist-newstyle", "t5-harness"))
    a = ap.parse_args()
    work = os.path.abspath(a.work); os.makedirs(work, exist_ok=True)
    try: return check(H, H.translator(a.t5), os.path.abspath(a.compiler), work, H.dependencies(work), os.path.abspath(a.elm_home), spread(corpus(a.corpus), 0 if a.all else a.projects), a.bench) != 0
    except H.Failed as e: print("FAIL presult: %s" % e); return 1


if __name__ == "__main__":
    sys.exit(main())
