#!/usr/bin/env python3
"""rev.py -- PT1-REV (docs/notes/PT-1-REVIEW.md): the reviewer's programs against the stride guard.

For each FILE.fmn: C with the pass and with FIRMIANA_NO_STRIDEGUARD=1; gcc ASan + UBSan (no pool, so every vector has its own red zone) of
both, and the pass once more with -DFMN_CHECK (every index of a fast loop and of a helper's copy tested again, also inside the capacity).
The outputs and exit codes must be equal and no sanitizer may speak. `-- EXPECT counter n` lines are compared with the FIRMIANA_KNOWN_STATS
counters (a counter not named must be absent), `-- TAKEN n` with the number of calls that take a fast loop.
With --more: tcc, --no-rc and (--wasm) wasm32 under wasmtime too.
--mt FILE.fmn: a program with worker threads: gcc -O2 with and without the pass, FMN_WORKERS 0 and 4 (4 runs), ThreadSanitizer and
ASan + UBSan + FMN_CHECK with the pass: one output. (No FMN_DROP_ALL there: with worker threads it stops ../mt.fmn too, pass off and with
the compiler before PT-1; see the review note.)

  python3 rev.py --elm BIN --elm-home DIR [--work DIR] [--env FIRMIANA_X=1] [--more] [--wasm] [--mt FILE.fmn] FILE.fmn ..
Exit status 1 when a check fails."""
import argparse, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "..", "range3r"))
import run as R  # noqa: E402

PRE = """#include <stdio.h>
static long rg_taken;
__attribute__((destructor)) static void rg_report(void) { fprintf(stderr, "TAKEN %ld\\n", rg_taken); }
"""


def counted(c):
    c, n = re.subn(r"^  if \(__builtin_expect\(rg_fast, 1\)\) \{(?=  /\* stride)", "  if (rg_fast && ++rg_taken) {", c, flags=re.M)
    at = re.search(r"^/\* c\d+ ", c, re.M).start()
    return c[:at] + PRE + c[at:], n


def one(a, work, path):
    name, src, bad = os.path.basename(path)[:-4], open(path).read(), []
    don, rc, msg = R.compile_c(a.elm, a.elm_home, work, name, "on", src, {"FIRMIANA_KNOWN_STATS": "1"})
    if rc: return ["compile: " + msg[-1500:]], ""
    doff, rc, m2 = R.compile_c(a.elm, a.elm_home, work, name, "off", src, {"FIRMIANA_NO_STRIDEGUARD": "1"})
    if rc: return ["compile (off): " + m2[-1500:]], ""
    got = {k: int(v) for k, v in re.findall(r'\("(stride-guard[^"]*)",(\d+)\)', msg)}
    text, n = counted(open(os.path.join(don, "main.c")).read())
    open(os.path.join(don, "taken.c"), "w").write(text)
    want = {k: int(v) for k, v in re.findall(r"^-- (?:WANT|EXPECT) (\S+) (\d+)$", src, re.M)}
    if want and want != got: bad.append("counters %s, wanted %s" % (got, want))
    legs = [("off-san", doff, "gcc", R.SAN), ("on-san", don, "gcc", R.SAN), ("on-check", don, "gcc", R.SAN + R.CHECK)]
    if a.more:
        dno, rc, m3 = R.compile_c(a.elm, a.elm_home, work, name, "norc", src, None, ("--no-rc",))
        if rc: bad.append("compile (--no-rc): " + m3[-600:])
        else: legs.append(("norc", dno, "gcc", ["-O2", "-w"]))
        legs += [("on-tcc", don, "tcc", ["-w"]), ("on-O3", don, "gcc", ["-O3", "-w"]), ("on-clang-san", don, "clang", R.SAN)]
    base, taken = None, None
    for tag, d, cc, flags in legs:
        p, err = R.build_run(d, tag, cc, flags)
        if err: bad.append(err); continue
        if base is None: base = p
        if tag == "on-san": taken = int((re.findall(r"^TAKEN (\d+)$", p.stderr, re.M) or ["-1"])[0])
        if p.returncode != base.returncode or p.stdout != base.stdout:
            bad.append("%s: exit %d (off: %d), output %s\n%s" % (tag, p.returncode, base.returncode, "equal" if p.stdout == base.stdout else "DIFFERS", p.stderr[-1200:]))
        elif "Sanitizer" in p.stderr or "runtime error" in p.stderr or "FMN_CHECK" in p.stderr: bad.append("%s: %s" % (tag, p.stderr[-1200:]))
    if a.wasm and base is not None:
        d, rc, m = R.compile_c(a.elm, a.elm_home, work, name, "wasm", src, None, ["--target=wasm"], "main.wasm")
        p = None if rc else subprocess.run(R.cap(300) + ["wasmtime", "main.wasm"], cwd=d, capture_output=True, text=True)
        if rc or p.returncode != base.returncode or p.stdout != base.stdout: bad.append("wasm: " + (m[-600:] if rc else "exit %d %s" % (p.returncode, p.stderr[-300:])))
    m = re.search(r"^-- TAKEN (\d+)$", src, re.M)
    if m and taken != int(m[1]): bad.append("%s calls took a fast loop, wanted %s" % (taken, m[1]))
    if base is not None and not base.stdout.strip(): bad.append("no output")
    return bad, "%d fast loops, taken %s, %s" % (n, taken, " ".join("%s=%d" % (k[13:] or "claims", v) for k, v in sorted(got.items())))


