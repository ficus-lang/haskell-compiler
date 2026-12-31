#!/usr/bin/env python3
"""finalsets.py [--lines | --minutes] [--results DIR] -- the sets final-* of benchtime.txt (BENCH-PAGE4). The code freeze
times them and nothing else: every row of the sets SOURCES, and EXTRA_ROWS, exactly once, with the strongest settings any
set has for it (most layouts, then most runs); in final-compile a row shorter than 5 s has 10 runs. The other sets stay.

  --lines     the sections final-* as they are made from the other sets
  --minutes   rows and minutes of timing of each final set, and the sets of each night. The time of one run is the
              newest median under DIR (default: the workspace's bench/results), else the comment in benchtime.txt

Nothing is built. Tests: python3 -B bench/harness/test_finalsets.py"""
import argparse, glob, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
WORK = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import compileset
import corpusjs
import jsset
import layouts
import pick

LISTS = os.path.join(HERE, "benchtime.txt")
SOURCES = ["clbg", "morphic", "gate8", "primes", "primes-4e18-8", "primes-4e18-1", "scaling", "tasks", "primes-hs",
           "primes-hs-v2", "primes-rs", "primes-roc", "js", "compile", "roc"]
EXTRA_ROWS = ["count-1e17-plan-firmiana@1"]     # only in the set redo
LEFT_OUT = ["morphic-rbtree-noreusecall-firmiana"]     # a measurement of our own, not a row for readers
FINAL = ["final-clbg", "final-morphic", "final-primes", "final-primes-4e18", "final-js", "final-compile", "final-tasks"]
# the parts of the compile cases that are not corpus applications: (part, has a C step); compileset.py's prog_*
PARTS = {"test1": [("test1", True)], "dx0": [("dx0-hello", True), ("dx0-counter-html", False)], "self": [("self", True)]}
SHORT_MS, SHORT_RUNS = 5000, 10
# the compile rows of 5 s or more (medians of 30 and 31 December: 7.8 s to 231 s); all others are shorter
LONG_COMPILE = ["compile-test1-gcc"] + ["compile-self-" + x for x in (
    "haskell", "selfhost", "gcc", "gcc-onefile", "clang", "haskell-dev", "selfhost-dev", "dev")]
NIGHT_MIN = 300
# minutes a job takes besides its timing: the builds, the wait for a quiet machine (up to 30 min), the warm-up. An
# allowance above the two jobs of 31 December, which took 57 min (redo) and 24 min (roc) in all
BUILD_MIN = {"final-compile": 60}
BUILD_DEFAULT = 30
SET_CAP_MIN = 180     # gate.py ends run.py after 10800 s


# ---- reading ----------------------------------------------------------------------------------------------------------
def read(path=LISTS):
    """{set: [(word, {option: int}, comment)]} in the order of the file"""
    sets, cur = {}, None
    with open(path) as f:
        for line in f:
            code, _, comment = line.partition("#")
            code = code.strip()
            if not code:
                continue
            if code.startswith("["):
                cur = sets.setdefault(code.strip("[]"), [])
                continue
            word, *opts = code.split()
            cur.append((word, {k: int(v) for k, v in (o.split("=") for o in opts)}, comment.strip()))
    return sets


def js_rows():
    return ["ann-%s-%s" % (p[0], leg) for p in jsset.programs() for _, leg in jsset.LEGS]


def compile_rows():
    """the rows compileset.py makes, in its order, without building"""
    res = []
    for name, case in compileset.CASES.items():
        if case.get("corpus"):
            res += ["compile-%s-%s-%s" % (name, who, kind) for who in ("elm", "haskell", "selfhost")
                    for kind in ("clean", "touch")]
            continue
        fronts = []
        for m in compileset.MODES:
            if (m["firmiana"], m["env"]) not in fronts:
                fronts.append((m["firmiana"], m["env"]))
        for part, has_c in PARTS[name]:
            for n, front in enumerate(fronts):
                modes = [m for m in compileset.MODES if (m["firmiana"], m["env"]) == front]
                if not has_c and n:
                    continue
                tag = "" if n == 0 else "-" + modes[0]["name"]
                res += ["compile-%s-%s%s" % (part, who, tag) for who in ("haskell", "selfhost")]
                if has_c:
                    res += ["compile-%s-%s" % (part, v[0]) for m in modes for v in compileset.variants(case, m)]
    return res


def expand(word):
    """the rows of one line: a group of jsset.py or compileset.py gives all of its rows"""
    made = {"ann-": js_rows, "compile-": compile_rows}
    for prefix, rows in made.items():
        if word.startswith(prefix) and word == pick.group(word):
            return [r for r in rows() if pick.group(r) == word]
    return [word]


