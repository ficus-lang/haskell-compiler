#!/usr/bin/env python3
"""samecode.py --old BIN --new BIN --work DIR [--only SUBSTRING,..] [--plant] -- RELEASE-1: the release binary generates the
code that the frozen (timed) compiler generates.

Both compilers write the C, the JavaScript and the WebAssembly page's C (a command line program: the C of its .wasm) of
  bench    every Firmiana program of the benchmark sets of bench/ (the cases of bench/harness), with the harness's flags
  jsid     the 28 programs of the JavaScript identity suite (firmiana-tests/jsid: 14 programs, dev and --optimize)
  targets  the 16 targets (firmiana-tests/runall/suite.json)
Each program is compiled by both in the same folder, and the files are compared byte for byte. The only difference allowed
is in a line that holds the compiler's commit, version or date: such a line must be equal once each side's own stamp is
replaced. A program that one compiler refuses must be refused by the other with the same message.

--only compiles the programs whose name holds one of the words. --plant changes one line of the first C file that --new
writes: the run must then fail (it shows that a difference is found). Exit status 0: no difference.

Needs wasi-sdk, the workspace's elm-home-difftest and elm-home-difftest-apps, and for the program "self" the HIE files and
t5 (built here, by bench/harness/compileset.py). Run it through firmiana-tests/gatelock.sh and under a memory cap:
    bash firmiana-tests/gatelock.sh run -x samecode systemd-run --user --scope -q -p MemoryMax=10G -p MemorySwapMax=0 -- \
        timeout 10800 python3 -B firmiana-tests/release/samecode.py --old ../bin/elmficINTEG44 --new ../bin/elmficREL1 --work DIR
"""
import argparse, concurrent.futures, glob, json, os, queue, re, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
WORK = os.path.dirname(REPO)
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.join(REPO, "bench", "harness"))
sys.path.insert(0, os.path.join(REPO, "bench", "morphic"))
import compileset
import corpusjs
import gate
import roc
import variant

HOMES = {"test": os.path.join(WORK, "elm-home-difftest", "0.19.3"), "apps": os.path.join(WORK, "elm-home-difftest-apps", "0.19.3")}
MAKE_LIMIT = 1800
WASI = os.environ.get("WASI_SDK_PATH") or "/opt/wasi-sdk"


# ---- the programs ------------------------------------------------------------------------------------------------------
class Program:
    """One program: `tree` is copied fresh for each compiler to the same path, `sub` is the project inside it, `main` the
    entry; `c`, `js`, `wasm` are the flags of the three outputs; `home` a key of HOMES or a folder."""
    def __init__(self, group, name, tree, sub, main, c=(), js=(), wasm=(), env={}, home="test", rts=(), wasm_page=True):
        self.group, self.name, self.tree, self.sub, self.main = group, name, tree, sub, main
        self.flags = {"c": list(c), "js": list(js), "wasm": list(wasm)}
        self.env, self.home, self.rts, self.wasm_page = env, home, list(rts), wasm_page


def bench_programs():
    """every Firmiana program that a case of the benchmark sets names, once"""
    bench = os.path.join(REPO, "bench")
    res = {}

    def add(name, suite, project, main, flags, env={}):
        # the tree copied is the suite's folder: projects name sources beside them (../common/src)
        tree = os.path.join(bench, suite)
        res.setdefault(name, Program("bench", name, tree, os.path.relpath(project, tree), main, flags, flags, flags, env))

    optimize = ["--optimize"]
    for suite, case in gate.timed_cases():
        prog = gate.program_of(case)
        if suite == "tasks":
            if case["name"].endswith("-firmiana"):
                add("tasks-" + prog, "tasks", os.path.join(bench, "tasks", prog), "src/Main.fmn", optimize)
        elif not gate.is_firmiana(suite, case):
            continue
        elif suite == "gourdon":     # gate.build: no --optimize
            where, src = {"countprimes": ("gourdon", "CountPrimes"), "countsplit": ("gourdon", "CountSplit"),
                          "countplan": ("gourdon", "CountPlan"), "pagesieve": ("pagesieve", "PageSieve")}[prog]
            add("gourdon-" + prog, where, os.path.join(bench, where), "src/%s.fmn" % src, [])
        elif suite == "clbg":
            add("clbg-" + prog, "clbg", os.path.join(bench, "clbg", prog), "src/Main.fmn", optimize)
        else:
            name = prog[:-len("-firmiana")]
            where = roc.firmiana_dir(name)
            add("morphic-" + name, os.path.relpath(where, bench).split(os.sep)[0], where, "src/Main.fmn", optimize)
    for row, (base, env) in variant.ROWS.items():
        name = base[len("morphic-"):-len("-firmiana")]
        add(row, "morphic", os.path.join(bench, "morphic", name), "src/Main.fmn", optimize, env)
    return list(res.values())


