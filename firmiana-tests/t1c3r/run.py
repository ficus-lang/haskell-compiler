#!/usr/bin/env python3
"""T1c-3 review 2 (docs/notes/T1C-3-REVIEW.md): stress cases against the worker runtime of MT programs (runtime/fmn_mt_*.h).

Two kinds of case (CASES below):
  - a FINDING case shows one finding of the review: it is expected to go wrong on the reviewed runtime (acd001ad, bin/elmficMT4) in the
    way its `want` says (a ThreadSanitizer report, a hang, a wrong exit); the line says `REPRODUCED` or `not reproduced`. Once the
    finding is fixed the case must be clean: run with --fixed and every case is judged as a stress case;
  - a STRESS case must be clean: it ends in time, exit code and stdout equal the FMN_WORKERS=0 run of the same build, FMN_STATS live 0,
    no sanitizer report. A line says `ok` or `FAIL`.

Every program is compiled once (--rc), then built as o2 (gcc -O2), plain (the same without FMN_STATS: R3ExitBusy), tsan (-fsanitize=thread) and asan (ASan+UBSan, FMN_NO_POOL), each
also with random delays at the suspect points of the runtime (DELAY_POINTS: text edits of the generated C, each anchor must be found
exactly once; FMN_R3_DELAY=<max microseconds> turns them on, about one visit in four sleeps). Runs go one at a time under
systemd-run (MemoryMax=10G, no swap) with a time limit; a run that passes the limit is a hang (its process group is killed).

  python3 firmiana-tests/t1c3r/run.py --elm B --elm-home H [--runs 10] [--only a,b] [--fixed] [--no-tsan] [--no-asan] [--keep DIR]"""
import argparse, os, re, shutil, signal, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
NAME = "t1c3r"; AFTER = None             # firmiana-tests/t1c4/run.py: its own cases and checks in this loop
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--"]
FLAVOURS = {
    "o2": ["-O2", "-DFMN_STATS"],
    "plain": ["-O2"],                    # as the compiler builds a program: the end does not wait for a busy worker (S1), no live figure
    "tsan": ["-O1", "-g", "-fsanitize=thread", "-DFMN_STATS"],
    "asan": ["-O1", "-g", "-fsanitize=address,undefined", "-fno-sanitize-recover=undefined", "-DFMN_NO_POOL", "-DFMN_STATS"],
}
ENV = {"TZ": "UTC", "TSAN_OPTIONS": "halt_on_error=0 report_signal_unsafe=0", "ASAN_OPTIONS": "detect_leaks=1"}

