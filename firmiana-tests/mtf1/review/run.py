#!/usr/bin/env python3
"""MT-F1 review (docs/notes/MT-F1-REVIEW.md): the reviewer's cases against runtime/fmn_mt_await.h, judged by firmiana-tests/mtf1/run.py's loop:
exit code and stdout equal the FMN_WORKERS=0 run, live 0, no sanitizer report, FMN_CHECK owner faults 0, with and without random delays
(two more points here: between the exit value, the state and the closed list).

The runs are not capped one by one: put one scope around the whole loop:
  systemd-run --user --scope -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 3000 \\
    python3 firmiana-tests/mtf1/review/run.py --elm B --elm-home H [--runs 10] [--only a,b] [--keep DIR] [--gate]

--gate (the gate step mtf1): the builds with delays only, at 2 and 8 workers, TSan and ASan for the cases of GATE_SAN only."""
import importlib.util, os, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("mtf1_run", os.path.join(HERE, "..", "run.py"))
F = importlib.util.module_from_spec(spec); spec.loader.exec_module(F)
R = F.R
R.CAP = []
R.DELAY_POINTS = R.DELAY_POINTS + [
    ("end: the exit value is written, before the state", "  __atomic_store_n(&c->state, state, __ATOMIC_RELEASE);", "  fmn_r3_delay(19); __atomic_store_n(&c->state, state, __ATOMIC_RELEASE);"),
    ("end: before the list is closed", "  (void)w; fmn_mt_waiters_close(c);", "  (void)w; fmn_r3_delay(20); fmn_mt_waiters_close(c);"),
]

# foreign cells (MT-F1b): a cell that never crossed, freed on another thread, goes on that thread's class list and is adopted by its pool.
# The free of the generated C is made to count them; each case runs as it is (0 cells) and with the mailbox left behind by its kill,
# as before MT-F1b (cells are found: the check can see them)
PUT = "  if (c - 2u <= FMN_MAX_CLASS - 2u) {\n    *(void **)o = fmn_free_list[c]; fmn_free_list[c] = o;\n"
PUT_SEEN = PUT.replace("{\n", "{\n    if (FMN_SLAB_OF(o)->owner != fmn_heap_self) fprintf(stderr, \"FOREIGN cell, tag %x\\n\", (unsigned)((fmn_hdr *)o)->tag);\n", 1)
EKILL = "q->root = fmn_none(); q->stack = fmn_none(); q->mbox = fmn_none(); q->mtail = NULL;\n  FMN_RC_DROP(root); FMN_RC_DROP(stack); FMN_RC_DROP(mbox);\n"
BKILL = "    if (q != p && q->mbox != FMN_NONE) {"
FOREIGN = [("V8WakeKill", EKILL, "(void)mbox; q->root = fmn_none(); q->stack = fmn_none();\n  FMN_RC_DROP(root); FMN_RC_DROP(stack);\n"),
           ("V9SelfKill", None, None),
           ("V10SameKill", BKILL, "    if (0) {")]


def foreign(a, elm, proj, tmp, cap):
    for name, new, old in FOREIGN:
        src = os.path.join(tmp, name, "rc.c")
        if not os.path.exists(src): continue
        text = open(src).read()
        for tag, edits in [("", [(PUT, PUT_SEEN)])] + ([("old", [(PUT, PUT_SEEN), (new, old)])] if new else []):
            what = "%s: foreign cells%s" % (name, ", the mailbox left behind (must find some)" if tag else "")
            bad = [x for x, _ in edits if text.count(x) != 1]
            if bad: yield False, what, "not found exactly once: " + bad[0]; continue
            t = text
            for x, y in edits: t = t.replace(x, y)
            exe = os.path.join(tmp, name, "foreign" + tag); open(exe + ".c", "w").write(t)
            b = subprocess.run(cap + ["gcc", "-std=c99", "-ffp-contract=off", "-w", "-O1", "-DFMN_STATS", exe + ".c", "-o", exe, "-lm", "-pthread"], capture_output=True)
            if b.returncode != 0: yield False, what, b.stderr.decode()[-600:]; continue
            counts, wrong = [], []
            for w in (2, 8):
                for _ in range(3):
                    code, _, err, _ = R.execute(exe, {"FMN_WORKERS": str(w)}, 60)
                    counts.append(err.count("FOREIGN cell"))
                    if code != 0: wrong.append("N=%d: exit %s" % (w, code))
            yield not wrong and (sum(counts) > 0 if tag else sum(counts) == 0), "%s: %s (3 runs at N=2, 3 at N=8)" % (what, counts), "; ".join(wrong)


R.HERE = HERE; R.NAME = "mtf1rev"; R.AFTER = foreign
R.CASES = [dict(dict(finding=None, flavours=F.ALL, workers=[1, 2, 8, 16], limit=180, delays=True, mods=["VLib"]), **c) for c in [
    dict(name="V1Chain"),
    dict(name="V2E2Kill"),
    dict(name="V3Graph"),
    dict(name="V4Pending"),
    dict(name="V5Exit", ref_code=7),
    dict(name="V6Stale"),
    dict(name="V7Flood"),
    dict(name="V8WakeKill"),
    dict(name="V9SelfKill"),
    dict(name="V10SameKill"),
]]
GATE_SAN = ["V1Chain", "V2E2Kill", "V8WakeKill", "V9SelfKill", "V10SameKill"]
if __name__ == "__main__":
    if "--gate" in sys.argv:
        sys.argv.remove("--gate")
        for c in R.CASES: c.update(workers=[2, 8], only_delays=True, flavours=F.ALL if c["name"] in GATE_SAN else ["o2", "check"])
    R.main()