def compile_programs(prep, old, only):
    """the programs of the set [compile]: projects made once (by --old, as compileset.py does), compiled by both"""
    res = []
    wanted = lambda n: not only or any(w in n for w in only)
    a = argparse.Namespace(self_project=None)
    for case, names in (("test1", ["test1"]), ("dx0", ["dx0-hello", "dx0-counter-html"]), ("self", ["self"])):
        if not any(wanted("compile-" + n) for n in names):
            continue
        out = os.path.join(prep, case)
        os.makedirs(out, exist_ok=True)
        for part, project, home, main, product, link in compileset.PROGRAMS[case](out, old, a):
            shutil.rmtree(os.path.join(project, "elm-stuff"), ignore_errors=True)
            env, rts = {}, []
            if case == "self":
                env, rts = {"FIRMIANA_SELFHOST": "1"}, compileset.CASES["self"]["rts"]
            tree = os.path.join(prep, "tree-" + part)
            shutil.rmtree(tree, ignore_errors=True)
            shutil.copytree(project, tree)
            res.append(Program("bench", "compile-" + part, tree, ".", main[0], env=env, home=home, rts=rts))
    for name, (folder, entry, _) in corpusjs.APPS.items():     # to JavaScript without --optimize, as the harness
        if not wanted("compile-" + name):
            continue
        tree = os.path.join(prep, "tree-" + name)
        shutil.rmtree(tree, ignore_errors=True)
        shutil.copytree(os.path.join(WORK, "corpus", "apps", folder), tree, ignore=shutil.ignore_patterns("elm-stuff", "node_modules"))
        path = os.path.join(tree, "elm.json")
        with open(path) as f:
            j = json.load(f)
        j["elm-version"] = "0.19.3"
        with open(path, "w") as f:
            json.dump(j, f, indent=4)
        res.append(Program("bench", "compile-" + name, tree, ".", entry, home="apps"))
    return res


def js_set_programs(prep):
    """the 13 programs of the set [js], as firmiana-tests/bench/ann.py builds them: JavaScript with --optimize (Debug.log
    replaced by a local function), C with --rc, WebAssembly as a command"""
    with open(os.path.join(WORK, "targets", "suite.json")) as f:
        tests = json.load(f)["tests"]
    res = {}
    for t in tests:
        d, main = t["elm"]["dir"], t["elm"]["main"]
        if d in res:
            continue
        module = os.path.splitext(os.path.basename(main))[0]
        tree = os.path.join(prep, "ann-" + d)
        shutil.rmtree(tree, ignore_errors=True)
        src = os.path.join(WORK, "targets", "elm", d)
        for sub in ("plain", "opt"):
            shutil.copytree(os.path.join(src, "src"), os.path.join(tree, sub, "src"))
            with open(os.path.join(src, "elm.json")) as f:
                text = re.sub(r'("elm-version"\s*:\s*")[^"]*(")', r"\g<1>0.19.3\g<2>", f.read())
            with open(os.path.join(tree, sub, "elm.json"), "w") as f:
                f.write(text)
        path = os.path.join(tree, "opt", main)
        with open(path, encoding="utf-8") as f:
            text = f.read()
        with open(path, "w", encoding="utf-8") as f:
            f.write(text.replace("Debug.log", "annLog") + "\n\nannLog : String -> () -> ()\nannLog s unit =\n    unit\n")
        p = Program("bench", "ann-" + module, tree, "plain", main, c=["--rc"], js=["--optimize"], wasm_page=False)
        p.js_sub = "opt"
        res[d] = p
    return list(res.values())


