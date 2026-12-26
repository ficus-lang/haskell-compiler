#!/usr/bin/env python3
"""MT-F2 (docs/notes/MT-F2.md): the shared queue of processes that have not started (runtime/fmn_mt_shared.h).

The cases (src/S*.fmn) are judged by firmiana-tests/t1c3r/run.py's loop: O2, ThreadSanitizer, ASan+UBSan and FMN_CHECK (owner faults 0) at 1, 2, 8 and
16 workers, with and without random delays (six more points here); exit code and stdout equal the FMN_WORKERS=0 run, live 0, no report.
Then, on the generated C with counters put in: the cases do reach the new paths (items kept for unstarted processes, kills among them, processes
that never start), the servers of S7Servers are spread evenly; and the counter-proofs: without the balance rule they are not, without the
fairness rule S6Fair never ends, without the kept list a message is lost. Last, every case with the off switch (FMN_MT_PIN=1), and on one worker with
the queue (FMN_MT_PIN=0; by default one worker does not use it).

  python3 firmiana-tests/mtf2/run.py --elm B --elm-home H [--runs 10] [--only a,b] [--no-tsan] [--no-asan] [--keep DIR]"""
import importlib.util, os, re, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("mtf1_run", os.path.join(HERE, "..", "mtf1", "run.py"))
sys.path.insert(0, os.path.join(HERE, "..", "mtf1"))
F1 = importlib.util.module_from_spec(spec); spec.loader.exec_module(F1)      # its loop, FMN_CHECK flavour, owner check and await delays
R = F1.R

R.DELAY_POINTS = R.DELAY_POINTS + [
    ("shared: a sender has seen no home, before the mutex", "  if (FMN_MT_HOME(c) == FMN_MT_UNSTARTED && fmn_mt_sh_pend(c, it)) return;\n",
     "  if (FMN_MT_HOME(c) == FMN_MT_UNSTARTED && (fmn_r3_delay(20), fmn_mt_sh_pend(c, it))) return;\n"),
    ("shared: a spawn is in the queue, before it looks for an idle worker", "  pthread_mutex_unlock(&fmn_mt_sh.mu);\n  fmn_mt_sh_poke();\n",
     "  pthread_mutex_unlock(&fmn_mt_sh.mu);\n  fmn_r3_delay(21);\n  fmn_mt_sh_poke();\n"),
    ("shared: a poke has claimed the mark, before the signal", "    __atomic_sub_fetch(&fmn_mt_sh.idle, 1, __ATOMIC_SEQ_CST);\n    pthread_mutex_lock(&w->mu);\n",
     "    __atomic_sub_fetch(&fmn_mt_sh.idle, 1, __ATOMIC_SEQ_CST);\n    fmn_r3_delay(22);\n    pthread_mutex_lock(&w->mu);\n"),
    ("shared: a worker is marked idle, before it looks at the queue", "  if (__atomic_load_n(&fmn_mt_sh.n, __ATOMIC_SEQ_CST) == 0) return 0;\n",
     "  fmn_r3_delay(23);\n  if (__atomic_load_n(&fmn_mt_sh.n, __ATOMIC_SEQ_CST) == 0) return 0;\n"),
    ("shared: a worker is awake, before it takes back the mark", "    fmn_mt_sh_awake(w);\n", "    fmn_r3_delay(24);\n    fmn_mt_sh_awake(w);\n"),
    ("shared: the home is set, before the process is made", "  if ((it != NULL || fmn_rq_len != 0) && fmn_mt_sh_waits()) fmn_mt_sh_poke();\n",
     "  if ((it != NULL || fmn_rq_len != 0) && fmn_mt_sh_waits()) fmn_mt_sh_poke();\n  if (it != NULL) fmn_r3_delay(25);\n"),
]
KEPT = "    s->key = it;\n"
TAKEN = "    w->ran = 0;\n  } else it = NULL;\n"
NEVER = "    fmn_mt_sh.head = s->next;\n"
END = "  fmn_mt_sh.tail = NULL; fmn_mt_sh.n = 0; fmn_mt_sh.idle = fmn_mt_sh.waking = 0;\n"
COUNT = [
    ("static int fmn_mt_sh_on; ", "static size_t zk, zd, zn, zh[256];\nstatic int fmn_mt_sh_on; "),
    (KEPT, KEPT + "    zk++; if (it->kind == FMN_MI_KILL) zd++;\n"),
    (TAKEN, "    zh[fmn_mt_self]++;\n" + TAKEN),
    (NEVER, NEVER + "    zn++;\n"),
    (END, END + '  { size_t i, m = 0; for (i = 0; i < 256; i++) if (zh[i] > m) m = zh[i];\n    fprintf(stderr, "MTF2 kept %zu kills %zu never %zu most %zu\\n", zk, zd, zn, m); }\n'),
]
NO_BALANCE = ("  if (live == 0) return 0;\n", "  return 0;\n")
NO_FAIR = ("if (fmn_rq_len != 0 && w->ran < FMN_MT_BUDGET)", "if (fmn_rq_len != 0)")
NO_KEPT = ("      fmn_mt_run_items(kept, 0); ", "      while (kept != NULL) { fmn_mt_item *n = kept->next; fmn_mt_item_drop(kept); kept = n; }")


