#!/usr/bin/env python3
"""inio.py -- R23 for check.py: the kernel module of t5-io.tsv without bodies, and the IO program of check/io, translated
with its `main` and run beside the Haskell program: stdout, stderr and the exit code; the loops with a small stack."""
import os, re, resource, shutil, subprocess

# for check/io only: what its program does, written with the modules that come with the compiler
BODIES = {"putStr": "Console.print x1", "putStrLn": "Console.printLine x1", "getArgs": "Cli.arguments", "lookupEnv": "Cli.getEnv x1"}

# arguments of the program; then (loop, rounds): the peak memory with ten times the rounds may grow by the list at most
RUNS = [[], ["exit", "0"], ["exit", "1"], ["exit", "abc"], ["fail"], ["fail", "text"], ["cleanup"], ["env"], ["other"], ["loop", "other", "1"]]
LOOPS = ["recursion", "local", "forM_", "forM", "foldM", "replicateM_", "try", "catch", "finally", "case", "forever", "print"]
ROUNDS = 1000000
STACK = 256 * 1024
BYTES = 200         # per round, for the loops over a list; the others keep nothing
LISTS = {"forM_", "forM", "foldM", "replicateM_", "forever", "print"}


def kernel(t5, names, dest, real=False):
    """Kernel/IO.fic; `real`: with the bodies above"""
    out = subprocess.run([t5, "kernel-io", "--names", names, "--out", dest], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if out.returncode: raise SystemExit(out.stdout)
    if not real: return
    s = open(dest).read()
    for n, b in BODIES.items():
        mark = '    Debug.todo "Kernel.IO.%s"' % n
        if mark not in s: raise SystemExit("no %s in t5-io.tsv" % n)
        s = s.replace(mark, "    " + b)
    open(dest, "w").write(s.replace("import Kernel.Builder", "import Cli\nimport Console\nimport Kernel.Builder", 1))


def small_stack():
    resource.setrlimit(resource.RLIMIT_STACK, (STACK, STACK))


def result(cmd, cwd, limit=False):
    p = subprocess.Popen(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, preexec_fn=small_stack if limit else None)
    try: out, err = p.communicate(timeout=120)
    except subprocess.TimeoutExpired:
        p.kill(); out, err = p.communicate(); err += "TIMEOUT"
    # both programs write their own name in front of an uncaught exception, GHC also the place
    err = re.sub(r"^\S*(want|main): ", "PROGRAM: ", err, flags=re.M)
    return out, re.split(r"\n+HasCallStack backtrace", err)[0].strip(), p.returncode


def peak(cmd, cwd):
    """KB, of the program alone"""
    p = subprocess.run(["python3", "-c", "import os,resource,subprocess,sys; subprocess.run(sys.argv[1:], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL); print(resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss)"] + cmd,
                       cwd=cwd, stdout=subprocess.PIPE, text=True)
    return int(p.stdout)


def check(say, run, project, t5, compiler, env, here, root, work, stubs, lib, names):
    """`say`, `run`, `project`: check.py's"""
    r = os.path.join(work, "io")
    for x in ("compiler/src", "builder/src", "src/utils", "terminal/impl", "terminal/src"): os.makedirs(os.path.join(r, x))
    mods = sorted(f[:-3] for f in os.listdir(os.path.join(here, "io")) if f.endswith(".hs"))
    for m in mods: shutil.copy(os.path.join(here, "io", m + ".hs"), os.path.join(r, "compiler", "src"))
    rc, out = run(["ghc", "-v0", "-w", "-O0", "-package", "containers", "-icompiler/src", "-fwrite-ide-info", "-outputdir", "o", "-hiedir=hie", "compiler/src/Main.hs", "-o", "want"], r)
    if rc: print(out)
    rc, out = run([t5, "translate", "--hie", "hie", "--out", "fic", "--names", names] + mods, r)
    say(rc == 0, "IO program: everything is mapped, with main")
    if rc: print("\n".join(l for l in open(os.path.join(r, "fic", "t5-report.txt")) if "NOTE" not in l))
    d = project(work, "io-project", [os.path.join(r, "fic"), lib, stubs])
    os.remove(os.path.join(d, "src", "t5-report.txt"))
    kernel(t5, names, os.path.join(d, "src", "Kernel", "IO.fic"), real=True)
    rc, out = run([compiler, "make", "src/Compiler/Main.fic", "--output=main.c"], d, env)
    if rc == 0: rc, out = run(["gcc", "-O1", "-w", "-ffp-contract=off", "main.c", "-o", "main", "-lm", "-lpthread"], d)
    say(rc == 0, "IO program compiles to C")
    if rc: print(out); return
    bad = []
    for args in RUNS + [["loop", l, str(ROUNDS)] for l in LOOPS]:
        want = result([os.path.join(r, "want")] + args, r)
        got = result([os.path.join(d, "main")] + args, d, limit=args[:1] == ["loop"])
        if want != got: bad.append((args, want, got))
    say(not bad, "IO program: stdout, stderr and exit code as in Haskell (%d runs; loops of %d rounds with a stack of %d KB)" % (len(RUNS) + len(LOOPS), ROUNDS, STACK // 1024))
    for args, want, got in bad:
        print("  %s: exit %s and %s" % (" ".join(args) or "(no arguments)", want[2], got[2]))
        for w, g in zip(want[:2], got[:2]):
            for x, y in [(x, y) for x, y in zip(w.split("\n") + [""], g.split("\n") + [""]) if x != y][:5]: print("    haskell %s\n    ficus   %s" % (x[:200], y[:200]))
    grown = []
    for l in LOOPS:
        a, b = (peak([os.path.join(d, "main"), "loop", l, str(n)], d) for n in (ROUNDS // 10, ROUNDS))
        if (b - a) * 1024 > (ROUNDS * 9 // 10 * BYTES if l in LISTS else 1 << 20): grown.append("%s %d -> %d KB" % (l, a, b))
    say(not grown, "IO loops keep nothing of the rounds that are done (peak memory, %d and %d rounds)" % (ROUNDS // 10, ROUNDS))
    for g in grown: print("  " + g)