def jsid_programs():
    res = []
    tree = os.path.join(REPO, "firmiana-tests", "jsid")
    for name in sorted(os.listdir(tree)):
        srcs = sorted(glob.glob(os.path.join(tree, name, "src", "*.elm")))
        main = "src/" + os.path.basename(srcs[0])
        for mode, flags in (("dev", []), ("optimize", ["--optimize"])):
            res.append(Program("jsid", "jsid-%s-%s" % (name, mode), tree, name, main, flags, flags, flags))
    return res


def target_programs():
    with open(os.path.join(REPO, "firmiana-tests", "runall", "suite.json")) as f:
        tests = json.load(f)["tests"]
    res = []
    for t in tests:     # "../dir/src/X.fmn": the Firmiana sources of the targets are the projects firmiana-tests/dir
        src = os.path.normpath(os.path.join(REPO, "firmiana-tests", "runall", t["fmn"]))
        project = os.path.dirname(os.path.dirname(src))
        res.append(Program("targets", "target-" + t["name"], project, ".", os.path.relpath(src, project)))
    return res


def reason(message):
    """the title and the first heading of a refusal, for the list at the end"""
    heads = [l.strip("- ").strip() for l in message.split("\n") if l.startswith("-- ")]
    return " / ".join(heads[:2]) or " ".join(message.split())[-120:]


# ---- compiling ----------------------------------------------------------------------------------------------------------
def stamps(binary):
    """(commit, version, date) of `fmn version`: fmn 0.1.0-beta (1234abcd, 2027-01-02)"""
    said = subprocess.run([binary, "version"], capture_output=True, text=True, timeout=60).stdout
    m = re.match(r"^\S+ (\S+) \(([^,()]+), ([^()]+)\)", said)
    if not m:
        sys.exit("samecode: %s version says %r" % (binary, said))
    return (m[2], m[1], m[3])


def environment(extra, home):
    env = {k: v for k, v in os.environ.items() if k not in ("FIRMIANA_HOME", "FMN_FLAGS", "FMN_FLAGS_FILE", "FIRMIANA_SELFHOST", "ELM_HOME")}
    return dict(env, ELM_HOME=home, WASI_SDK_PATH=WASI, **extra)


def home_for(p, who, slot):
    """a package home of this compiler and this worker, without compiled artifacts when it is made"""
    src = HOMES.get(p.home, p.home)
    key = p.home if p.home in HOMES else p.name
    d = os.path.join(slot, "home-%s-%s" % (who, key))
    if not os.path.isdir(d):
        shutil.copytree(src, os.path.join(d, "0.19.3") if p.home in HOMES else d, symlinks=True)
        compileset.strip_home(d)
    return d


def read_c(project):
    """the C that `make` left under elm-stuff (not the package sources), and it is removed for the next output"""
    res = {}
    for d in glob.glob(os.path.join(project, "elm-stuff", "firmiana-*")):
        if os.path.basename(d) in ("firmiana-overlay",):
            continue
        for path in sorted(glob.glob(os.path.join(d, "**", "*.c"), recursive=True)):
            with open(path, "rb") as f:
                res["stuff/" + os.path.relpath(path, os.path.join(project, "elm-stuff"))] = f.read()
        if os.path.basename(d) in ("firmiana-native", "firmiana-web"):
            shutil.rmtree(d)
    return res


