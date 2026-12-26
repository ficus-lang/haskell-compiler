#!/usr/bin/env python3
"""goldens.py -- the gate step goldens (GATES-R4b): every expected output that has an Elm program is regenerated with Elm 0.19.3 and
compared with the committed file; no compiler under test is involved.

  goldens.py --ref ELM0193 --elm-home H [--only examples/lit,iter/Basic] [--keep DIR]

Cases: the programs of examples.py that run (firmiana-tests/expected/NAME.out) and the programs of iter, iterfuse, listfuse, recabi and
k4 (their own golden functions: the elm/NAME.elm twin where there is one). A program that imports Vector gets firmiana-tests/vecshim.
  firmiana-tests/elm-differs.txt   "case<TAB>line<TAB>Elm's line<TAB>the expected line<TAB>decision<TAB>Elm's type or -": each decided
                                difference. An unlisted difference fails, and so does a listed one that no longer differs.
  firmiana-tests/elm-cannot.txt    "case<TAB>reason<TAB>second source": programs Elm cannot run. A listed case that Elm runs fails.
A line number is the one of the expected file; "-" stands for a missing line.
"""
import argparse, importlib.util, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SUITES = ["iter", "iterfuse", "listfuse", "recabi", "k4"]
NODE = os.environ.get("NODE") or shutil.which("node")


def unshim(text):
    """Debug.toString of the stand-in Vector, a custom type over Array, as Firmiana prints a Vector"""
    mark = "Vector (Array.fromList "
    while mark in text:
        i = text.index(mark); j = i + len(mark); depth = 0
        while j < len(text):                       # the "]" that closes the list, then the shim's ")"
            depth += {"[": 1, "]": -1}.get(text[j], 0); j += 1
            if depth == 0: break
        if text[j:j + 1] != ")": break
        text = text[:i] + "Vector.fromList " + text[i + len(mark):j] + text[j + 1:]
    return text


def table(path, n):
    """{(first fields): rest} of a tab separated file; malformed lines"""
    rows, bad = [], []
    if os.path.isfile(path):
        for i, line in enumerate(open(path, encoding="utf-8"), 1):
            line = line.rstrip("\n")
            if not line or line.startswith("#"): continue
            f = line.split("\t")
            if len(f) != n or not all(x.strip() or k in (2, 3) for k, x in enumerate(f)):
                bad.append("%s:%d: want %d tab separated fields" % (os.path.basename(path), i, n)); continue
            rows.append(f)
    return rows, bad


def differences(elm, want):
    """[(line number, Elm's line, expected line)]"""
    a, b = elm.split("\n"), want.split("\n")
    out = []
    for i in range(max(len(a), len(b))):
        x, y = a[i] if i < len(a) else "-", b[i] if i < len(b) else "-"
        if x != y: out.append((i + 1, x, y))
    return out


def judge(results, differs, cannot):
    """results: case -> ("out", Elm's text, expected text) | ("error", message); -> (lines, ok)"""
    out, unlisted, stale, equal, listed, cant = [], 0, 0, 0, 0, 0
    reasons = {c: (why, src) for c, why, src in cannot}
    want = {(c, int(n), e, w): (d, t) for c, n, e, w, d, t in differs}
    for key, (d, t) in want.items():
        if "number default" in d and t == "-": out.append("FAIL %s line %d: a number default claim without Elm's inferred type" % key[:2]); stale += 1
    used = set()
    for case in sorted(results):
        r = results[case]
        if r[0] == "error":
            if case in reasons: cant += 1
            else: out.append("FAIL %s: Elm cannot run it and elm-cannot.txt does not list it: %s" % (case, r[1].replace("\n", " | ")[:200])); unlisted += 1
            continue
        if case in reasons: out.append("FAIL %s: listed in elm-cannot.txt, but Elm runs it" % case); stale += 1
        diffs = differences(r[1], r[2])
        if not diffs: equal += 1
        for n, x, y in diffs:
            key = (case, n, x, y)
            if key in want: listed += 1; used.add(key)
            else: out.append("DIFF %s\t%d\t%s\t%s" % key); unlisted += 1
    for key in sorted(set(want) - used):
        if key[0] in results: out.append("FAIL %s line %d: listed in elm-differs.txt, but it no longer differs like that" % key[:2]); stale += 1
    for c in sorted(set(reasons) | {k[0] for k in want}):
        if c not in results: out.append("FAIL %s: listed, but there is no such case" % c); stale += 1
    out.append("goldens: %d cases, %d equal to Elm, %d listed differing lines, %d Elm cannot run, %d unlisted, %d stale"
               % (len(results), equal, listed, cant, unlisted, stale))
    return out, not (unlisted or stale)


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    m = importlib.util.module_from_spec(spec); sys.modules[name] = m; spec.loader.exec_module(m)
    return m