def threads(a, work, path):
    name, src, bad, want, runs = os.path.basename(path)[:-4], open(path).read(), [], None, 0
    ds = {}
    for tag, env in (("on", {}), ("off", {"FIRMIANA_NO_STRIDEGUARD": "1"})):
        shutil.rmtree(os.path.join(work, name + "-" + tag), ignore_errors=True)
        d, rc, msg = R.compile_c(a.elm, a.elm_home, work, name, tag, src, env)
        if rc: return ["compile: " + msg[-1500:]], ""
        ds[tag] = d
    c = open(os.path.join(ds["on"], "main.c")).read()
    n = len(re.findall(r"^  if \(__builtin_expect\(rg_fast, 1\)\) \{  /\* stride", c, re.M))
    if n < 3 or not re.search(r"define FMN_MT\b", c): bad.append("no fast loops, or no threads")
    for tag, d, flags, workers in (("O2", ds["off"], ["-O2", "-w"], ("0", "4")), ("O2", ds["on"], ["-O2", "-w"], ("0", "4", "4", "4", "4")),
                                   ("tsan", ds["on"], ["-O1", "-g", "-w", "-fsanitize=thread"], ("4", "4")), ("check", ds["on"], R.SAN + ["-DFMN_CHECK"], ("4", "4"))):
        p = subprocess.run(R.cap(600) + ["gcc", "-std=c99", "-ffp-contract=off"] + flags + ["main.c", "-o", tag, "-lm", "-lpthread"], cwd=d, capture_output=True, text=True)
        if p.returncode: bad.append("%s: %s" % (tag, p.stderr[-800:])); continue
        for w in workers:
            q = subprocess.run(R.cap(600) + ["./" + tag], cwd=d, capture_output=True, text=True, env=dict(os.environ, FMN_WORKERS=w, ASAN_OPTIONS="detect_leaks=0"))
            want = want or q.stdout; runs += 1
            if q.returncode or q.stdout != want or len(want) < 200 or "Sanitizer" in q.stderr or "FMN_CHECK:" in q.stderr:
                bad.append("%s (%s workers, %s): exit %d, output %s: %s" % (tag, w, os.path.basename(d), q.returncode, "equal" if q.stdout == want else "DIFFERS", q.stderr[-600:]))
    return bad, "%d fast loops, %d runs" % (n, runs)


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--mt", action="append", default=[])
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True); ap.add_argument("--work")
    ap.add_argument("--env", action="append", default=[]); ap.add_argument("--more", action="store_true"); ap.add_argument("--wasm", action="store_true"); ap.add_argument("files", nargs="*")
    a = ap.parse_args()
    work = a.work or tempfile.mkdtemp(prefix="pt1rev.")
    R.ENV.update(e.split("=", 1) for e in a.env)      # a switch of the compiler for every build, as FIRMIANA_HOIST_DISPATCH=1
    failed = 0
    for f in a.files:
        shutil.rmtree(os.path.join(work, os.path.basename(f)[:-4] + "-on"), ignore_errors=True)
        for t in ("off", "norc", "wasm"): shutil.rmtree(os.path.join(work, os.path.basename(f)[:-4] + "-" + t), ignore_errors=True)
        bad, note = one(a, work, f)
        print("%s %s: %s" % ("FAIL" if bad else "ok  ", os.path.basename(f), note))
        for b in bad: print("   " + b.replace("\n", "\n   "))
        failed += bool(bad)
    for f in a.mt:
        bad, note = threads(a, work, f)
        print("%s %s: %s" % ("FAIL" if bad else "ok  ", os.path.basename(f), note))
        for b in bad: print("   " + b.replace("\n", "\n   "))
        failed += bool(bad)
    if not a.work: shutil.rmtree(work, ignore_errors=True)
    print("review: %d programs, %d failed" % (len(a.files) + len(a.mt), failed))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
