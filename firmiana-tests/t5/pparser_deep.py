"""pparser.py --deep: the stack that the parser alone needs, the C program against GHC. The sources are those of firmiana-tools/t5a6/deep.py
at n and 4n, a few more, the same with an error at the end (so the report is made as well), and the largest files of the corpus. The
least stack is found by halving the interval: `ulimit -s` for the C program, built with -DFMN_NO_BIG_STACK; -K for the Haskell one."""
import os, subprocess, sys
sys.path.append(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import nocore
nocore.limit()

import pilots, pparser, presult

sys.path.insert(0, os.path.join(pilots.ROOT, "firmiana-tools", "t5a6"))
import deep

LIMIT = 512 * 1024          # KB
MORE = {
    "comment_nest": (800, lambda n: "module Main exposing (..)\n\n" + "{- " * n + "-}" * n + "\nv = 1\n"),
    "tuple_nest": (800, lambda n: "module Main exposing (..)\n\nv =\n    " + "(1, " * n + "1" + ")" * n + "\n"),
    "record_nest": (800, lambda n: "module Main exposing (..)\n\nv =\n    " + "{ a = " * n + "1" + " }" * n + "\n"),
    "type_nest": (800, lambda n: "module Main exposing (..)\n\nv : " + "List (" * n + "Int" + ")" * n + "\nv = 1\n"),
    "pattern_nest": (800, lambda n: "module Main exposing (..)\n\nv " + "(Just " * n + "a" + ")" * n + " = 1\n"),
    "imports": (2000, lambda n: "module Main exposing (..)\n\n" + "".join("import A%d\n" % i for i in range(n)) + "\nv = 1\n"),
    "let_indent": (200, lambda n: "module Main exposing (..)\n\nv =\n" + "".join("%slet\n%s  x%d = %d\n%sin\n" % (" " * i, " " * i, i, i, " " * i) for i in range(1, n)) + " " * n + "x1\n"),
}


def source(made):
    """the text of deep.py's program"""
    if isinstance(made, str): return made
    if isinstance(made, dict): made = list(made.values())[0] if "Main" not in made else made["Main"]
    return made if isinstance(made, str) else made[0]


def once(cwd, cmd, listed, what, limit, kb):
    """does the program end well with this stack"""
    env = dict(os.environ, T5_PARSE="%s %s" % (what, listed))
    if limit == "ghc": env["GHCRTS"] = "-K%dk -kc2k -kb1k -ki1k" % kb; sh = "exec \"$@\""
    else: sh = "ulimit -s %d; exec \"$@\"" % kb
    r = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=8G", "-p", "MemorySwapMax=0", "--", "timeout", "300", "sh", "-c", sh, "sh"] + cmd, cwd=cwd, env=env, capture_output=True)
    return r.returncode == 0, r.stdout


def least(cwd, cmd, listed, what, limit):
    """(KB of stack, output), to about 6 percent"""
    ok, out = once(cwd, cmd, listed, what, limit, LIMIT)
    if not ok: return None, out
    low, high = 16, LIMIT
    while high > low * 1.06 + 4:
        mid = int((low * high) ** 0.5)
        if once(cwd, cmd, listed, what, limit, mid)[0]: high = mid
        else: low = mid
    return high, out


def run(work, stage, project):
    """a table; number of inputs where the outputs differ"""
    d = os.path.join(work, "deep"); os.makedirs(d, exist_ok=True)
    subprocess.run(pilots.gcc("-O2", "small") + ["-DFMN_NO_BIG_STACK"], cwd=project, check=True)
    sides = (("haskell", stage, ["./want"], "ghc"), ("firmiana", project, ["./small"], "c"))
    inputs = []
    for name, (n, f) in sorted(list(deep.CASES.items()) + list(MORE.items())):
        if name == "module_chain": continue
        for k in (n, 4 * n, 16 * n): inputs.append(("%s %d" % (name, k), source(f(k)), "p1"))
        inputs.append(("%s %d + error" % (name, 4 * n), source(f(4 * n)) + "\n\nerror = )\n", "cases"))
        inputs.append(("%s %d cut off" % (name, 4 * n), (lambda t: t[:len(t) * 3 // 5])(source(f(4 * n))), "cases"))
    large = sorted(pparser.files(pparser.CORPUS)[0], key=os.path.getsize)[-5:]
    inputs += [("%s %d KB" % ("/".join(p.split("/")[-2:]), os.path.getsize(p) // 1024), p, "p1") for p in large]
    bad = 0
    base = {}
    print("%-44s %9s %10s %10s" % ("input (KB of stack)", "KB", "haskell", "firmiana"))
    for n, (name, text, what) in enumerate([("empty", "x = 1\n", "p1")] + inputs):
        if what == "p1" and os.path.isabs(text): path = text
        else:
            path = os.path.join(d, "%03d.elm" % n)
            with open(path, "w") as f: f.write(text)
        listed = os.path.join(d, "%03d.txt" % n)
        with open(listed, "w") as f: f.write("m %s\n%s" % (path, "v e x 0 0 -\n" if what == "cases" else ""))
        found = {side: least(cwd, cmd, listed, what, limit) for side, cwd, cmd, limit in sides}
        show = lambda side: "> %d" % LIMIT if found[side][0] is None else str(found[side][0])
        same = found["haskell"][1] == found["firmiana"][1]
        print("%-44s %9d %10s %10s%s" % (name, os.path.getsize(path) // 1024, show("haskell"), show("firmiana"), "" if same else "  DIFFERENT")); sys.stdout.flush()
        bad += not same
    return bad
