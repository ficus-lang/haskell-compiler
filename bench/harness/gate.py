#!/usr/bin/env python3
"""gate.py -- the gate steps `bench` and `benchtime` of firmiana-tests/gates.sh (BENCH-T).

  gate.py bench --elm B --work DIR
      every Firmiana program of gourdon.json, bench/clbg/cases.json and bench/morphic/cases.json is built and
      run dry (run.py --dry) at a small size against a committed expected output, once per mode (and per
      thread count). Needs nothing under the workspace's bench/ref.
  gate.py benchtime --elm B --work DIR --results DIR [--logs GATE_LOGS] [--script GATES_SH] [--dry] [--rows a,b]
      time one set of benchtime.txt: build every program of the set, wait until the machine is quiet
      (quiet.sh, whose lines are printed), run.py, results in DIR/<job>/ (the job: the last part of
      GATE_LOGS). The set is that of --set, else of the job name benchtime-<set> (nq/submit.sh passes a
      step nothing else). Rows named ann-* (the set [js]) and compile-* ([compile]) are made by jsset.py and
      compileset.py, a whole group or one case of it (pick.py); --rows takes only those rows of the set (dry-set5.sh); `layouts=K` times a Firmiana or clbg C row over K code layouts (layouts.py). A machine that does not get quiet prints SKIPPED-noisy and exits 0.
      Needs bench/ref (C references, Morphic, Koka). Refuses to time inside a run with other gate steps.
"""
import argparse, datetime, importlib.util, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
BENCH = os.path.dirname(HERE)
REPO = os.path.dirname(BENCH)
WORK = os.path.dirname(REPO)
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import fmnflags
import layouts
import pick
import rowfail
import variant

sys.path.insert(0, os.path.join(BENCH, "morphic"))
import roc     # where the programs of a Morphic case and of json-comb live, and which case a row belongs to

# rows that a script of their own builds: name prefix -> (script, seconds)
MADE = {"ann-": ("jsset.py", 3600), "compile-": ("compileset.py", 7200)}
CASE_FILES = {"gourdon": os.path.join(HERE, "gourdon.json"),
              "clbg": os.path.join(BENCH, "clbg", "cases.json"),
              "morphic": os.path.join(BENCH, "morphic", "cases.json")}
TIME_ONLY = {"tasks": os.path.join(BENCH, "tasks", "cases.json")}     # BENCH-MT: timed (benchtime), no gate size
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "firmiana-tests", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout"]
# countsplit and countprimes at gate size, by mode option: (argument, output)
GOURDON_SMALL = {None: ("1000000000", "50847534\n"), "-s": ("100000000", "5761455\n"), "-n": ("1000000", "15485863\n")}


class Broken(Exception):
    pass


