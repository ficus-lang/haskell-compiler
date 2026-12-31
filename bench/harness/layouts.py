#!/usr/bin/env python3
"""layouts.py -- a row timed over K code layouts (`layouts=K` of benchtime.txt; BENCH-PREP, the idea of bench/layouts).

Two builds of one program differ by several percent from code placement alone. So the program's C is compiled to assembly
and linked K times: layout 0 as compiled, layouts 1.. with 0 to 63 random bytes after each function. The gaps depend only
on the program's name and the layout's number. run.py times the K binaries in turn, at least RUNS_MIN runs each, and reports
the median over the layouts of each layout's median time (wall, or kernel where the row's metric is kernel), and the spread of those medians.

Two sources: the Firmiana programs of the benchmark suites (the C of `fmn make`, its flags) and the C reference programs of
the Benchmarks Game (their line of bench/ref/clbg/build-ref.sh). Everything else has one binary, so one layout.
Tests: python3 -B bench/harness/test_layouts.py
"""
import math, os, random, re, shlex, statistics, subprocess, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fmnflags

RUNS_MIN = 3
FIRMIANA_FLAGS = fmnflags.optimized("gcc") + ["-w"]     # those of fmn make; clang takes the same
FIRMIANA_LIBS = ["-pthread", "-lm"]
START = re.compile(r"^(\t\.text\n)", re.M)
END = re.compile(r"^(\t\.size\t[\w.$]+, *\.(?:Lfunc_end\d+)?-[\w.$]+\n)", re.M)     # the end of a function, gcc and clang


def gaps(text, prog, k):
    """the assembly of layout k"""
    if not k:
        return text
    r = random.Random("%s %d" % (prog, k))

    def gap(m):
        n = r.randrange(64)
        return m[1] + ("\t.skip %d,0xcc\n" % n if n else "")

    return END.sub(gap, START.sub(gap, text, count=1))


def link_layouts(asm, prog, k, stem, link, run):
    """the k binaries STEM.0 .. from the assembly file `asm`; link(source, out) gives the command"""
    with open(asm) as f:
        text = f.read()
    if not END.search(text) or not START.search(text):
        raise ValueError("%s: no functions found in the assembly" % prog)
    out = []
    for i in range(k):
        path = "%s.%d.s" % (stem, i)
        with open(path, "w") as f:
            f.write(gaps(text, prog, i))
        out.append("%s.%d" % (stem, i))
        run(link(path, out[-1]))
        os.remove(path)
    os.remove(asm)
    return out


def firmiana_layouts(c_file, prog, k, stem, run, cc="gcc"):
    """the layouts of a Firmiana program from the C that `fmn make` wrote; `run(cmd)` runs a build command"""
    asm = stem + ".s"
    run([cc] + FIRMIANA_FLAGS + ["-S", c_file, "-o", asm])
    return link_layouts(asm, prog, k, stem, lambda s, o: [cc, s, "-o", o] + FIRMIANA_LIBS, run)


def ref_line(script, name):
    """(words before `-o build/NAME`, words after it) of the line of build-ref.sh that builds NAME, the shell's
    variables and $(...) still in them"""
    with open(script) as f:
        lines = f.read().split("\n")
    for line in lines:
        m = re.match(r"gcc (.*?) -o build/%s(?: (.*))?$" % re.escape(name), line)
        if m:
            return m[1], m[2] or ""
    raise ValueError("%s: no gcc line builds %s" % (script, name))


def c_ref_layouts(ref_clbg, name, k, stem, run):
    """the layouts of a C reference of the Benchmarks Game, with the flags of its line in build-ref.sh"""
    script = os.path.join(ref_clbg, "build-ref.sh")
    pre, post = ref_line(script, name)
    with open(script) as f:
        flags = re.search(r'^F="([^"]*)"', f.read(), re.M)[1]

    def words(text):     # expand $F and $(pkg-config ...) as build-ref.sh does
        out = subprocess.run(["sh", "-c", 'F="$1"; eval "printf \'%%s\\n\' %s"' % text, "sh", flags],
                             cwd=ref_clbg, capture_output=True, text=True, check=True).stdout
        return out.split()

    before, after = words(pre), words(post) if post else []
    sources = [w for w in before if w.endswith(".c")]
    if len(sources) != 1:
        raise ValueError("%s: %s has %d C sources" % (script, name, len(sources)))
    src = os.path.join(ref_clbg, sources[0])
    opts = [("-I" + os.path.join(ref_clbg, w[2:]) if w.startswith("-I") and not w[2:].startswith("/") else w)
            for w in before if w != sources[0]]
    asm = stem + ".s"
    run(["gcc"] + opts + ["-w", "-S", src, "-o", asm])
    return link_layouts(asm, name, k, stem, lambda s, o: ["gcc"] + opts + [s, "-o", o] + after, run)


def per_layout(runs, k):
    """runs of each of k layouts, out of `runs` for the row"""
    return max(RUNS_MIN, math.ceil(runs / k))


def plan(runs, k, dry):
    """the layout of every run, the layouts interleaved and rotated from round to round"""
    rounds = 1 if dry else per_layout(runs, k)
    return [(r + i) % k for r in range(rounds) for i in range(k)]


def summarize(samples, k):
    """(median_ms, min_ms, max_ms, spread_pct) over the layouts' medians of the clean runs' times ("ms"), None when a
    layout has no clean run"""
    medians = []
    for i in range(k):
        clean = [s["ms"] for s in samples if s["layout"] == i and not s["noisy"]]
        if not clean:
            return None
        medians.append(statistics.median(clean))
    med = statistics.median(medians)
    spread = round(100 * (max(medians) - min(medians)) / med, 1) if med else 0.0
    return round(med, 3), round(min(medians), 3), round(max(medians), 3), spread


NOTE = ("Rows marked (K layouts): the program's C linked K times with different code placement, the runs divided over the "
        "layouts (at least %d each); median, min, max and spread are of the K layouts' median times (not of single runs; "
        "the kernel time where the row's metric is kernel, as without layouts). Every other row is ONE binary, one "
        "layout: all Rust, Roc and Haskell rows, and the references built elsewhere. A difference against such a row that "
        "is below the spread is not settled." % RUNS_MIN)
