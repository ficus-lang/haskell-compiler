#!/usr/bin/env python3
"""jsfeat.py -- ANN-jsfeat (docs/notes/ANN-jsfeat.md): the Iter and Vector test programs of firmiana-tests/ give the same stdout, byte for
byte, built to JavaScript (node) and to C (--rc, gcc -O2).

Programs: those of the other steps' directories that use Iter, Step or Vector and run on their own. Outgoing ports are printed by the node driver. Not here: reject cases,
`extern` (ffi/: C only by design), programs that need a port driver (jsvec-ports, effects3c, e3cr, wasmports: step jsvec-ports covers
Vector ports on JavaScript), generated programs (jsc2-* and vfuzz-*: step jsc compares those), benchmarks of bigint/.

JavaScript is built with --optimize, in dev mode when --optimize is refused (Debug).
Statuses: SAME; DIFF (stdout or exit status differ); JS-REFUSED (no JavaScript build); C-REFUSED (no C build: a broken test).
A program listed in KNOWN must still have that status (and differ only in its KNOWN_LINES): "ok" counts SAME and the KNOWN ones. Exit status 1 otherwise.

  python3 firmiana-tests/jsfeat.py --elm BIN [-j 4] [--only ID,...] [--time [--runs 3]] [--keep]
--time: after the comparison, one program at a time, best of --runs wall clock for the C binary and for node (an empty node
process's time subtracted), and the ratio JS / C; report only.
"""
import argparse, concurrent.futures as cf, glob, json, os, re, shutil, statistics, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "attach"))
sys.path.insert(0, HERE)
import attach, mkhome, workerhome                                        # noqa: E402

RT = os.path.join(attach.ROOT, "targets", "c")
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0"]
RTS = ["+RTS", "-M6g", "-RTS"]

# id -> (expected status, cause)
INT53 = "Int / Int64 is a JavaScript number: ranges at the 64 bit limits are rounded above 2^53 and stop early"
DERIVE = "JavaScript refuses `derive` lines (derived attached functions not implemented there)"
# the only lines that may differ in the INT53 programs (by their start); any other difference is DIFF-OTHER, a failure
KNOWN_LINES = {"iter/Numeric": (b"Int64 at maxValue:", b"Int64 by 2 to maxValue:", b"Int64 down to minValue:"),
               "iterfuse/RangeEdges": (b"Int top:", b"Int bottom:", b"Int whole take 3:", b"Int above maxInt take 2:"),
               "iterfuse/StepEdges": (b"Int end ",),
               "rangeguard/G1Edges": (b"most:", b"least:", b"find:"), "rangeguard/G3BigSteps": (b"up:", b"down:", b"least:", b"far:", b"near:", b"tooFar:", b"minus:"),
               "rangeguard/G7Sized": (b"Int64:",)}
KNOWN = {
    "iter/Numeric": ("DIFF", INT53),
    "iterfuse/RangeEdges": ("DIFF", INT53),
    "iterfuse/StepEdges": ("DIFF", INT53),
    "rangeguard/G1Edges": ("DIFF", INT53),
    "rangeguard/G3BigSteps": ("DIFF", INT53),
    "rangeguard/G7Sized": ("DIFF", INT53),
    "iter/Selectors": ("JS-REFUSED", "`where` lines over `toIter`/`fromIter`: JavaScript does not attach these members yet"),
    "a4br/cases/own-stress": ("JS-REFUSED", DERIVE),
    "a4br/cases/ops-paths": ("JS-REFUSED", DERIVE),
    "attach/a4b-containers": ("JS-REFUSED", DERIVE),
    "attach/a4b-hash": ("JS-REFUSED", DERIVE),
    "attach/a4b-sort": ("JS-REFUSED", DERIVE),
    "attach/a4c-unshowable": ("JS-REFUSED", DERIVE),
    "attach/sized-misc": ("JS-REFUSED", "a `comparable` variable used at Int8: needs slice JS-e (Elm's kernels on JavaScript)"),
}

ATTACH_CASES = """a3b-eq-vector a4b-containers a4b-hash a4b-sort a4c-f4-own-vector-fn a4c-unshowable g30-ops-float32 g30-ops-int16
g30-ops-int32 g30-ops-int8 g30-ops-word16 g30-ops-word32 g30-ops-word8 package-exposed-vector-sort package-imports-vector
package-own-vector package-own-vector-mixed package-own-vector-sort package-vector-only sized-misc vector-js-kinds
vector-js-ops""".split()