def example(a, ex, env, tmp, name):
    d = os.path.join(tmp, "ex-" + name)
    shutil.copytree(os.path.join(HERE, name), d, ignore=shutil.ignore_patterns("elm-stuff"))
    mod = sorted(f for f in os.listdir(os.path.join(d, "src")) if f.endswith(".fmn"))[0][:-4]
    for root, _, files in os.walk(os.path.join(d, "src")):
        for f in files:
            if f.endswith(".fmn"): shutil.copy(os.path.join(root, f), os.path.join(root, f[:-4] + ".elm"))
    shim = any(f.endswith(".fmn") and re.search(r"^import Vector\b", open(os.path.join(r, f), encoding="utf-8").read(), re.M)
           for r, _, fs in os.walk(os.path.join(d, "src")) for f in fs)
    if shim:
        shutil.copy(os.path.join(HERE, "vecshim", "Vector.elm"), os.path.join(d, "src", "Vector.elm"))     # Vector written over Array
    want = open(os.path.join(HERE, "expected", name + ".out"), encoding="utf-8").read()
    p = subprocess.run([a.ref, "make", "src/%s.elm" % mod, "--output=o.js"], cwd=d, env=env, capture_output=True, text=True)
    if p.returncode: return ("error", "elm: " + (p.stdout + p.stderr)[-600:])
    r = subprocess.run([NODE, "-e", "require('./o.js').Elm.%s.init();" % mod], cwd=d, env=env, capture_output=True, timeout=300)
    if r.returncode and name not in ex.CRASH: return ("error", "node: " + r.stderr.decode("utf-8", "replace")[-600:])
    out = r.stdout.decode("utf-8", "replace")
    return ("out", unshim(out) if shim else out, want)


class Said:
    """the t of the runners' golden functions"""
    def __init__(self): self.error = None
    def fail(self, m): self.error = m
    def good(self, m): pass


def suite_case(a, m, env, tmp, suite, name):
    out = os.path.join(tmp, "gold-" + suite); os.makedirs(out, exist_ok=True)
    t = Said()
    m.golden(argparse.Namespace(ref=a.ref, golden_dir=out, elm=a.ref, safe=None), t, env, tmp, name)
    if t.error: return ("error", t.error)
    want = os.path.join(HERE, suite, "expected", name + ".out")
    return ("out", open(os.path.join(out, name + ".out"), encoding="utf-8").read(), open(want, encoding="utf-8").read())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ref", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--only"); ap.add_argument("--keep")
    a = ap.parse_args()
    a.ref = os.path.abspath(a.ref)
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)
    env = dict(os.environ, ELM_HOME=os.path.abspath(a.elm_home), PATH=path)
    env.pop("FIRMIANA_HOME", None)
    only = a.only.split(",") if a.only else None
    sys.path.insert(0, HERE)
    ex = load("examples", os.path.join(HERE, "examples.py"))
    mods = {"iter": load("run", os.path.join(HERE, "iter", "run.py"))}     # "run": what iterfuse and others import
    for s in SUITES[1:]: mods[s] = load("run_" + s, os.path.join(HERE, s, "run.py"))
    names = {"iter": mods["iter"].PROGRAMS, "iterfuse": mods["iterfuse"].PROGRAMS, "listfuse": list(mods["listfuse"].COUNTS),
             "recabi": mods["recabi"].PROGRAMS, "k4": sorted(mods["k4"].MIN_SITES)}
    results = {}
    with tempfile.TemporaryDirectory(prefix="goldens-", dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        tmp = a.keep or tmp
        for name in ex.RUN:
            case = "examples/" + name
            if not only or case in only: results[case] = example(a, ex, env, tmp, name)
        for s in SUITES:
            for name in names[s]:
                case = s + "/" + name
                if not only or case in only: results[case] = suite_case(a, mods[s], env, tmp, s, name)
    differs, b1 = table(os.path.join(HERE, "elm-differs.txt"), 6)
    cannot, b2 = table(os.path.join(HERE, "elm-cannot.txt"), 3)
    if only: differs, cannot = [r for r in differs if r[0] in only], [r for r in cannot if r[0] in only]
    lines, ok = judge(results, differs, cannot)
    for l in ["FAIL " + b for b in b1 + b2] + lines: print(l)
    return 0 if ok and not (b1 + b2) else 1


if __name__ == "__main__":
    sys.exit(main())
