#!/usr/bin/env python3
"""T1c-4 review (docs/notes/T1C-4-REVIEW.md): cases against the posted calls of the user's C (runtime/fic_mt_call.h), the workers' stacks and
the classing of extern tasks. The program cases run in the loop of ficus-tests/t1c3r/run.py (O2, ThreadSanitizer, ASan+UBSan, random
delays; clean = ends in time, exit code and stdout of the FIC_WORKERS=0 run, live 0, no report) with the shims of ficus-tests/t1c4/shim.c;
checks.py holds what one compile or one run under a limit shows. The cases of the native GUI are in gui.py.

  python3 ficus-tests/t1c4r/run.py --elm B --elm-home H [--runs 10] [--only a,b] [--fixed] [--no-tsan] [--no-asan] [--keep DIR]"""
import importlib.util, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("t1c3r_run", os.path.join(HERE, "..", "t1c3r", "run.py"))
R = importlib.util.module_from_spec(spec); spec.loader.exec_module(R)
sys.path.insert(0, HERE)
import checks

ALL = ["o2", "tsan", "asan"]
SHIM = dict(finding=None, mods=["Util"], cc=["-I", os.path.join(HERE, "..", "..", "runtime"), os.path.join(HERE, "..", "t1c4", "shim.c")])
# three more delay points, of T1c-4's own text (the anchors must be found once, as t1c3r's)
R.DELAY_POINTS += [
    ("call: the entry on a worker, before the binding is made",
     "static FIC_UNUSED fic_ref fic_mt_call_task(fic_ref self) {\n",
     "static FIC_UNUSED fic_ref fic_mt_call_task(fic_ref self) {\n  fic_r3_delay(16);\n"),
    ("call: a proxy of a call, between the table and the queue",
     "  FIC_RC_DUP(q);\n  if (!(it->ok && fic_mt_call_later(q))) fic_sched_enqueue(q);",
     "  FIC_RC_DUP(q);\n  fic_r3_delay(17);\n  if (!(it->ok && fic_mt_call_later(q))) fic_sched_enqueue(q);"),
    ("cancel: on the loop thread, before the proxy is looked up",
     "  __atomic_sub_fetch(&fic_mt_cancels, 1, __ATOMIC_ACQ_REL);\n",
     "  fic_r3_delay(18);\n  __atomic_sub_fetch(&fic_mt_cancels, 1, __ATOMIC_ACQ_REL);\n"),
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