DELAY_FN = r'''
/* T1c-3 review 2 (firmiana-tests/t1c3r/run.py): a random delay at a suspect point; FMN_R3_DELAY=<max microseconds>, 0 or unset: none */
#include <time.h>
#include <stdlib.h>
static int fmn_r3_max = -1;
static __thread unsigned fmn_r3_seed;
static void fmn_r3_delay(int point) {
  int m = __atomic_load_n(&fmn_r3_max, __ATOMIC_RELAXED);
  unsigned r;
  if (m < 0) { const char *s = getenv("FMN_R3_DELAY"); m = s != NULL ? atoi(s) : 0; if (m < 0) m = 0; __atomic_store_n(&fmn_r3_max, m, __ATOMIC_RELAXED); }
  if (m == 0) return;
  if (fmn_r3_seed == 0) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); fmn_r3_seed = (unsigned)t.tv_nsec ^ (unsigned)(size_t)&fmn_r3_seed ^ (unsigned)point; if (fmn_r3_seed == 0) fmn_r3_seed = 1; }
  r = (unsigned)rand_r(&fmn_r3_seed);
  if ((r & 3u) == 0) { struct timespec d; d.tv_sec = 0; d.tv_nsec = (long)((r >> 2) % (unsigned)m) * 1000L; nanosleep(&d, NULL); }
}
'''
# (name, anchor, replacement): the anchor is a piece of the generated C that must occur exactly once
DELAY_POINTS = [
    ("post: before the count and the inbox",
     "static void fmn_mt_post_to(uint32_t t, fmn_mt_item *it) {\n  fmn_mt_worker *w;\n",
     "static void fmn_mt_post_to(uint32_t t, fmn_mt_item *it) {\n  fmn_mt_worker *w;\n  fmn_r3_delay(1);\n"),
    ("post: between the count and the inbox",
     "  __atomic_add_fetch(&fmn_mt_busy_n, 1, __ATOMIC_ACQ_REL);         /* before it can be seen: the count never misses an item */\n",
     "  __atomic_add_fetch(&fmn_mt_busy_n, 1, __ATOMIC_ACQ_REL);         /* before it can be seen: the count never misses an item */\n  fmn_r3_delay(2);\n"),
    ("idle: between the count reaching zero and the wake of the loop",
     "          if (__atomic_sub_fetch(&fmn_mt_busy_n, 1, __ATOMIC_ACQ_REL) == 0) fmn_post(fmn_mt_nop, NULL);",
     "          { int z_; fmn_r3_delay(3); z_ = __atomic_sub_fetch(&fmn_mt_busy_n, 1, __ATOMIC_ACQ_REL) == 0; fmn_r3_delay(4); if (z_) fmn_post(fmn_mt_nop, NULL); }"),
    ("loop: between the busy test and the last drain",
     "    if (!fmn_loop_busy() && !fmn_mt_busy()) { if (fmn_loop_drain()) continue; break; }",
     "    if (!fmn_loop_busy() && !fmn_mt_busy()) { fmn_r3_delay(5); if (fmn_loop_drain()) continue; break; }"),
    ("worker: before it takes its inbox",
     "    it = w->head; w->head = w->tail = NULL;\n    pthread_mutex_unlock(&w->mu);\n",
     "    it = w->head; w->head = w->tail = NULL;\n    pthread_mutex_unlock(&w->mu);\n    fmn_r3_delay(6);\n"),
    ("items: before each delivery",
     "    fmn_mt_deliver(it);\n    free(it);\n",
     "    fmn_r3_delay(7);\n    fmn_mt_deliver(it);\n    free(it);\n"),
    ("end of a process: after the state is stored",
     "  __atomic_store_n(&c->state, state, __ATOMIC_RELEASE); c->waiting = 0;",
     "  __atomic_store_n(&c->state, state, __ATOMIC_RELEASE); fmn_r3_delay(8); c->waiting = 0;"),
    ("proxy: before its result is posted",
     "  FMN_RC_DROP(e.proxy);                                            /* the table's count (the queue holds one while it steps) */\n",
     "  FMN_RC_DROP(e.proxy);                                            /* the table's count (the queue holds one while it steps) */\n  fmn_r3_delay(9);\n"),
    ("bind hook: after the process is parked, before the post",
     "  it->t = task; FMN_RC_DUP(&p->h); it->p = &p->h; it->seq = p->seq;\n",
     "  it->t = task; FMN_RC_DUP(&p->h); it->p = &p->h; it->seq = p->seq;\n  fmn_r3_delay(10);\n"),
    ("lazy: a waiter between seeing FORCING and taking the mutex",
     "    pthread_mutex_lock(&fmn_mt_lazy_mu);                             /* T1c-3: park until the forcer's broadcast */\n",
     "    fmn_r3_delay(11);\n    pthread_mutex_lock(&fmn_mt_lazy_mu);                             /* T1c-3: park until the forcer's broadcast */\n"),
    ("lazy: a waiter between marking PARKED and waiting",
     "      if (st != FMN_MT_LAZY_PARKED) break;\n",
     "      if (st != FMN_MT_LAZY_PARKED) break;\n      fmn_r3_delay(12);\n"),
    ("lazy: the forcer before it stores VALUE",
     "      z->slot = v; z->h.nptr = isref ? 1 : 0;\n      if (__atomic_exchange_n(",
     "      z->slot = v; z->h.nptr = isref ? 1 : 0;\n      fmn_r3_delay(13);\n      if (__atomic_exchange_n("),
    ("stop: before and after the flag is set",
     "  __atomic_store_n(&fmn_mt_stop_flag, 1, __ATOMIC_RELEASE);\n",
     "  fmn_r3_delay(15); fmn_r3_delay(15); fmn_r3_delay(15); fmn_r3_delay(15);\n  __atomic_store_n(&fmn_mt_stop_flag, 1, __ATOMIC_RELEASE);\n  fmn_r3_delay(14);\n"),
]
LAZY_POINTS = {"lazy: a waiter between seeing FORCING and taking the mutex", "lazy: a waiter between marking PARKED and waiting", "lazy: the forcer before it stores VALUE"}

