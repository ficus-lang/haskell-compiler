#!/usr/bin/env python3
"""inio.py -- R23 for check.py: the kernel module of t5-io.tsv without bodies, and the IO program of check/io, translated
with its `main` and run with the real Kernel.IO beside the Haskell program: stdout, stderr and the exit code; the loops with a small stack."""
import os, re, resource, subprocess
import kernels

# arguments of the program; then (loop, rounds): the peak memory with ten times the rounds may grow by the list at most
RUNS = [[], ["exit", "0"], ["exit", "1"], ["exit", "abc"], ["fail"], ["fail", "text"], ["cleanup"], ["env"], ["other"], ["loop", "other", "1"]]
LOOPS = ["recursion", "local", "forM_", "forM", "foldM", "replicateM_", "try", "catch", "finally", "case", "forever", "print"]
ROUNDS = 1000000
STACK = 256 * 1024
BYTES = 200         # per round, for the loops over a list; the others keep nothing
LISTS = {"forM_", "forM", "foldM", "replicateM_", "forever", "print"}


def kernel(t5, names, dest):
    """Kernel/IO.fic, types only"""
    out = subprocess.run([t5, "kernel-io", "--names", names, "--out", dest], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if out.returncode: raise SystemExit(out.stdout)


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


def check(say, run, t5, compiler, env, work):
    """`env`: with kernels.home"""
    mods = sorted(f[:-3] for f in os.listdir(os.path.join(kernels.HERE, "io")) if f.endswith(".hs"))
    files = {os.path.join(kernels.HERE, "io", m + ".hs"): "compiler/src/%s.hs" % m for m in mods}
    both = kernels.program(say, run, t5, compiler, env, work, "io", files, ["containers"], mods)
    if both is None: return
    r, d = (os.path.dirname(p) for p in both)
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