# single source files: directory, glob
FILES = [("iter/src", "*"), ("iterfuse/src", "*"), ("iterhoist/cases", "*"), ("hoist1/cases", "*"), ("rangeguard/cases", "*"), ("jsvec-bench", "*")]
# directories that are projects (with elm.json)
PROJECTS = """iter/shadow/noimport iter/shadow/vector programs/29-vectors sort vec vecdiff vecorder vecself
k4 recabi lazy1 modrule/core modrule/local_fmn modrule/pkg prelude1/aliasimp prelude1/bare elmmode/vectorfmn""".split()
# projects with several programs (the others have Main, or one named below)
MAINS = {"k4": ["K4Vector"], "recabi": ["RecVector"], "vec": ["Vec"], "vecdiff": ["VecDiff"], "vecorder": ["VecOrder"],
         "vecself": ["VecSelf"], "lazy1": ["Bridge", "Holders", "Values"]}
# directories whose cases are a Main.fmn each (default elm.json)
CASE_DIRS = ["guide/v-*", "a4br/cases/own-*", "a4br/cases/ops-paths"]


# not tests of the core Vector as they stand: a4br/cases/own-vector is a review case that the C generator refuses by design
# (a4br/README.md); programs/30-vecheap (in no gate step) is stale: its `add` member no longer type checks
EXCLUDED = ["a4br/cases/own-vector"]


def programs():
    """(id, kind, path, main file relative to the project, deps)"""
    out = []
    for d, pat in FILES:
        for f in sorted(glob.glob(os.path.join(HERE, d, pat + ".fmn"))):
            out.append(("%s/%s" % (d.split("/")[0], os.path.basename(f)[:-4]), "file", f, None, []))
    for d in PROJECTS:
        for m in MAINS.get(d, ["Main"]):
            ext = ".fmn" if os.path.exists(os.path.join(HERE, d, "src", m + ".fmn")) else ".elm"
            out.append((d + ("/" + m if d in MAINS else ""), "project", os.path.join(HERE, d), "src/" + m + ext, []))
    for pat in CASE_DIRS:
        for d in sorted(glob.glob(os.path.join(HERE, pat))):
            if os.path.relpath(d, HERE) in EXCLUDED: continue
            out.append((os.path.relpath(d, HERE), "case", d, "src/Main.fmn", []))
    for c in ATTACH_CASES:
        d = os.path.join(attach.CASES, c)
        meta = json.load(open(os.path.join(d, "case.json"))) if os.path.exists(os.path.join(d, "case.json")) else {}
        out.append(("attach/" + c, "case", d, "src/" + attach.main_file(d, meta), meta.get("deps", [])))
    return out


def setup(work, prog):
    """a fresh project; returns (directory, main file)"""
    ident, kind, path, main, deps = prog
    d = os.path.join(work, re.sub(r"[^A-Za-z0-9]", "_", ident))
    if kind == "project":
        shutil.copytree(path, d, ignore=shutil.ignore_patterns("elm-stuff"))
        if not os.path.exists(os.path.join(d, "elm.json")):
            json.dump(attach.elm_json(deps), open(os.path.join(d, "elm.json"), "w"))
        return d, main
    if kind == "case":
        shutil.copytree(path, os.path.join(d, "src"), ignore=shutil.ignore_patterns("elm-stuff"))
    else:
        os.makedirs(os.path.join(d, "src"))
        m = re.search(r"^(?:port )?module +(\w+)", open(path).read(), re.M)
        main = "src/%s.fmn" % m.group(1)
        shutil.copy(path, os.path.join(d, main))
    json.dump(attach.elm_json(deps), open(os.path.join(d, "elm.json"), "w"))
    return d, main


def run(cmd, cwd, env=None, timeout=600):
    p = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, timeout=timeout)
    return p.returncode, p.stdout, p.stderr


def brief(out, err):
    text = (out + err).decode("utf-8", "replace")
    m = attach.TITLE_RE.search(text)
    if m:
        lines = [x.strip() for x in text[m.start():].splitlines() if x.strip()]
        return " / ".join(lines[:4])[:400]
    return text.strip()[-400:].replace("\n", " ")


