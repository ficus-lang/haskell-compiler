#!/usr/bin/env python3
"""ccdivided.py --cc="gcc ..." --own-cc="gcc ..." --jobs N --out EXE [--link="-lm ..."] [--peak FILE] PART.c... [--own C.c...]
-- the C compile of a divided program as `fmn make` does it (terminal/src/NativeSplit.hs, Native.compile), for the rows
of the compile set.

The parts are started in their order with --cc, at most N at a time, and waited for oldest first; then the link, one
command of --cc with all the objects. --own are C files that are not parts (the compiler's kernels and pages' files, which
`fmn make` would not know): they go into the same queue after the parts, with --own-cc (as firmiana-tests/t5/e1build.py
pools them). Objects are written into the current folder.

--peak FILE gets the memory of all processes of this run together, in MB (the largest sum of their resident sizes, sampled
ten times a second, as firmiana-tests/t5/ccparts.py); run.py takes it as the row's peak."""
import argparse, os, resource, shlex, subprocess, sys, threading

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(HERE)), "firmiana-tests", "t5"))
sys.dont_write_bytecode = True
import ccparts

EACH_MB = 500     # NativeSplit.memoryEach


def jobs(meminfo="/proc/meminfo", cpuinfo="/proc/cpuinfo", environ=os.environ):
    """NativeSplit.jobs on Linux: one for each processor, as far as the free memory goes (1 GB left, EACH_MB each)"""
    given = environ.get("FIRMIANA_CC_JOBS", "")
    if given.isdigit():
        return max(1, int(given))
    with open(cpuinfo) as f:
        processors = sum(line.startswith("processor") for line in f)
    with open(meminfo) as f:
        free = next((int("".join(c for c in line if c.isdigit())) // 1000 for line in f
                     if line.startswith("MemAvailable:")), None)
    if free is None:
        return max(1, min(4, processors))
    return max(1, min(processors, (free - 1000) // EACH_MB))


def run_queue(commands, most):
    """the commands started in order, at most `most` at a time, waited for oldest first; (status, command) of the first
    that fails (the others are stopped), else None"""
    todo, running = list(commands), []
    while todo or running:
        if todo and len(running) < most:
            running.append((subprocess.Popen(todo[0]), todo.pop(0)))
            continue
        p, cmd = running.pop(0)
        if p.wait():
            for q, _ in running:
                q.terminate()
            for q, _ in running:
                q.wait()
            return p.returncode, cmd
    return None


def build(cc, own_cc, parts, own, out, link, most):
    """None, or (status, command) of what failed"""
    units = [(cc, f) for f in parts] + [(own_cc, f) for f in own]
    objects = ["%d.o" % i for i in range(len(units))]
    failed = run_queue([flags + ["-c", f, "-o", o] for (flags, f), o in zip(units, objects)], most)
    if failed:
        return failed
    cmd = cc + objects + ["-o", out] + link
    status = subprocess.run(cmd).returncode
    return (status, cmd) if status else None


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--cc", required=True)
    ap.add_argument("--own-cc", required=True)
    ap.add_argument("--jobs", type=int, required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--link", default="")
    ap.add_argument("--peak")
    ap.add_argument("parts", nargs="+")
    ap.add_argument("--own", nargs="*", default=[])
    a = ap.parse_args(argv)
    peak, done = [0], threading.Event()

    def watch():
        while not done.wait(0.1):
            peak[0] = max(peak[0], ccparts.together(os.getpid()))
    watcher = threading.Thread(target=watch)
    watcher.start()
    try:
        failed = build(shlex.split(a.cc), shlex.split(a.own_cc), a.parts, a.own, a.out, shlex.split(a.link), max(1, a.jobs))
    finally:
        done.set()
        watcher.join()
    if a.peak:     # at least the largest process: a compile shorter than a sample
        with open(a.peak, "w") as f:
            f.write("%d\n" % (max(peak[0], resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss) // 1024))
    if failed:
        print("ccdivided: exit %d of %s" % (failed[0], shlex.join(failed[1])), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
