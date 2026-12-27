#!/usr/bin/env python3
"""Build one program in several code layouts. See README.md.

build.py -o DIR [-k LAYOUTS] [-j JOBS] [--cc CC ...] [--flags NAME=FLAGS ...] PROGRAM:VARIANT=FILE.c ...

Writes DIR/PROGRAM.VARIANT[.CC][.FLAGSNAME].K. K = 0 is the program as compiled; K = 1.. has 0 to 63 random
bytes after each function, as when the function's size changes. The gaps depend only on PROGRAM and K."""
import argparse, concurrent.futures, os, random, re, subprocess, sys

ap = argparse.ArgumentParser(usage=__doc__)
ap.add_argument("-o", required=True)
ap.add_argument("-k", type=int, default=6)
ap.add_argument("-j", type=int, default=2)
ap.add_argument("--cc", action="append")
ap.add_argument("--flags", action="append", help="for example f64=-falign-functions=64; def= for none")
ap.add_argument("files", nargs="+")
A = ap.parse_args()
BASE = ["-std=c99", "-ffp-contract=off", "-fno-math-errno", "-O2", "-mpopcnt", "-w"]  # those of fmn make (terminal/src/Native.hs)
START = re.compile(r"^(\t\.text\n)", re.M)
END = re.compile(r"^(\t\.size\t[\w.$]+, *\.(?:Lfunc_end\d+)?-[\w.$]+\n)", re.M)  # the end of a function, gcc and clang


def build(job):
    name, prog, src, cc, flags = job
    stem = os.path.join(A.o, name)
    subprocess.run([cc] + BASE + ["-S"] + flags + [src, "-o", stem + ".s"], check=True)
    text = open(stem + ".s").read()
    count = len(END.findall(text))
    if not count or not START.search(text):
        sys.exit("%s: no functions found in the assembly" % name)
    for k in range(A.k):
        r = random.Random("%s %d" % (prog, k))
        def gap(m):
            n = r.randrange(64)
            return m[1] + ("\t.skip %d,0xcc\n" % n if n else "")
        s = END.sub(gap, START.sub(gap, text, count=1)) if k else text
        path = "%s.%d.s" % (stem, k)
        with open(path, "w") as f:
            f.write(s)
        subprocess.run([cc, path, "-o", "%s.%d" % (stem, k), "-pthread", "-lm"], check=True)
        os.remove(path)
    os.remove(stem + ".s")
    return "%s: %d functions, %d layouts" % (name, count, A.k)


os.makedirs(A.o, exist_ok=True)
ccs, flagsets, jobs = A.cc or ["gcc"], [f.split("=", 1) for f in A.flags or ["def="]], []
for f in A.files:
    key, src = f.split("=", 1)
    prog, variant = key.split(":")
    if "." in key:
        sys.exit("no dots in PROGRAM or VARIANT: " + key)
    for cc in ccs:
        for fn, fl in flagsets:
            name = ".".join([prog, variant] + ([os.path.basename(cc)] if len(ccs) > 1 else []) + ([fn] if len(flagsets) > 1 else []))
            jobs.append((name, prog, src, cc, fl.split()))
with concurrent.futures.ThreadPoolExecutor(A.j) as ex:
    for line in ex.map(build, jobs):
        print(line, flush=True)