def variant(tmp, cap, case, tag, edits):
    """the generated C of the case with edits, built; (exe or None, why)"""
    src = os.path.join(tmp, case, "rc.c")
    if not os.path.exists(src): return None, None
    text = open(src).read()
    for a, b in edits:
        if text.count(a) != 1: return None, "%r found %d times" % (a, text.count(a))
        text = text.replace(a, b)
    exe = os.path.join(tmp, case, tag); open(exe + ".c", "w").write(text)
    b = subprocess.run(cap + ["gcc", "-std=c99", "-ffp-contract=off", "-w", *R.FLAVOURS["o2"], exe + ".c", "-o", exe, "-lm", "-pthread"], capture_output=True)
    return (exe, None) if b.returncode == 0 else (None, b.stderr.decode()[-600:])


def counted(exe, w, n):
    """per run: (kept, kills kept, never started, most processes of one worker)"""
    out = []
    for _ in range(n):
        m = re.search(r"MTF2 kept (\d+) kills (\d+) never (\d+) most (\d+)", R.execute(exe, {"FMN_WORKERS": str(w)}, 60)[2])
        out.append(tuple(int(x) for x in m.groups()) if m else (0, 0, 0, 0))
    return out


def after(a, elm, proj, tmp, cap):
    for case, w, col, what in (("S2Kill", 2, 1, "kills kept for processes that have not started"), ("S5Order", 2, 0, "messages kept for processes that have not started"),
                               ("S4Shutdown", 8, 2, "processes that never start")):
        exe, why = variant(tmp, cap, case, "count", COUNT)
        if why: yield False, case + " with counters", why
        if exe:
            r = [x[col] for x in counted(exe, w, 5)]
            yield min(r) > 0, "%s N=%d: %s, 5 runs: %s" % (case, w, what, r), "a run did not reach the path"
    most = {}
    for tag, more in (("count", []), ("nobalance", [NO_BALANCE])):
        exe, why = variant(tmp, cap, "S7Servers", tag, COUNT + more)
        if why: yield False, "S7Servers " + tag, why
        if exe: most[tag] = sorted(x[3] for x in counted(exe, 8, 9))
    if len(most) == 2:         # 65 processes on 8 workers: 9 at best; the grace is a time, so a busy machine may spoil a run
        yield most["count"][4] <= 16, "S7Servers N=8: most processes at home on one worker, 9 runs: %s" % most["count"], "the servers are not spread"
        yield most["nobalance"][4] > most["count"][4], "S7Servers without the balance rule is worse: %s" % most["nobalance"], "the rule makes no difference"
    exe, why = variant(tmp, cap, "S6Fair", "nofair", [NO_FAIR])
    if why: yield False, "S6Fair without the fairness rule", why
    if exe: yield R.execute(exe, {"FMN_WORKERS": "1", "FMN_MT_PIN": "0"}, 5)[0] is None, "S6Fair N=1 without the fairness rule must hang", "it ended"
    exe, why = variant(tmp, cap, "S5Order", "nokept", [NO_KEPT])
    if why: yield False, "S5Order without the kept items", why
    if exe:
        bad = [R.execute(exe, {"FMN_WORKERS": "2"}, 5)[0:2] for _ in range(3)]
        yield all(c is None or "True,Done True,Done True,Done True,Done True,Done True,Done True,Done True,Done True,Done True" not in o for c, o in bad), \
            "S5Order N=2 without the kept items must lose messages", str(bad)[:300]
    for c in R.CASES:
        for flav, pin, ws, what in (("o2", "1", (1, 2, 8, 16), "the off switch"), ("o2", "0", (1, 1, 1), "one worker with the queue"),
                                    ("tsand", "0", (1, 1), "one worker with the queue"), ("asand", "0", (1, 1), "one worker with the queue")):
            exe = os.path.join(tmp, c["name"], flav)
            if not os.path.exists(exe): continue
            ref = R.execute(exe, {"FMN_WORKERS": "0"}, 60)
            runs = [R.execute(exe, {"FMN_WORKERS": str(w), "FMN_MT_PIN": pin, "FMN_R3_DELAY": "300"}, 60) for w in ws]
            yield all(r[:2] == ref[:2] and "live 0" in r[2] and "Sanitizer" not in r[2] and "runtime error" not in r[2] for r in runs), \
                "%s %s FMN_MT_PIN=%s (%s), N=%s" % (c["name"], flav, pin, what, ", ".join(map(str, ws))), str([(r[0], r[1][:80], r[2][:400]) for r in runs])


R.HERE = HERE; R.NAME = "mtf2"; R.AFTER = after
R.CASES = [dict(finding=None, flavours=F1.ALL, workers=[1, 2, 8, 16], limit=120, delays=True, name=n) for n in
           ("S1Spawn", "S2Kill", "S3Await", "S5Order", "S6Fair", "S7Servers")] + \
          [dict(finding=None, flavours=F1.ALL, workers=[1, 2, 8, 16], limit=60, delays=True, name="S4Shutdown", ref_code=7)]
if __name__ == "__main__":
    R.main()