def one_output(p, binary, mode, tree, home, slot):
    """("ok" | "refused", {file name: bytes}, message)"""
    sub = getattr(p, "js_sub", None) if mode == "js" else None
    project = os.path.normpath(os.path.join(tree, sub or p.sub))
    out = os.path.join(slot, "out")
    if mode == "c":
        names = ["x.c"]
    elif mode == "js":
        names = ["x.js"]
    else:
        names = ["x.html", "x.wasm"] if p.wasm_page else ["x.wasm"]
    for name in names:
        shutil.rmtree(out, ignore_errors=True)
        os.makedirs(out)
        cmd = [binary, "make", p.main, "--output=" + os.path.join(out, name)] + p.flags[mode]
        if mode == "wasm":
            cmd.append("--target=wasm")
        run = subprocess.run(cmd + p.rts, cwd=project, env=environment(p.env, home), capture_output=True, timeout=MAKE_LIMIT)
        if run.returncode == 0:
            break
        read_c(project)
    said = (run.stderr + run.stdout).decode("utf-8", "replace")
    if run.returncode:
        read_c(project)
        if run.returncode < 0 or run.returncode > 1:
            return ("crashed %d" % run.returncode, {}, said[-2000:])
        return ("refused", {}, said)
    files = {}
    for path in sorted(glob.glob(os.path.join(out, "*"))):
        if path.endswith(".c") or (mode == "js" and path.endswith(".js")):
            with open(path, "rb") as f:
                files[os.path.basename(path)] = f.read()
    c = read_c(project)
    if mode != "js":
        files.update(c)
    return ("ok", files, name)


def compile_all(p, binary, who, slot):
    tree = os.path.join(slot, "tree")
    shutil.rmtree(tree, ignore_errors=True)
    shutil.copytree(p.tree, tree, ignore=shutil.ignore_patterns("elm-stuff", "node_modules", "__pycache__"), symlinks=True)
    home = home_for(p, who, slot)
    return {mode: one_output(p, binary, mode, tree, home, slot) for mode in ("c", "js", "wasm")}


# ---- comparing ----------------------------------------------------------------------------------------------------------
def unstamp(line, stamp):
    for value, mark in zip(stamp, (b"<commit>", b"<version>", b"<date>")):
        line = line.replace(value.encode(), mark)
    return line


def same(a, b, stamp_a, stamp_b):
    """(equal or only stamp lines differ, number of stamp lines that differ, the first other difference)"""
    if a == b:
        return True, 0, None
    la, lb = a.split(b"\n"), b.split(b"\n")
    if len(la) != len(lb):
        return False, 0, "%d lines and %d lines" % (len(la), len(lb))
    stamped = 0
    for n, (x, y) in enumerate(zip(la, lb), 1):
        if x != y:
            if unstamp(x, stamp_a) != unstamp(y, stamp_b):
                return False, stamped, "line %d: %r / %r" % (n, x[:160], y[:160])
            stamped += 1
    return True, stamped, None