# name: finding (None: a stress case), want (how a finding shows), flavours, workers, limit (s), stdin feed, delays
CASES = [
    dict(name="R1PidDrop", finding="M1", want="tsan", flavours=["tsan", "o2", "asan"], workers=[4], limit=120,
         note="Process.Id crossed, last drop on the other thread: the home thread's local counts written there"),
    dict(name="R2PidKill", finding="M1", want="tsan", flavours=["tsan", "o2", "asan"], workers=[4], limit=120,
         note="Process.Id of an ended process moved (count 1), then killed from the other thread: plain counts on two threads"),
    dict(name="R3ExitWorker", finding="M2", want="hang", flavours=["o2"], workers=[2], limit=10, ref_code=7,
         note="Cli.exit on a worker: the loop thread is not woken, the workers spin"),
    dict(name="R3ExitBusy", finding="S1", want="slow", flavours=["plain"], workers=[2], limit=60, ref_code=5, slow=1.0, no_ref=True,
         note="the end of the program waits for a worker inside a long step (the join)"),
    dict(name="R4LazyCycle", finding="S2", want="hang", flavours=["o2"], workers=[2], limit=20, ref_code=1, any_order=True, err_has="its thunk forces itself",
         note="a cycle of Lazy forces over two threads: both park, no message (one thread: the reentrancy crash)"),
    dict(name="R11StrCache", finding="M3", want="crash", flavours=["o2", "tsan", "asan"], workers=[6], limit=120,
         note="the string index cache of fmn_ustring.h is one global: wrong offsets and a foreign count on workers"),
    dict(name="R12ExitParked", finding="S3", want="leak", flavours=["o2", "asan", "tsan"], workers=[4], limit=20, ref_code=4, hold=True, delays=True,
         note="the end while workers post bindings: what is posted after the loop's last turn is never run nor freed (live objects)"),
    dict(name="R5Term", finding=None, flavours=["o2", "tsan", "asan"], workers=[1, 2, 8], limit=120, delays=True),
    dict(name="R6KillAwait", finding=None, flavours=["o2", "tsan", "asan"], workers=[2, 8], limit=120, delays=True),
    dict(name="R7Posted", finding=None, flavours=["o2", "tsan", "asan"], workers=[2, 8], limit=120, delays=True, feed=True, any_out=True),
    dict(name="R8SchedFix", finding=None, flavours=["o2", "tsan", "asan"], workers=[0, 2, 8], limit=60, delays=True),
    dict(name="R9Crash", finding="S4", want="torn", flavours=["o2", "tsan", "asan"], workers=[2, 8], limit=60, ref_code=1, crash=True,
         note="a crash on a worker calls exit(1) beside live threads: stdout is flushed while another thread is inside a line"),
    dict(name="R10Churn", finding=None, flavours=["o2", "tsan", "asan"], workers=[2, 8], limit=180, delays=True),
    dict(name="R13Externs", finding=None, flavours=["o2", "tsan", "asan"], workers=[2, 6], limit=120),
    dict(name="R14Kernels", finding=None, flavours=["o2", "tsan", "asan"], workers=[6], limit=180),
    dict(name="R15CrashPipe", finding="S4", want="hang", flavours=["o2"], workers=[2, 8], limit=10, ref_code=1, feed="stuck", no_ref=True, slow=2.0,
         err_has="crash on a worker", note="a crash while another thread holds stdout, blocked on a full pipe: no bound on the wait"),
    dict(name="R16ExitPids", finding="RM1", want="tsan", flavours=["tsan", "o2", "asan"], workers=[2, 6], limit=120, ref_code=7,
         note="re-check of M1: Cli.exit while sleeping processes hold crossed ids: two workers drop them at the stop, plain counts on two threads"),
    dict(name="T1c3Lazy", finding=None, flavours=["o2", "tsan"], workers=[8], limit=120, delays=True, src="../t1c3/src"),
]