def compare(prog, elm, home, work):
    """(status, detail, (directory, C command, node command, js mode))"""
    d, main = setup(work, prog)
    env = dict(os.environ, ELM_HOME=home, FIRMIANA_HOME=home)
    rc, o, e = run([elm, "make", main, "--output=out.c", "--rc"] + RTS, d, env)
    if rc: return "C-REFUSED", brief(o, e), None
    rc, o, e = run(["gcc", "-std=c99", "-O2", "-ffp-contract=off", "-w", "-I", RT, "out.c", "-o", "out", "-lm"], d)
    if rc: return "C-REFUSED", "gcc: " + brief(o, e), None
    mode = "optimize"
    rc, o, e = run([elm, "make", main, "--optimize", "--output=out.js"] + RTS, d, env)
    if rc:
        mode = "dev"
        rc, o, e = run([elm, "make", main, "--output=out.js"] + RTS, d, env)
    if rc: return "JS-REFUSED", brief(o, e), None
    text = open(os.path.join(d, main), encoding="utf-8").read()
    if re.search(r"^main : Cli\.Program", text, re.M):
        node = ["node", "out.js"]
    else:
        name = re.search(r"^(?:port |effect )?module +([\w.]+)", text, re.M).group(1)
        # outgoing ports print as the C binary prints them: `name: <JSON>` (a Vector arrives as a typed array: shown as an array)
        node = ["node", "-e", "var app = require('./out.js').Elm.%s.init(); Object.keys(app.ports || {}).forEach(function (k) {"
                " if (app.ports[k].subscribe) app.ports[k].subscribe(function (v) { console.log(k + ': ' + JSON.stringify(v, function (_, x) { return ArrayBuffer.isView(x) ? Array.from(x) : x })) }) })" % name]
    crc, cout, cerr = run(CAP + ["./out"], d)
    jrc, jout, jerr = run(CAP + node, d)
    if cout == jout and (crc == 0) == (jrc == 0):
        if not cout: return "DIFF", "both print nothing (exit C %d, JS %d)" % (crc, jrc), None
        return "SAME", "", (d, ["./out"], node, mode)
    cl, jl = cout.split(b"\n"), jout.split(b"\n")
    skip = KNOWN_LINES.get(prog[0])
    status = "DIFF"
    if skip and (len(cl) != len(jl) or (crc == 0) != (jrc == 0) or any(a != b and not a.startswith(skip) for a, b in zip(cl, jl))):
        status = "DIFF-OTHER"
    k = next((i for i, (a, b) in enumerate(zip(cl, jl)) if a != b), min(len(cl), len(jl)))
    return status, "exit C %d JS %d; line %d: C %r, JS %r %s" % (
        crc, jrc, k + 1, cl[k][:120] if k < len(cl) else None, jl[k][:120] if k < len(jl) else None,
        jerr.decode("utf-8", "replace").strip()[-200:]), None


def best(cmd, cwd, runs):
    ts = []
    for _ in range(runs):
        t = time.perf_counter()
        subprocess.run(cmd, cwd=cwd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=600)
        ts.append(time.perf_counter() - t)
    return min(ts)


def timings(built, runs, work):
    startup = best(["node", "-e", ""], work, 7)
    empty = os.path.join(work, "empty.c")
    open(empty, "w").write("int main(void) { return 0; }\n")
    subprocess.run(["gcc", "-O2", empty, "-o", "empty"], cwd=work, check=True)
    cstart = best(["./empty"], work, 7)
    print("startup subtracted: node %.1f ms, C %.1f ms" % (startup * 1000, cstart * 1000))
    rows = []
    for ident, (d, c, node, mode) in built:
        tc = max(best(c, d, runs) - cstart, 0.0)
        tj = max(best(node, d, runs) - startup, 0.0)
        rows.append((ident, mode, tc * 1000, tj * 1000))
    # a ratio means something only where the C run is long enough to measure
    for ident, mode, c, j in rows:
        print("TIME %-36s %-8s C %8.1f ms  JS %8.1f ms  ratio %s" % (ident, mode, c, j, "%.1fx" % (j / c) if c >= 10 else "-"))
    for limit in (10, 100):
        rs = [j / c for _, _, c, j in rows if c >= limit]
        if rs:
            print("median JS/C ratio, %d programs with C >= %d ms: %.1fx (range %.1fx .. %.1fx)"
                  % (len(rs), limit, statistics.median(rs), min(rs), max(rs)))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("-j", type=int, default=4); ap.add_argument("--only")
    ap.add_argument("--time", action="store_true"); ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    progs = programs()
    if a.only: progs = [p for p in progs if p[0] in a.only.split(",")]
    work = tempfile.mkdtemp(prefix="jsfeat-")
    home = os.path.join(work, "home")
    mkhome.make(home)
    wh = workerhome.Homes(home)

    def one(p):
        try:
            return compare(p, elm, wh.get(), work)
        except subprocess.TimeoutExpired as x:
            return "DIFF", "timeout: %s" % x.cmd, None

    counts, ok, bad, built = {}, 0, 0, []
    with cf.ThreadPoolExecutor(min(a.j, 4)) as ex:
        for p, (status, detail, b) in zip(progs, ex.map(one, progs)):
            ident = p[0]
            counts[status] = counts.get(status, 0) + 1
            want = KNOWN.get(ident, ("SAME", ""))
            if status == want[0]:
                ok += 1
                if status != "SAME": print("known %s %s: %s" % (status, ident, want[1]))
            else:
                bad += 1
                print("FAIL %s %s (expected %s): %s" % (status, ident, want[0], detail))
            if b: built.append((ident, b))
            sys.stdout.flush()
    if a.time: timings(built, a.runs, work)
    if a.keep: print("kept: " + work)
    else: shutil.rmtree(work, ignore_errors=True)
    print("jsfeat: %d programs: %d same, %d known-diff, %d known-refused, %d broken-C" % (
        len(progs), counts.get("SAME", 0), counts.get("DIFF", 0), counts.get("JS-REFUSED", 0), counts.get("C-REFUSED", 0)))
    print("jsfeat: %d ok, %d failures" % (ok, bad))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