def settings(sets):
    """{row: (layouts, runs, timeout or None)}: the strongest of every set but the final ones"""
    best, limit = {}, {}
    for name, lines in sets.items():
        if name in FINAL:
            continue
        for word, opts, _ in lines:
            for row in expand(word):
                s = (opts.get("layouts", 1), opts.get("runs", 0))
                best[row] = max(best.get(row, s), s)
                if "timeout" in opts:
                    limit[row] = max(limit.get(row, 0), opts["timeout"])
    return {row: s + (limit.get(row),) for row, s in best.items()}


def wanted(sets):
    """the rows the final sets hold, in the order the source sets first name them"""
    rows = [r for s in SOURCES for word, _, _ in sets[s] for r in expand(word)] + EXTRA_ROWS
    return [r for r in dict.fromkeys(rows) if r not in LEFT_OUT]


# ---- the sets ---------------------------------------------------------------------------------------------------------
def final_of(row):
    for prefix, name in (("compile-", "final-compile"), ("ann-", "final-js"), ("tasks-", "final-tasks"),
                         ("morphic-", "final-morphic"), ("json-comb-", "final-morphic"), ("clbg-", "final-clbg"),
                         ("count-4e18-", "final-primes-4e18")):
        if row.startswith(prefix):
            return name
    if row.startswith(("gourdon-", "count-", "pagesieve-")):
        return "final-primes"
    raise ValueError("no final set for the row %s" % row)


def rank(order, v):
    return order.index(v) if v in order else len(order)


# the base of a ratio first, then Firmiana, then the others
CLBG_ORDER = ["rust-safe", "rust", "firmiana", "1px-firmiana", "gmp-firmiana", "c", "haskell"]
MORPHIC_ORDER = ["bi", "firmiana", "adapted-firmiana", "perceus", "koka", "roc", "adapted-roc", "roc-native",
                 "adapted-roc-native", "roc-nightly", "adapted-roc-nightly"]
PRIMES_ORDER = ["rust-safe", "rust-safe-nowait", "rust", "firmianahs", "firmiana", "plan-firmiana", "roc", "roc-native",
                "haskell-llvm-v2", "haskell-llvm", "haskell-ncg"]     # then primecount and primesieve


def clbg_key(row):
    base, _, n = row.partition("@")
    for v in ["1px-firmiana", "gmp-firmiana", "rust-safe", "firmiana", "rust", "haskell", "c"]:
        if base.endswith("-" + v):
            return base[:-len(v) - 1], int(n), rank(CLBG_ORDER, v)
    raise ValueError("clbg row %s" % row)


def morphic_key(row):
    """(program, variant rank); an adapted library and the lists version are of the same program"""
    base = row[len("morphic-"):] if row.startswith("morphic-") else row
    if base == "nql-firmiana":
        return "nqueens_functional", rank(MORPHIC_ORDER, "adapted-firmiana")
    for v in sorted(MORPHIC_ORDER, key=len, reverse=True):
        if base.endswith("-" + v):
            return base[:-len(v) - 1], rank(MORPHIC_ORDER, v)
    raise ValueError("morphic row %s" % row)


def primes_key(row):
    base, _, n = row.partition("@")
    if base.startswith("gourdon-"):
        return "", 0.0, 0, 0, base
    m = re.match(r"(count|pagesieve)-(\de\d+)-(.+)$", base)
    return m[1], float(m[2]), int(n), rank(PRIMES_ORDER, m[3]), m[3]


def compile_key(row):
    """program; for the two applications clean then touch, Elm first; else to C, then the C compilers, then dev"""
    group = pick.group(row)
    m = re.match(r"(.+)-(elm|haskell|selfhost)-(clean|touch)$", row)
    if m:
        return group, m[1], m[3], rank(["elm", "haskell", "selfhost"], m[2])
    part = re.sub(r"-(haskell|selfhost|gcc|clang|tcc|dev)(-dev|-onefile)?$", "", row)
    dev = row.endswith("-dev")
    return group, part, "%d" % dev, rank(["haskell", "selfhost", "gcc", "gcc-onefile", "clang", "tcc", "dev"],
                                          row[len(part) + 1:].replace("-dev", "") or "dev")


def ordered(name, rows):
    """rows to compare next to each other; a program stands where the sources first name it"""
    keys = {"final-clbg": clbg_key, "final-morphic": morphic_key, "final-primes": primes_key,
            "final-primes-4e18": lambda r: primes_key(r)[2:], "final-compile": compile_key}
    if name not in keys:
        return rows
    key = keys[name]
    if name in ("final-clbg", "final-morphic"):
        first = {p: i for i, p in enumerate(dict.fromkeys(key(r)[0] for r in rows))}
        return sorted(rows, key=lambda r: (first[key(r)[0]],) + key(r)[1:])
    if name == "final-compile":
        first = {p: i for i, p in enumerate(compileset.CASES)}
        return sorted(rows, key=lambda r: (first[key(r)[0][len("compile-"):]],) + key(r)[1:])
    return sorted(rows, key=key)