def inject(c, name):
    """the generated C with the delay points; the anchors that are missing or not unique"""
    bad = []
    for label, old, new in DELAY_POINTS:
        k = c.count(old)
        if k != 1:
            if label in LAZY_POINTS and k == 0 and "fmn_mt_lazy_mu" not in c: continue      # a program without Lazy
            bad.append("%s: anchor found %d times" % (label, k)); continue
        c = c.replace(old, new)
    mark = "#define FMN_MT 1\n"
    at = c.find(mark)
    if at < 0: bad.append("no #define FMN_MT 1 in the program"); return c, bad
    at += len(mark)
    return c[:at] + DELAY_FN + c[at:], bad


def late_headers(c):
    """S4: the system headers read after the exit macro (runtime/fmn_mt_exit.h) that were not read before it"""
    a, mark, b = c.partition("\n#define exit fmn_mt_exit\n")
    inc = lambda t: set(re.findall(r"^\s*#\s*include\s*<([^>]+)>", t, re.M))
    return ["no exit macro"] if not mark else sorted(inc(b) - inc(a))


def no_core():
    import resource
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))            # a crash is a result here, not a core file to keep


def execute(exe, env, limit, feed=False):
    """one run under the cap: (code or None for a hang, stdout, stderr, seconds). feed: True a slow producer on stdin, "hold" an open
    stdin that stays silent, "stuck" no stdin and a stdout that nobody reads"""
    t0 = time.time()
    p = subprocess.Popen(CAP + [exe], stdin=subprocess.PIPE if feed and feed != "stuck" else subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         bufsize=0,          # stdin unbuffered: nothing is left to flush into a closed pipe
                         env=dict(os.environ, **ENV, **env), start_new_session=True, preexec_fn=no_core)
    if feed == "stuck":
        try: p.wait(timeout=limit)
        except subprocess.TimeoutExpired: return _kill(p, exe, t0)
        secs = time.time() - t0
        return p.returncode, p.stdout.read().decode(errors="replace"), p.stderr.read().decode(errors="replace"), secs
    if feed == "hold":
        try: return (lambda oe: (p.returncode, oe[0].decode(errors="replace"), oe[1].decode(errors="replace"), time.time() - t0))(_collect(p, limit))
        except subprocess.TimeoutExpired: return _kill(p, exe, t0)
    if feed:                                                    # a slow producer on stdin: a line every 2 ms for at most 2 s, then EOF
        import threading
        def writer():
            try:
                for i in range(1000):
                    p.stdin.write(b"line %d\n" % i); p.stdin.flush(); time.sleep(0.002)
                    if p.poll() is not None: break
                p.stdin.close()
            except (BrokenPipeError, OSError, ValueError):
                pass
        threading.Thread(target=writer, daemon=True).start()
    try:
        out, err = p.communicate(timeout=limit) if not feed else _collect(p, limit)
        return p.returncode, out.decode(errors="replace"), err.decode(errors="replace"), time.time() - t0
    except subprocess.TimeoutExpired:
        return _kill(p, exe, t0)


def _kill(p, exe, t0):
    """a hang: the run's own process group goes"""
    try: os.killpg(p.pid, signal.SIGKILL)
    except ProcessLookupError: pass
    try: p.wait(timeout=10)
    except Exception: pass
    for f in (p.stdin, p.stdout, p.stderr):
        try:
            if f is not None: f.close()
        except Exception: pass
    return None, "", "", time.time() - t0


def _collect(p, limit):
    """communicate without closing a stdin that the writer thread owns"""
    import threading
    bufs = {}
    def rd(k, f): bufs[k] = f.read()
    ts = [threading.Thread(target=rd, args=(k, f), daemon=True) for k, f in (("o", p.stdout), ("e", p.stderr))]
    for t in ts: t.start()
    try: p.wait(timeout=limit)
    except subprocess.TimeoutExpired: raise
    for t in ts: t.join(10)
    return bufs.get("o", b""), bufs.get("e", b"")


