#!/usr/bin/env python3
"""T1c-4 review (docs/notes/T1C-4-REVIEW.md): cases against the posted calls of the user's C (runtime/fmn_mt_call.h), the workers' stacks and
the classing of extern tasks. The program cases run in the loop of firmiana-tests/t1c3r/run.py (O2, ThreadSanitizer, ASan+UBSan, random
delays; clean = ends in time, exit code and stdout of the FMN_WORKERS=0 run, live 0, no report) with the shims of firmiana-tests/t1c4/shim.c;
checks.py holds what one compile or one run under a limit shows. The cases of the native GUI are in gui.py.

  python3 firmiana-tests/t1c4r/run.py --elm B --elm-home H [--runs 10] [--only a,b] [--fixed] [--no-tsan] [--no-asan] [--keep DIR]"""
import importlib.util, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("t1c3r_run", os.path.join(HERE, "..", "t1c3r", "run.py"))
R = importlib.util.module_from_spec(spec); spec.loader.exec_module(R)
sys.path.insert(0, HERE)
import checks

ALL = ["o2", "tsan", "asan"]
SHIM = dict(finding=None, mods=["Util"], cc=["-I", os.path.join(HERE, "..", "..", "runtime"), os.path.join(HERE, "..", "t1c4", "shim.c")])
# more delay points, of T1c-4's own text (the anchors must be found once, as t1c3r's): the runtime from elmficMT8 on
R.DELAY_POINTS += [
    ("call: the entry on a worker, before the binding is made",
     "static FMN_UNUSED fmn_ref fmn_mt_call_task(fmn_ref self) {\n",
     "static FMN_UNUSED fmn_ref fmn_mt_call_task(fmn_ref self) {\n  fmn_r3_delay(16);\n"),
    ("call: a proxy, between the table and the queue",
     "  FMN_RC_DUP(q);\n  fmn_sched_enqueue(q);                                            /* queued",
     "  FMN_RC_DUP(q);\n  fmn_r3_delay(17);\n  fmn_sched_enqueue(q);                                            /* queued"),
    ("cancel: on the loop thread, before the proxy is looked up",
     "  for (i = 0; i < fmn_mt_nproxy; i++) if (fmn_mt_px[i].p == (fmn_ref)it->key",
     "  fmn_r3_delay(18);\n  for (i = 0; i < fmn_mt_nproxy; i++) if (fmn_mt_px[i].p == (fmn_ref)it->key"),
    ("claim: a proxy's first step, before the claim",
     "  int32_t want = FMN_MT_WAITING;\n",
     "  int32_t want = FMN_MT_WAITING;\n  fmn_r3_delay(19);\n"),
    ("claim: between the claim and the call",
     "  if (s->iscall) return fmn_ap1(s->what, 0u, u);\n",
     "  fmn_r3_delay(20);\n  if (s->iscall) return fmn_ap1(s->what, 0u, u);\n"),
    ("claim: the kill, before its mark",
     "  __atomic_store_n(&p->posted, FMN_MT_CANCELLED, __ATOMIC_RELEASE);",
     "  fmn_r3_delay(21);\n    __atomic_store_n(&p->posted, FMN_MT_CANCELLED, __ATOMIC_RELEASE);"),
]
R.HERE = HERE; R.NAME = "t1c4r"; R.AFTER = checks.check
R.CASES = [dict(SHIM, **c) for c in [
    dict(name="X1Storm", flavours=ALL, workers=[1, 2, 8], limit=120, delays=True),
    dict(name="X2ExitStorm", flavours=ALL, workers=[2, 8], limit=30, delays=True, no_ref=True, ref_code=7, any_out=True),
    dict(name="X3LazyCall", flavours=ALL, workers=[2, 8], limit=60, any_order=True, delays=True),
    dict(name="X5Class", flavours=ALL, workers=[1, 4], limit=30, any_order=True),
]]
if __name__ == "__main__":
    R.main()