def chosen(sets):
    """{final set: [(row, layouts, runs, timeout)]}"""
    strong, rows = settings(sets), wanted(sets)
    res = {}
    for name in FINAL:
        out = []
        for row in ordered(name, [r for r in rows if final_of(r) == name]):
            k, runs, limit = strong[row]
            if name == "final-compile" and row not in LONG_COMPILE:
                runs = max(runs, SHORT_RUNS)
            out.append((row, k, runs, limit))
        res[name] = out
    return res


def lines(name, rows):
    """the lines of one section; the set js keeps one line for the four rows of a program"""
    if name == "final-js":
        rows = [(pick.group(r), k, runs, t) for r, k, runs, t in rows]
        rows = list(dict.fromkeys(rows))
    return ["%s runs=%d%s%s" % (row, runs, " layouts=%d" % k if k > 1 else "", " timeout=%d" % t if t else "")
            for row, k, runs, t in rows]


# ---- minutes ----------------------------------------------------------------------------------------------------------
def medians(results):
    """{row: ms of one run, whole process} from the newest result that has one"""
    res = {}
    for path in glob.glob(os.path.join(results, "*", "benchtime.json")):
        with open(path) as f:
            doc = json.load(f)
        if doc.get("dry"):
            continue
        when = doc["environment"]["date"]
        for p in doc["programs"]:
            ms = p.get("wall_median_ms") or p.get("median_ms")
            name = p["name"].replace("ficus", "firmiana")
            if ms and (name not in res or res[name][0] < when):
                res[name] = (when, ms)
    return {name: ms for name, (_, ms) in res.items()}


def commented(sets):
    """{row: ms} from the comments `# 1.4 s` of benchtime.txt, the first one of a row"""
    res = {}
    for name, rows in sets.items():
        for word, _, comment in rows:
            m = re.match(r"(\d+(?:\.\d+)?) s\b", comment)
            if m:
                res.setdefault(word, 1000 * float(m[1]))
    return res


def runs_of(k, runs):
    """timed runs of a row, as run.py plans them"""
    return len(layouts.plan(runs, k, False)) if k > 1 else runs


def minutes(rows, measured, written):
    """(minutes of timing, the rows timed by a comment, the rows with no time at all)"""
    total, by_comment, unknown = 0.0, [], []
    for row, k, runs, _ in rows:
        ms = measured.get(row)
        if ms is None:
            ms = written.get(row)
            (by_comment if ms is not None else unknown).append(row)
        total += runs_of(k, runs) * (ms or 0) / 60000
    return total, by_comment, unknown


def nights(times):
    """[[set]]: whole sets, at most NIGHT_MIN minutes of timing and allowances a night; the longest first"""
    res = []
    for name in sorted(times, key=lambda n: -times[n]):
        need = times[name] + BUILD_MIN.get(name, BUILD_DEFAULT)
        for night in res:
            if night[0] + need <= NIGHT_MIN:
                night[0] += need
                night[1].append(name)
                break
        else:
            res.append([need, [name]])
    return [(load, names) for load, names in res]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--lines", action="store_true")
    ap.add_argument("--minutes", action="store_true")
    ap.add_argument("--results", default=os.path.join(WORK, "bench", "results"))
    a = ap.parse_args()
    sets = read()
    final = chosen(sets)
    if a.lines:
        for name in FINAL:
            print("[%s]" % name)
            print("\n".join(lines(name, final[name])))
            print()
    if a.minutes:
        measured, written, times = medians(a.results), commented(sets), {}
        for name in FINAL:
            times[name], by_comment, unknown = minutes(final[name], measured, written)
            print("%-18s %3d rows  %6.1f min timing" % (name, len(final[name]), times[name]))
            for what, rows in (("time from a comment", by_comment), ("NO TIME", unknown)):
                if rows:
                    print("    %s: %s" % (what, ", ".join(rows)))
            if times[name] > SET_CAP_MIN * 0.9:
                print("    NEAR the cap of %d min of gate.py" % SET_CAP_MIN)
        print("all %d rows, %.1f min of timing" % (sum(map(len, final.values())), sum(times.values())))
        for i, (load, names) in enumerate(nights(times), 1):
            print("night %d: %s (%.0f min with allowances)" % (i, ", ".join(names), load))
    return 0


if __name__ == "__main__":
    sys.exit(main())
