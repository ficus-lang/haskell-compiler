#!/usr/bin/env python3
"""REV-3 (docs/notes/ALLOC-REVIEW.md): Firmiana programs over the allocator, with the small limits of run.py: AllocMix and ExitMid at several numbers of
workers; the output must equal that of FMN_WORKERS=0 (made with FMN_NO_POOL), no report, nothing live.

  python3 firmiana-tests/alloc-review/progs.py --elm BIN --elm-home H [--flavours a,b] [--seeds 1-3] [--keep DIR]"""
import argparse, os, re, subprocess, sys, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from run import SMALL, MID, ASAN, TSAN
FL = {
    "dropall": ("gcc", ["-O2", "-DFMN_DROP_ALL"] + SMALL, (1, 4, 16)),
    "check": ("gcc", ["-O2", "-DFMN_CHECK", "-DFMN_STATS"] + SMALL, (0, 4, 16)),
    "clang": ("clang", ["-O2", "-DFMN_DROP_ALL"] + MID, (1, 8, 16)),
    "asan": ("gcc", ASAN + ["-DFMN_STATS"] + SMALL, (1, 8)),
    "tsan": ("gcc", TSAN + SMALL, (4, 16)),
    "default": ("gcc", ["-O2"], (1, 8, 16)),
}
p = argparse.ArgumentParser(); p.add_argument("--elm", required=True); p.add_argument("--elm-home", required=True); p.add_argument("--flavours", default=",".join(FL)); p.add_argument("--seeds", default="1-3"); p.add_argument("--keep"); p.add_argument("--pieces", default="12")
a = p.parse_args(); d = a.keep or tempfile.mkdtemp(prefix="allocprog-", dir=os.environ.get("TMPDIR")); bad = 0; lo, hi = map(int, a.seeds.split("-"))
def sh(cmd, **k): return subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=k.pop("timeout", 55), **k)
def cfile(n):
    c = os.path.join(d, n + ".c")
    if not os.path.exists(c):
        r = sh([a.elm, "make", "src/%s.fmn" % n, "--output=" + c, "--rc"], cwd=HERE, env=dict(os.environ, ELM_HOME=a.elm_home))
        if r.returncode: raise SystemExit(r.stdout + r.stderr)
    return c
def build(n, tag, cc, flags):
    e = os.path.join(d, n + "-" + tag)
    if not os.path.exists(e):
        r = sh([cc, "-std=c99", "-ffp-contract=off", "-w", *flags, cfile(n), "-o", e, "-lm", "-pthread"])
        if r.returncode: raise SystemExit(r.stderr[-1500:])
    return e
def run(e, w, *args): return sh((["setarch", "-R"] if "tsan" in e else []) + [e, *args], env=dict(os.environ, FMN_WORKERS=str(w)))
REPORT = re.compile(r"ThreadSanitizer|AddressSanitizer|LeakSanitizer|runtime error|RND|FMN_CHECK: ")
def wrong(r, code, out):
    e = r.stderr; w = []
    if r.returncode != code: w.append("exit %d" % r.returncode)
    if out is not None and r.stdout != out: w.append("stdout differs")
    if REPORT.search(e): w.append("report")
    m = re.search(r"objects checked, (\d+) bad, (\d+) live", e)
    if m and m.groups() != ("0", "0"): w.append(m.group(0))
    m = re.search(r"faults (\d+)", e)
    if m and m.group(1) != "0": w.append(m.group(0))
    m = re.search(r"FMN_STATS: allocs \d+ live (\d+)", e)
    if m and m.group(1) != "0": w.append(m.group(0))
    return "; ".join(w) + "\n" + e[-1500:] if w else ""
for f in a.flavours.split(","):
    cc, flags, ws = FL[f]; n = 0; fails = []
    ref = build("AllocMix", "ref", "gcc", ["-O2", "-DFMN_NO_POOL"])
    for s in range(lo, hi + 1):
        want = run(ref, 0, str(s), a.pieces)
        if want.returncode or not want.stdout.strip(): raise SystemExit("reference: " + want.stderr)
        for w in ws:
            x = wrong(run(build("AllocMix", f, cc, flags), w, str(s), a.pieces), 0, want.stdout); n += 1
            if x: fails.append("AllocMix seed %d, %d workers: %s" % (s, w, x))
    for w in ws:
        if w == 0: continue
        x = wrong(run(build("ExitMid", f, cc, flags), w), 7, ""); n += 1
        if x: fails.append("ExitMid, %d workers: %s" % (w, x))
    print("%s %s: %d runs, %d wrong" % ("FAIL" if fails else "ok  ", f, n, len(fails)), fails[0] if fails else "", flush=True); bad |= bool(fails)
sys.exit(bad)