def problems(case, flav, code, out, err, secs, ref, ref_code):
    """what is wrong with one run (empty: clean)"""
    why = []
    if code is None: return ["hang (no end in %d s)" % case["limit"]]
    k = err.count("WARNING: ThreadSanitizer")
    if k: why.append("ThreadSanitizer: %d reports (%s)" % (k, ", ".join(sorted(set(re.findall(r"WARNING: ThreadSanitizer: ([^(\n]+)", err))))))
    if "ERROR: AddressSanitizer" in err or "runtime error:" in err or "LeakSanitizer" in err:
        m = re.search(r"ERROR: AddressSanitizer: (\S+)", err)
        why.append("sanitizer: " + (m.group(1) if m else "report"))
    want_code = case.get("ref_code", ref_code)
    if code != want_code and not (k and code == 66): why.append("exit %d (want %s)" % (code, want_code))
    if code < 0: why.append("signal %d" % -code)
    if case.get("crash"):
        if "the mailbox belongs to another process" not in err: why.append("no crash message on stderr")
        if any(not re.match(r"^(domain \d+ line: \d+|update: .*)$", l) for l in out.splitlines()): why.append("a torn stdout line")
    elif case.get("any_order") and ref is not None:              # several domains log: the same lines in some order
        if sorted(out.splitlines()) != sorted(ref.splitlines()): why.append("stdout has other lines than the FMN_WORKERS=0 run")
    elif not case.get("any_out") and ref is not None and out != ref: why.append("stdout differs from the FMN_WORKERS=0 run")
    if case.get("err_has") and case["err_has"] not in err: why.append("stderr lacks %r" % case["err_has"])
    live = re.search(r"live (\d+)", err)
    if code == 0 and live and live.group(1) != "0": why.append("live " + live.group(1))
    if case.get("slow") and secs > case["slow"]: why.append("took %.1f s (it should end within %.1f s)" % (secs, case["slow"]))
    return why


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--runs", type=int, default=10); ap.add_argument("--only"); ap.add_argument("--fixed", action="store_true")
    ap.add_argument("--no-tsan", action="store_true"); ap.add_argument("--no-asan", action="store_true"); ap.add_argument("--keep")
    ap.add_argument("--delay", default="300")
    a = ap.parse_args()
    elm = os.path.abspath(a.elm)
    tmp = a.keep or tempfile.mkdtemp(dir=os.environ.get("CLAUDE_CODE_TMPDIR"))
    os.makedirs(tmp, exist_ok=True)
    proj = os.path.join(tmp, "p")
    if os.path.exists(proj): shutil.rmtree(proj)
    os.makedirs(os.path.join(proj, "src")); shutil.copy(os.path.join(HERE, "elm.json"), proj)
    cases = [c for c in CASES if not a.only or c["name"] in a.only.split(",")]
    for c in cases:
        shutil.copy(os.path.join(HERE, c.get("src", "src"), c["name"] + ".fmn"), os.path.join(proj, "src"))
    for m in sorted({m for c in cases for m in c.get("mods", [])}): shutil.copy(os.path.join(HERE, "src", m + ".fmn"), os.path.join(proj, "src"))
    skip = ({"tsan"} if a.no_tsan else set()) | ({"asan"} if a.no_asan else set())
    tot = dict(runs=0, ok=0, fail=0, repro=0, notrepro=0)

    def line(tag, what, detail=""):
        print("%-15s %s%s" % (tag, what, ("\n    " + detail.replace("\n", "\n    ")) if detail else "")); sys.stdout.flush()

    for case in cases:
        n = case["name"]; d = os.path.join(tmp, n); os.makedirs(d, exist_ok=True)
        csrc = os.path.join(d, "rc.c")
        env = dict(os.environ, ELM_HOME=a.elm_home); env.pop("FIRMIANA_MT", None); env.pop("FIRMIANA_HOME", None)
        p = subprocess.run(CAP + [elm, "make", "src/%s.fmn" % n, "--output=" + csrc, "--rc"], cwd=proj, env=env, capture_output=True)
        if p.returncode != 0 or not os.path.exists(csrc):
            line("FAIL", n + " compile", (p.stdout + p.stderr).decode()[-600:]); tot["fail"] += 1; continue
        text = open(csrc).read()
        if "#define FMN_MT 1\n" not in text[:2000]: line("FAIL", n + " is not an MT program"); tot["fail"] += 1; continue
        late = late_headers(text)
        if late: line("FAIL", n + ": a system header after `#define exit` that runtime/fmn_mt_exit.h does not name", ", ".join(late)); tot["fail"] += 1
        variants = [("", csrc)]
        if case.get("delays"):
            dtext, bad = inject(text, n)
            if bad: line("FAIL", n + " delay points", "\n".join(bad)); tot["fail"] += 1
            else:
                open(os.path.join(d, "rcd.c"), "w").write(dtext); variants.append(("+delays", os.path.join(d, "rcd.c")))
                if case.get("only_delays"): del variants[0]     # firmiana-tests/mtf1/review/run.py --gate
        finding = None if a.fixed else case["finding"]
        seen = []                                              # a finding case: how its runs went wrong
        clean_all = True
        for flav in case["flavours"]:
            if flav in skip: continue
            for vtag, src in variants:
                exe = os.path.join(d, flav + ("d" if vtag else ""))
                b = subprocess.run(CAP + ["gcc", "-std=c99", "-ffp-contract=off", "-w", *FLAVOURS[flav], src, *case.get("cc", []), "-o", exe, "-lm", "-pthread"], capture_output=True)
                if b.returncode != 0: line("FAIL", "%s build %s%s" % (n, flav, vtag), b.stderr.decode()[-600:]); tot["fail"] += 1; clean_all = False; continue
                ref = ref_code = None
                if not case.get("no_ref"):
                    ref_code, ref, ref_err, _ = execute(exe, {"FMN_WORKERS": "0"}, case["limit"], ("hold" if case.get("hold") else case.get("feed")))
                    w0 = problems(case, flav, ref_code, ref, ref_err, 0, None, ref_code)
                    if w0: line("FAIL", "%s %s%s FMN_WORKERS=0 (the reference run)" % (n, flav, vtag), "; ".join(w0) + "\n" + ref_err[-800:]); tot["fail"] += 1; clean_all = False; continue
                for w in case["workers"]:
                    runs = a.runs if flav in ("o2", "plain") else max(2, a.runs // 3)
                    if finding and case["want"] in ("hang", "slow"): runs = min(runs, 3)
                    bad_runs, first, kinds = 0, "", {}
                    for i in range(runs):
                        e = {"FMN_WORKERS": str(w)}
                        if vtag: e["FMN_R3_DELAY"] = a.delay
                        code, out, err, secs = execute(exe, e, case["limit"], ("hold" if case.get("hold") else case.get("feed")))
                        tot["runs"] += 1
                        why = problems(case, flav, code, out, err, secs, ref, ref_code)
                        if why:
                            bad_runs += 1
                            for y in why: kinds[y.split(":")[0].split(" (")[0]] = kinds.get(y.split(":")[0].split(" (")[0], 0) + 1
                            if not first:
                                first = "run %d: %s\n%s" % (i + 1, "; ".join(why), "\n".join(err.splitlines()[:30])[-1800:])
                                open(os.path.join(d, "first-%s%s-N%d.err" % (flav, "d" if vtag else "", w)), "w").write(err)
                    label = "%s %s%s N=%d: %d runs" % (n, flav, vtag, w, runs)
                    if bad_runs: clean_all = False; seen.append("%s%s N=%d: %d of %d runs (%s)" % (flav, vtag, w, bad_runs, runs, ", ".join("%s x%d" % kv for kv in sorted(kinds.items()))))
                    if finding is None:
                        if bad_runs: line("FAIL", label + ", %d wrong" % bad_runs, first); tot["fail"] += 1
                        else: line("ok", label); tot["ok"] += 1
                    elif bad_runs: line("  (finding)", label + ", %d wrong" % bad_runs, first if len(seen) == 1 else "")
                    else: line("  (finding)", label + ", all clean")
        if finding is not None:
            if seen: line("REPRODUCED", "%s [%s] %s" % (n, finding, case["note"]), "\n".join(seen)); tot["repro"] += 1
            else: line("not reproduced", "%s [%s] %s" % (n, finding, case["note"])); tot["notrepro"] += 1
    if AFTER:
        for ok, what, detail in AFTER(a, elm, proj, tmp, CAP):
            line("ok" if ok else "FAIL", what, "" if ok else detail); tot["ok" if ok else "fail"] += 1
    print("%s: %d runs; stress lines %d ok, %d failed; findings reproduced %d, not reproduced %d" % (NAME, tot["runs"], tot["ok"], tot["fail"], tot["repro"], tot["notrepro"]))
    if not a.keep: shutil.rmtree(tmp, ignore_errors=True)
    sys.exit(1 if tot["fail"] else 0)


if __name__ == "__main__":
    main()
