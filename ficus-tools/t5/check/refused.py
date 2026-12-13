"""refused.py -- what t5 must refuse and what it must not (T5.Endless): refused/Refused.hs, called by check.py."""
import os, re, shutil

HERE = os.path.dirname(os.path.abspath(__file__)); TOOL = os.path.dirname(HERE)


def check(say, run, t5, compiler, env, work):
    d = os.path.join(work, "refused"); src = os.path.join(d, "compiler", "src")
    for x in ("compiler/src", "builder/src", "src/utils", "terminal/impl", "terminal/src"): os.makedirs(os.path.join(d, x))
    path = shutil.copy(os.path.join(HERE, "refused", "Refused.hs"), src)
    rc, out = run(["ghc", "-v0", "-w", "-O0", "-icompiler/src", "-fno-code", "-fwrite-ide-info", "-hiedir=hie", path], d)
    if rc: print(out)
    run([t5, "translate", "--hie", "hie", "--out", "fic", "--names", os.path.join(TOOL, "t5-names.tsv"), "Refused"], d)
    text = open(path).read(); lines = text.split("\n")
    report = open(os.path.join(d, "fic", "t5-report.txt")).read()
    # the declaration at each line that the report names
    got = sorted({re.match(r"\w+", lines[int(n) - 1]).group() for n in re.findall(r"UNMAPPED R20 calls itself on every path at \S+?:(\d+):", report)})
    others = [l for l in report.splitlines() if "UNMAPPED R" in l and "on every path" not in l]
    want = sorted(re.findall(r"^-- refused.*\n(\w+) ::", text, re.M))
    say(got == want and not others, "refused fixture: t5 refuses %s" % ", ".join(want))
    if got != want or others: print("  refused: %s\n%s" % (", ".join(got), "\n".join(others) or report[:2000]))