def compare(p, old, new, stamp_a, stamp_b, refusals):
    """(counts, [differences]) of one program"""
    counts, diffs = {}, []
    for mode in ("c", "js", "wasm"):
        (sa, fa, ma), (sb, fb, mb) = old[mode], new[mode]
        if sa != sb:
            diffs.append("%s %s: old %s, new %s: %s" % (p.name, mode, sa, sb, (ma if sa != "ok" else mb)[-600:]))
        elif sa != "ok":
            ok, _, first = same(ma.encode(), mb.encode(), stamp_a, stamp_b)
            if sa != "refused" or not ok:
                diffs.append("%s %s: %s, messages differ or a crash: %s" % (p.name, mode, sa, first or ma[-600:]))
            else:
                counts[mode + " refused by both"] = 1
                refusals.setdefault((mode, reason(ma)), []).append(p.name)
        elif sorted(fa) != sorted(fb) or not fa:
            diffs.append("%s %s: files %s and %s" % (p.name, mode, sorted(fa), sorted(fb)))
        else:
            for name in sorted(fa):
                ok, stamped, first = same(fa[name], fb[name], stamp_a, stamp_b)
                if not ok:
                    diffs.append("%s %s %s: %s" % (p.name, mode, name, first))
                    continue
                kind = mode + " identical" if not stamped else mode + " differing in stamp lines only"
                counts[kind] = counts.get(kind, 0) + 1
                counts["bytes"] = counts.get("bytes", 0) + len(fa[name])
    return counts, diffs


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--old", required=True)
    ap.add_argument("--new", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--only")
    ap.add_argument("--plant", action="store_true")
    ap.add_argument("--jobs", type=int, default=2)
    a = ap.parse_args()
    old, new, work = os.path.abspath(a.old), os.path.abspath(a.new), os.path.abspath(a.work)
    only = a.only.split(",") if a.only else None
    stamp_a, stamp_b = stamps(old), stamps(new)
    print("old %s %s\nnew %s %s" % (os.path.basename(old), stamp_a, os.path.basename(new), stamp_b), flush=True)
    prep = os.path.join(work, "prep")
    os.makedirs(prep, exist_ok=True)
    programs = bench_programs() + js_set_programs(prep) + jsid_programs() + target_programs()
    programs = [p for p in programs if not only or any(w in p.name for w in only)]
    programs += compile_programs(prep, old, only)
    slots = queue.Queue()
    for i in range(a.jobs):
        os.makedirs(os.path.join(work, "slot%d" % i), exist_ok=True)
        slots.put(os.path.join(work, "slot%d" % i))
    planted, refusals = [], {}

    def run(p):
        slot = slots.get()
        try:
            ra = compile_all(p, old, "old", slot)
            rb = compile_all(p, new, "new", slot)
            if a.plant and not planted and rb["c"][0] == "ok" and rb["c"][1]:
                name = sorted(rb["c"][1])[0]
                lines = rb["c"][1][name].split(b"\n")
                lines[len(lines) // 2] += b" /* planted */"
                rb["c"][1][name] = b"\n".join(lines)
                planted.append(p.name)
            counts, diffs = compare(p, ra, rb, stamp_a, stamp_b, refusals)
        except Exception as e:
            counts, diffs = {}, ["%s: %s: %s" % (p.name, type(e).__name__, str(e)[-800:])]
        finally:
            slots.put(slot)
        print("%-44s %s" % (p.name, "ok" if not diffs else "DIFF"), flush=True)
        return p, counts, diffs

    alone = [p for p in programs if p.name == "compile-self"]     # it may take 9 GB: by itself
    with concurrent.futures.ThreadPoolExecutor(a.jobs) as pool:
        results = list(pool.map(run, [p for p in programs if p not in alone]))
    results += [run(p) for p in alone]

    total, all_diffs = {}, []
    for group in ("bench", "jsid", "targets"):
        mine = [(c, d) for p, c, d in results if p.group == group]
        sums = {}
        for counts, diffs in mine:
            all_diffs += diffs
            for k, v in counts.items():
                sums[k] = sums.get(k, 0) + v
                total[k] = total.get(k, 0) + v
        print("%s: %d programs; %s" % (group, len(mine), ", ".join("%s %d" % kv for kv in sorted(sums.items()) if kv[0] != "bytes")))
    for d in all_diffs:
        print("DIFFERENCE " + d)
    for (mode, why), names in sorted(refusals.items()):
        print("refused by both, %s, %s: %s" % (mode, why, " ".join(sorted(names))))
    if a.plant:
        print("planted in %s" % (planted[0] if planted else "NOTHING: no C file"))
    print("samecode: %d programs, %d bytes compared, %d differences; %s"
          % (len(results), total.get("bytes", 0), len(all_diffs), ", ".join("%s %d" % kv for kv in sorted(total.items()) if kv[0] != "bytes")))
    return 1 if all_diffs or (a.plant and not planted) or not results else 0


if __name__ == "__main__":
    sys.exit(main())