def module(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    m = importlib.util.module_from_spec(spec)
    sys.dont_write_bytecode = True
    spec.loader.exec_module(m)
    return m


def capped(cmd, limit, cwd=None):
    p = subprocess.run(CAP + [str(limit)] + cmd, cwd=cwd, capture_output=True, text=True, errors="replace")
    if p.returncode:
        raise Broken("%s: exit %d: %s" % (" ".join(cmd[:4]), p.returncode, (p.stdout + p.stderr).strip()[-1500:]))


def all_cases():
    out = []
    for suite, path in CASE_FILES.items():
        with open(path) as f:
            out += [(suite, c) for c in json.load(f)]
    return out


def is_firmiana(suite, case):
    if "lang" in case:
        return case["lang"] == "firmiana"
    if suite == "gourdon":
        return case["cmd"][0].startswith("{dir}/")
    return case["name"].endswith("-firmiana")


def program_of(case):
    return case["cmd"][0].replace("{dir}/", "")


def timed_cases():
    """all_cases() and the cases that are only timed (tasks/cases.json)"""
    out = all_cases()
    for suite, path in TIME_ONLY.items():
        with open(path) as f:
            out += [(suite, c) for c in json.load(f)]
    return out


def build_task(prog, elm, out):
    """a tasks program (BENCH-MT): the Firmiana one NAME and the Haskell one NAME-hs, by tasks/build.py"""
    name = prog[:-len("-hs")] if prog.endswith("-hs") else prog
    capped([sys.executable, "-B", os.path.join(BENCH, "tasks", "build.py"), "--dir", out, "--compiler", elm, "--only", name] +
           (["--haskell-only"] if prog.endswith("-hs") else ["--firmiana-only"]), 3600)


def build(suite, prog, elm, out):
    """the executable out/prog"""
    exe = os.path.join(out, prog)
    if os.path.exists(exe):
        return
    if suite == "gourdon":
        where, src = {"countprimes": ("gourdon", "CountPrimes"), "countsplit": ("gourdon", "CountSplit"),
                      "countplan": ("gourdon", "CountPlan"),
                      "pagesieve": ("pagesieve", "PageSieve")}.get(prog, (None, None))
        if src is None:
            raise Broken("no source for the Gourdon program %s (gate.py)" % prog)
        capped([elm, "make", "src/%s.fmn" % src, "--output=%s.c" % exe], 900, os.path.join(BENCH, where))
        capped(["gcc"] + fmnflags.optimized("gcc") + [exe + ".c", "-o", exe, "-lm", "-lpthread"], 900)
    else:
        name = prog if suite == "clbg" else prog[:-len("-firmiana")]
        where = roc.firmiana_dir(name) if suite == "morphic" else os.path.join(BENCH, suite, name)
        capped([elm, "make", "src/Main.fmn", "--optimize", "--output=" + exe], 900, where)


def made_cases(names, elm, out, failed):
    """{row name of benchtime.txt: [cases]} of the rows that jsset.py and compileset.py build; the rows that a script
    left out are added to `failed` (rowfail.py). A name is a group or one case of it (pick.py)."""
    res = {}
    for prefix, (script, limit) in MADE.items():
        wanted = [n for n in names if n.startswith(prefix)]
        if not wanted:
            continue
        work = os.path.join(out, script[:-3])
        capped([sys.executable, "-B", os.path.join(HERE, script), "--dir", work, "--compiler", elm, "--only",
                ",".join(dict.fromkeys(pick.group(n) for n in wanted))], limit)
        with open(os.path.join(work, "cases.json")) as f:
            lines, bad = pick.lines(wanted, json.load(f), rowfail.read(work))
        res.update(lines)
        failed += bad
    return res


def c_file(suite, prog, out):
    """the C that build() (morphic: morphic/build.py) had `fmn make` write for out/prog"""
    if suite == "gourdon":
        return os.path.join(out, prog + ".c")
    if suite not in ("clbg", "morphic"):
        raise Broken("%s: no layouts for the suite %s" % (prog, suite))
    name = prog if suite == "clbg" else prog[:-len("-firmiana")]
    where = roc.firmiana_dir(name) if suite == "morphic" else os.path.join(BENCH, suite, name)
    return os.path.join(where, "elm-stuff", "firmiana-native", prog + ".c")


def layout_exes(suite, case, k, out):
    """the k binaries of a Firmiana case, or of a C reference of clbg"""
    prog = os.path.basename(case["cmd"][0])
    # suite and language: the C reference and our program are both called binary-trees (BENCH-SET5 timed ours for C)
    lang = "firmiana" if is_firmiana(suite, case) else case.get("lang")
    stem = os.path.join(out, "layouts-%s-%s-%s" % (suite, lang, prog))
    if os.path.exists("%s.%d" % (stem, k - 1)):
        return ["%s.%d" % (stem, i) for i in range(k)]
    run = lambda cmd: capped(cmd, 900)
    try:
        if case["cmd"][0].startswith("{dir}/") and is_firmiana(suite, case):
            return layouts.firmiana_layouts(c_file(suite, prog, out), prog, k, stem, run)
        if case["cmd"][0].startswith("{ref}/clbg/build/") and case.get("lang") == "c":
            return layouts.c_ref_layouts(os.path.join(WORK, "bench", "ref", "clbg"), prog, k, stem, run)
    except (ValueError, subprocess.CalledProcessError) as e:
        raise Broken("layouts of %s: %s" % (case["name"], e))
    raise Broken("%s: layouts are for Firmiana programs and the clbg C references" % case["name"])


def small_case(suite, case, out):
    """(key, case at gate size): equal keys are the same run"""
    prog = program_of(case)
    c = {k: case[k] for k in ("lang", "threads", "metric", "label") if k in case}
    c["name"] = case["name"]
    if suite == "gourdon" and prog == "pagesieve":     # LIMIT PAGEBYTES THREADS
        arg, c["expect"] = GOURDON_SMALL["-s"]
        c["cmd"] = ["{dir}/" + prog, arg] + case["cmd"][2:]
        return (suite, prog), c
    if suite == "gourdon":
        mode = next((w for w in case["cmd"][1:] if w.startswith("-")), None)
        if mode not in GOURDON_SMALL:
            raise Broken("%s: no gate size for mode %s (gate.py)" % (case["name"], mode))
        arg, c["expect"] = GOURDON_SMALL[mode]
        c["cmd"] = ["{dir}/" + prog] + ([mode] if mode else []) + [arg]
        return (suite, prog, mode), c
    if suite == "clbg":
        check = module(os.path.join(BENCH, "clbg", "check.py"), "clbg_check")
        arg, stdin, _ = check.CASES[prog][0]
        c["cmd"] = ["{dir}/" + prog] + ([arg] if arg else [])
        c["expect_file"] = os.path.join(BENCH, "clbg", prog.replace("-gmp", ""), "small.txt")
        if stdin:       # the game's small inputs are the output of fasta 1000
            c["stdin"] = os.path.join(BENCH, "clbg", "fasta", "small.txt")
        return (suite, prog), c
    name = prog[:-len("-firmiana")]
    c["cmd"] = ["{dir}/" + prog]
    fixture = os.path.join(HERE, "gate", name)
    if os.path.exists(fixture + ".stdin"):     # a short input of our own: the paper's is in bench/ref
        c["stdin"], c["expect_file"] = fixture + ".stdin", fixture + ".txt"
    else:
        morphic = module(os.path.join(BENCH, "morphic", "build.py"), "morphic_build")
        if name not in morphic.CASES or morphic.CASES[name][1] is None:
            raise Broken("%s: no input for the gate (add gate/%s.stdin and .txt)" % (case["name"], name))
        c["stdin"] = os.path.join(out, name + ".stdin")
        with open(c["stdin"], "w", newline="") as f:     # one repetition: the output is that of the last
            f.write("1\n" + morphic.CASES[name][1])
        c["expect_file"] = os.path.join(BENCH, "morphic", name, "expected.txt")
    return (suite, prog), c


def harness(cases, out, extra, limit):
    """run.py on `cases` under the memory cap: (exit status, stdout)"""
    path = os.path.join(out, "cases.json")
    with open(path, "w") as f:
        json.dump(cases, f, indent=1)
    p = subprocess.run(CAP + [str(limit), sys.executable, "-B", os.path.join(HERE, "run.py"), "--cases", path,
                              "--dir", out] + extra, capture_output=True, text=True, errors="replace")
    return p.returncode, p.stdout + p.stderr


def bench(a, out):
    cases, seen, broken = [], set(), []
    for suite, case in all_cases():
        if not is_firmiana(suite, case):
            continue
        try:
            key, c = small_case(suite, case, out)
            if key in seen:
                continue
            seen.add(key)
            build(suite, program_of(case), a.elm, out)
            cases.append(c)
        except Broken as e:
            broken.append("%s: %s" % (case["name"], e))
    rc, text = harness(cases, out, ["--dry", "--firmiana", a.elm, "--md", os.path.join(out, "r.md")], 1800)
    for line in text.splitlines():
        if line.startswith("FAIL"):
            print(line)
    for b in broken:
        print("FAIL " + b)
    m = re.search(r"^bench: (\d+) programs, (\d+) failed", text, re.M)
    if not m:
        print("FAIL run.py exit %d: %s" % (rc, text.strip()[-1500:]))
        return 1
    ran, failed = int(m.group(1)), int(m.group(2))
    print("bench: %d ok, %d failed" % (ran - failed, failed + len(broken)))
    return 1 if failed or broken else 0


def selection(wanted):
    """the lines of one set of benchtime.txt: [(case name, thread count or "", {"runs": .., "timeout": ..})]"""
    sets, current = {}, None
    with open(os.path.join(HERE, "benchtime.txt")) as f:
        for line in f:
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            if line.startswith("["):
                current = sets.setdefault(line.strip("[]"), [])
                continue
            word, *opts = line.split()
            name, _, n = word.partition("@")
            current.append((name, n, {k: int(v) for k, v in (o.split("=") for o in opts)}))
    if wanted not in sets:
        raise Broken("benchtime.txt has no set %r (sets: %s); name the job benchtime-<set>" % (wanted, " ".join(sets)))
    return sets[wanted]


def wait_quiet(logs):
    """quiet.sh, its lines into our output as they come"""
    cmd = ["sh", os.path.join(HERE, "quiet.sh")] + (["--logs", logs] if logs else [])
    with subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) as p:
        last = ""
        for line in p.stdout:
            print(line, end="", flush=True)
            last = line.strip()
    return p.returncode, last


