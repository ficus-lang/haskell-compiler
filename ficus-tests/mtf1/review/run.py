#!/usr/bin/env python3
"""MT-F1 review (docs/notes/MT-F1-REVIEW.md): the reviewer's cases against runtime/fic_mt_await.h, judged by ficus-tests/mtf1/run.py's loop:
exit code and stdout equal the FIC_WORKERS=0 run, live 0, no sanitizer report, FIC_CHECK owner faults 0, with and without random delays
(two more points here: between the exit value, the state and the closed list).

The runs are not capped one by one: put one scope around the whole loop:
  systemd-run --user --scope -p MemoryMax=10G -p MemorySwapMax=0 -- timeout 3000 \\
    python3 ficus-tests/mtf1/review/run.py --elm B --elm-home H [--runs 10] [--only a,b] [--keep DIR]"""
import importlib.util, os
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("mtf1_run", os.path.join(HERE, "..", "run.py"))
F = importlib.util.module_from_spec(spec); spec.loader.exec_module(F)
R = F.R
R.CAP = []
R.DELAY_POINTS = R.DELAY_POINTS + [
    ("end: the exit value is written, before the state", "  __atomic_store_n(&c->state, state, __ATOMIC_RELEASE);", "  fic_r3_delay(19); __atomic_store_n(&c->state, state, __ATOMIC_RELEASE);"),
    ("end: before the list is closed", "  (void)w; fic_mt_waiters_close(c);", "  (void)w; fic_r3_delay(20); fic_mt_waiters_close(c);"),
]
# not FIC_CHECK: a Process.kill of an Elm process of another domain on the same thread drops its root and stack without FIC_MT_DOM_PUSH_OF
# (fic_sched_bind, FIC_BIND_KILL): owner faults that are only the check's own book-keeping, on 921cf155 too
NOCHECK = ["o2", "tsan", "asan"]
R.HERE = HERE; R.NAME = "mtf1rev"; R.AFTER = None
R.CASES = [dict(dict(finding=None, flavours=F.ALL, workers=[1, 2, 8, 16], limit=180, delays=True, mods=["VLib"]), **c) for c in [
    dict(name="V1Chain"),
    dict(name="V2E2Kill", flavours=NOCHECK),
    dict(name="V3Graph"),
    dict(name="V4Pending"),
    dict(name="V5Exit", ref_code=7),
    dict(name="V6Stale"),
    dict(name="V7Flood"),
    dict(name="V8WakeKill", flavours=NOCHECK),
]]
if __name__ == "__main__":
    R.main()
