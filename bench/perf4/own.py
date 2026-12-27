#!/usr/bin/env python3
"""own.py IN.c OUTDIR RULE [CC] (BENCH-PERF4): the self-hosted compiler's C as one object file under a rule of inline.py: the C compiler's
CPU time, peak memory and the object's text size, added to OUTDIR/own.json. Heavy (gcc: 9 GB, 8 minutes): only as
bash firmiana-tests/gatelock.sh run -x NAME systemd-run ... python3 -B bench/perf4/own.py ..."""
import os, subprocess, sys, time
import inline, measure

src, out, rule = sys.argv[1:4]
cc = sys.argv[4] if len(sys.argv) > 4 else "gcc"
os.makedirs(out, exist_ok=True)
with open(src) as f:
    text, marked, total = inline.mark(f.read(), rule)
c, obj = os.path.join(out, "own-%s.c" % rule), os.path.join(out, "own-%s.o" % rule)
with open(c, "w") as f:
    f.write(text)
del text
t = time.monotonic()
flags = ["-O2", "-ffp-contract=off", "-mpopcnt", "-w", "-I" + os.path.join(measure.HERE, "..", "..", "runtime")]
pid = os.posix_spawnp(cc, [cc] + flags + ["-c", c, "-o", obj], os.environ)
_, status, ru = os.wait4(pid, 0)
os.remove(c)
if status:
    sys.exit("%s failed: %d" % (cc, status))
size = int(subprocess.run(["size", obj], capture_output=True, text=True, check=True).stdout.split("\n")[1].split()[0])
os.remove(obj)
path = os.path.join(out, "own.json")
got = measure.load(path)
got["%s %s" % (os.path.basename(cc), rule)] = {"cpu_s": round(ru.ru_utime + ru.ru_stime, 1), "wall_s": round(time.monotonic() - t, 1),
                                                 "peak_mb": ru.ru_maxrss // 1024, "text": size, "marked": marked, "functions": total}
measure.save(path, got)
print(got)