def only(rows, wanted):
    """the lines of a set whose name, with or without @threads, is in the comma list `wanted`"""
    if not wanted:
        return rows
    names = set(wanted.split(","))
    res = [r for r in rows if r[0] in names or "%s@%s" % (r[0], r[1]) in names]
    unknown = names - {r[0] for r in res} - {"%s@%s" % (r[0], r[1]) for r in res}
    if unknown:
        raise Broken("--rows: not in the set: %s" % ", ".join(sorted(unknown)))
    return res


def benchtime(a, out):
    if a.script:
        with open(a.script) as f:
            others = [s for s in re.findall(r"^step ([a-z0-9-]+)", f.read(), re.M) if s not in ("benchtime", "summary")]
        if others:
            print("benchtime: not run (a timing step is submitted as its own job)")
            return 0
    by_name = {c["name"]: (suite, c) for suite, c in timed_cases()}
    job = os.path.basename(a.logs.rstrip("/")) if a.logs else ""
    wanted = a.set or (job[len("benchtime-"):] if job.startswith("benchtime-") else "")
    cases, morphic = [], []
    rows = only(selection(wanted), getattr(a, "rows", None))
    unbuilt = []
    made = made_cases([name for name, _, _ in rows], a.elm, out, unbuilt)
    for row, what in unbuilt:
        print("FAIL %s: %s" % (row, what))
    for name, n, opts in rows:
        if name in made:     # the file's runs and timeout hold, else the generator's
            cases += [dict(c, **opts) for c in made[name]]
            continue
        if name in variant.ROWS:
            cases.append(variant.case(name, by_name, opts, a.elm, out, BENCH, lambda c, d: capped(c, 900, d)))
            morphic.append(variant.ROWS[name][0][len("morphic-"):-len("-firmiana")])     # its input and expected output
            continue
        if name not in by_name:
            raise Broken("benchtime.txt: no case %s" % name)
        suite, case = by_name[name]
        case = dict(case, **opts)
        if n:
            case["threads"] = [int(n)]
        if suite == "morphic":
            case["metric"] = "kernel"
            morphic.append(roc.program_of_row(name))
        elif suite == "tasks":
            build_task(program_of(case), a.elm, out)
        elif case["cmd"][0].startswith("{dir}/"):
            build(suite, program_of(case), a.elm, out)
        cases.append(case)
    if morphic:     # inputs, the Firmiana and Koka programs, one checked run of each
        capped([sys.executable, "-B", os.path.join(BENCH, "morphic", "build.py"), "--dir", out, "--only",
                ",".join(dict.fromkeys(morphic)), "--compiler", a.elm, "--ref", os.path.join(WORK, "bench", "ref")], 3600)
    for case in cases:
        if "layouts" in case and "exes" not in case:
            case["exes"] = layout_exes(by_name[case["name"]][0], case, case["layouts"], out)
    print("benchtime: set %s, %d cases, all programs built" % (wanted, len(cases)), flush=True)
    if not a.dry:
        rc, last = wait_quiet(a.logs)
        if rc:
            print("benchtime: SKIPPED-noisy (%s)" % last)
            return 0
    dest = os.path.join(a.results, job or "manual-" + datetime.datetime.now().strftime("%Y%m%d-%H%M%S"))
    os.makedirs(dest, exist_ok=True)
    rc, text = harness(cases, out, ["--firmiana", a.elm, "--no-load-check", "--warmup", "--json", os.path.join(dest, "benchtime.json"),
                                    "--md", os.path.join(dest, "benchtime.md")] + (["--dry"] if a.dry else []), 10800)
    for line in text.splitlines():
        if line.startswith(("FAIL", "warm-up:")):
            print(line)
    m = re.search(r"^bench: (\d+) programs, (\d+) failed", text, re.M)
    if not m:
        print("FAIL run.py exit %d: %s" % (rc, text.strip()[-1500:]))
        return 1
    ran, failed = int(m.group(1)), int(m.group(2))
    with open(os.path.join(dest, "benchtime.json")) as f:
        noisy = sum(r["status"] == "noisy" for r in json.load(f)["programs"])
    rowfail.add_to(os.path.join(dest, "benchtime.json"), unbuilt)
    print("benchtime: %d ok, %d failed, %d noisy%s, results in %s" %
          (ran - failed - noisy, failed + len(unbuilt), noisy, " (dry)" if a.dry else "", dest))
    return 1 if failed or unbuilt else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=["bench", "benchtime"])
    ap.add_argument("--elm", required=True)
    ap.add_argument("--work", required=True, help="scratch directory; a temporary one is made in it and removed")
    ap.add_argument("--results", default=os.path.join(WORK, "bench", "results"))
    ap.add_argument("--logs")
    ap.add_argument("--script")
    ap.add_argument("--set")
    ap.add_argument("--rows")
    ap.add_argument("--dry", action="store_true")
    a = ap.parse_args()
    a.elm = os.path.abspath(a.elm)
    os.makedirs(a.work, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=os.path.abspath(a.work)) as out:
        try:
            return (bench if a.what == "bench" else benchtime)(a, out)
        except (Broken, OSError, ValueError) as e:
            print("FAIL %s" % e)
            return 1


if __name__ == "__main__":
    sys.exit(main())
