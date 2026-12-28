#!/usr/bin/env python3
"""ccparts.py --cc "gcc -O1 ..." --out EXE [--jobs N] [--link "-lm ..."] FILE.c...
KNOWN-OWN: compile C files side by side, then link them; for the compiler's own C, which the compiler has divided (docs/notes/CS-2.md,
FIRMIANA_SPLIT_C=1). As one file it takes gcc 10 GB.

At most N compilers at a time (default: FIRMIANA_CC_JOBS, or 4; never more than 4). The first that fails stops the others: exit 1,
with its command and messages. The memory of all processes of this run together (the sum of their resident sizes, sampled ten times a
second) is printed, and written to $CC_PEAK_FILE, in MB."""
import argparse, os, shlex, subprocess, sys, tempfile, threading, time

MOST = 4


def together(root):
    """the resident KB of the processes that descend from `root`, without `root`"""
    parent, rss = {}, {}
    for p in os.listdir("/proc"):
        if not p.isdigit(): continue
        try:
            f = open("/proc/%s/stat" % p).read().rsplit(")", 1)[1].split()
            parent[int(p)] = int(f[1]); rss[int(p)] = int(f[21]) * (os.sysconf("SC_PAGE_SIZE") // 1024)
        except (OSError, IndexError): pass
    n = 0
    for p in rss:
        q = parent[p]
        while q > 1 and q != root: q = parent.get(q, 0)
        if q == root: n += rss[p]
    return n


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cc", required=True); ap.add_argument("--out", required=True); ap.add_argument("--link", default="")
    ap.add_argument("--jobs", type=int, default=int(os.environ.get("FIRMIANA_CC_JOBS") or MOST))
    ap.add_argument("files", nargs="+")
    a = ap.parse_args()
    jobs = max(1, min(MOST, a.jobs)); cc = shlex.split(a.cc)
    peak, done = [0], threading.Event()

    def watch():
        while not done.wait(0.1): peak[0] = max(peak[0], together(os.getpid()))
    watcher = threading.Thread(target=watch); watcher.start()
    t0 = time.time(); failed = None
    with tempfile.TemporaryDirectory(prefix=os.path.basename(a.out) + ".o.", dir=os.path.dirname(os.path.abspath(a.out))) as tmp:
        # the largest first: the last to end are then short ones
        todo = sorted(enumerate(a.files), key=lambda x: -os.path.getsize(x[1])); running = []
        objects = [os.path.join(tmp, "%d.o" % i) for i in range(len(a.files))]
        while (todo or running) and not failed:
            while todo and len(running) < jobs:
                i, f = todo.pop(0); cmd = cc + ["-c", f, "-o", objects[i]]
                running.append((subprocess.Popen(cmd), cmd))
            time.sleep(0.02)
            for p, cmd in list(running):
                if p.poll() is None: continue
                running.remove((p, cmd))
                if p.returncode: failed = (p.returncode, cmd); break
        for p, _ in running: p.terminate()
        for p, _ in running: p.wait()
        t1 = time.time()
        if not failed:
            cmd = cc + objects + ["-o", a.out] + shlex.split(a.link)
            rc = subprocess.run(cmd).returncode
            if rc: failed = (rc, cmd)
    done.set(); watcher.join()
    mb = peak[0] // 1024
    if os.environ.get("CC_PEAK_FILE"): open(os.environ["CC_PEAK_FILE"], "w").write("%d\n" % mb)
    if failed: print("ccparts: exit %d of %s" % (failed[0], shlex.join(failed[1]))); return 1
    print("ccparts: %d files, %d at a time, %.1f s, link %.1f s, %d MB together" % (len(a.files), jobs, t1 - t0, time.time() - t1, mb))
    return 0


if __name__ == "__main__":
    sys.exit(main())
