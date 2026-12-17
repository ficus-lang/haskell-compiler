"""equal.py -- check/equal for check.py: comparisons (T5.Equality). Main.hs: what is equal without having the same form compares as in Haskell.
Wrong.hs: t5 refuses every comparison that would not, whatever does it."""
import os, re, shutil
import inio, kernels

HERE = os.path.join(kernels.HERE, "equal")


def check(say, run, t5, compiler, env, work):
    """`env`: with kernels.home"""
    both = kernels.program(say, run, t5, compiler, env, work, "equal", {os.path.join(HERE, "Main.hs"): "compiler/src/Main.hs"}, ["containers", "bytestring"], ["Main"])
    if both:
        want, got = (inio.result([p], work) for p in both)
        say(want == got and want[2] == 0, "equal program: comparisons as in Haskell (%d lines)" % want[0].count("\n"))
        for x, y in zip(want[0].split("\n"), got[0].split("\n")):
            if x != y: print("    haskell %s\n    ficus   %s" % (x, y))
        if want[1:] != got[1:]: print("   ", want[1:], got[1:])
    refused(say, run, t5, work)


def refused(say, run, t5, work):
    d = os.path.join(work, "wrong"); src = os.path.join(d, "compiler", "src"); shutil.rmtree(d, ignore_errors=True)
    for x in ("compiler/src", "builder/src", "src/utils", "terminal/impl", "terminal/src"): os.makedirs(os.path.join(d, x))
    path = shutil.copy(os.path.join(HERE, "Wrong.hs"), src)
    rc, out = run(["ghc", "-v0", "-w", "-O0", "-XFlexibleContexts", "-package", "containers", "-package", "array", "-icompiler/src", "-fno-code", "-fwrite-ide-info", "-hiedir=hie", path], d)
    if rc: print(out)
    rc, _ = run([t5, "translate", "--hie", "hie", "--out", "fic", "--names", kernels.NAMES, "Wrong"], d)
    text = open(path).read(); lines = text.split("\n")
    report = open(os.path.join(d, "fic", "t5-report.txt")).read()
    # the function around each line that the report names
    def around(n): return next(re.match(r"[\w']+", l).group() for l in reversed(lines[:n]) if re.match(r"[\w']+ ::", l))
    got = sorted({around(int(n)) for n in re.findall(r"UNMAPPED R17 \S+ compares .*?, not as Haskell does: .* at \S+?:(\d+):", report)})
    want = sorted(re.findall(r"^-- refused.*\n([\w']+) ::", text, re.M))
    say(rc == 2 and got == want, "wrong comparisons: t5 refuses %s" % ", ".join(want))
    if got != want: print("  refused: %s\n%s" % (", ".join(got), report[:4000]))
