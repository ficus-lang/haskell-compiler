#!/usr/bin/env python3
"""REV-6, question 4: StopExit.fmn, many runs with a limit of the address space.   stop.py --elm B --elm-home H [--runs 12] [--workers 8] [--mb 400,500,..] [--sleep 120] [--keep DIR]

Each run ends in one of: `exit 7` (the main process left first, no message), `exit 1` with "Firmiana: out of memory" exactly once, `exit 1` with
"FMN_WORKERS: the system gave the program no thread". Everything else is counted as bad: a message with exit 7, exit 1 without a message, two
messages, another code or a signal, a run of more than 4 s. One run at a time. Last line: `stop: N runs, M bad`."""
import argparse, collections, os, resource, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
ap = argparse.ArgumentParser()
for x in ("--elm", "--elm-home"): ap.add_argument(x, required=True)
ap.add_argument("--runs", type=int, default=12); ap.add_argument("--workers", default="8"); ap.add_argument("--keep"); ap.add_argument("--sleep", default="120"); ap.add_argument("--mb", default="400,500,600,700,800,900,1000,1200,1400,1700,2000,2500,3000,4000")
a = ap.parse_args(); a.elm = os.path.abspath(a.elm)
if a.keep: os.makedirs(a.keep, exist_ok=True)
tmp = tempfile.mkdtemp(prefix="stop-", dir=a.keep or os.environ.get("TMPDIR")); os.makedirs(tmp + "/src")
shutil.copy(HERE + "/../../alloc-review/elm.json", tmp); open(tmp + "/src/StopExit.fmn", "w").write(open(HERE + "/StopExit.fmn").read().replace("Process.sleep 120", "Process.sleep " + a.sleep))
env = dict({k: v for k, v in os.environ.items() if not k.startswith("FIRMIANA_")}, ELM_HOME=os.path.abspath(a.elm_home), FMN_STRICT_CHECKS="1")
p = subprocess.run([a.elm, "make", "src/StopExit.fmn", "--output=stop.c", "--rc"], cwd=tmp, env=env, capture_output=True, text=True)
if p.returncode: sys.exit("not compiled: " + (p.stdout + p.stderr)[-600:])
p = subprocess.run(["gcc", "-std=gnu99", "-w", "-O2", "-fno-strict-aliasing", "-ffp-contract=off", "-pthread", "stop.c", "-o", "stop.exe", "-lm"], cwd=tmp, capture_output=True, text=True)
if p.returncode: sys.exit("C compiler: " + p.stderr[:600])
runs = bad = 0
for mb in map(int, a.mb.split(",")):
    seen = collections.Counter(); slow = 0.0; times = collections.defaultdict(list)
    def limit(): resource.setrlimit(resource.RLIMIT_AS, (mb << 20, mb << 20)); resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    for _ in range(a.runs):
        t = time.time()
        try: r = subprocess.run([tmp + "/stop.exe"], capture_output=True, text=True, errors="replace", timeout=20, preexec_fn=limit, env=dict(env, FMN_WORKERS=a.workers)); code = r.returncode; err = r.stderr
        except subprocess.TimeoutExpired as e: code = "HANG"; err = (e.stderr or b"").decode(errors="replace")
        dt = time.time() - t; slow = max(slow, dt); lines = err.splitlines()
        oom = sum(l == "Firmiana: out of memory" for l in lines); nothread = sum(l.startswith("FMN_WORKERS: the system gave") for l in lines)
        other = [l for l in lines if l != "Firmiana: out of memory" and not l.startswith(("FMN_WORKERS: the system gave", "FMN_STACK_MB: no room"))]
        good = not other and dt < 4 and ((code == 7 and oom == 0 and nothread == 0) or (code == 1 and oom + nothread == 1))
        what = "exit %s, %d oom%s%s" % (code, oom, ", no thread" if nothread else "", ", other: " + other[0][:80] if other else "")
        seen[("ok   " if good else "BAD  ") + what] += 1; times[("ok   " if good else "BAD  ") + what].append(dt); runs += 1; bad += not good
    print("%5d MB: %s; longest %.2f s" % (mb, "; ".join("%s x%d (%.2f to %.2f s)" % (k, v, min(times[k]), max(times[k])) for k, v in sorted(seen.items())), slow), flush=True)
if not a.keep: shutil.rmtree(tmp, ignore_errors=True)
print("stop: %d runs, %d bad" % (runs, bad)); sys.exit(1 if bad else 0)
