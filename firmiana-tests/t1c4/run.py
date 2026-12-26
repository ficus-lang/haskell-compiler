#!/usr/bin/env python3
"""T1c-4 (docs/notes/T1C-4.md): the user's synchronous extern tasks in a program with workers (runtime/fmn_mt_call.h), the stack of a
worker, the bounded exit of fmn_ffi_impl.h, the notes of the targets with one thread, and the allocation site counters of an MT program.

The program cases (src/C*.fmn with shim.c) are judged by firmiana-tests/t1c3r/run.py's loop: each flavour (O2, ThreadSanitizer, ASan+UBSan)
and number of workers, with and without the random delays; exit code and stdout equal the FMN_WORKERS=0 run, live 0, no report.

  python3 firmiana-tests/t1c4/run.py --elm B --elm-home H [--runs 10] [--only a,b] [--no-tsan] [--no-asan] [--keep DIR]"""
import importlib.util, os, sys
HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("t1c3r_run", os.path.join(HERE, "..", "t1c3r", "run.py"))
R = importlib.util.module_from_spec(spec); spec.loader.exec_module(R)
sys.path.insert(0, HERE)
import targets

ALL = ["o2", "tsan", "asan"]
SHIM = dict(finding=None, mods=["Util"], cc=["-I", os.path.join(HERE, "..", "..", "runtime"), os.path.join(HERE, "shim.c")])
R.HERE = HERE; R.NAME = "t1c4"; R.AFTER = targets.check
R.CASES = [dict(SHIM, **c) for c in [
    dict(name="C1Hand", flavours=ALL, workers=[1, 2, 8], limit=120, delays=True),
    dict(name="C2GoesOn", flavours=ALL, workers=[1, 2, 8], limit=60),
    dict(name="C3Kill", flavours=ALL, workers=[2, 4], limit=60, delays=True),
    dict(name="C4Exit", flavours=ALL, workers=[2, 4], limit=20, no_ref=True, ref_code=3, slow=8.0),
    dict(name="C5End", flavours=ALL, workers=[1, 2, 8], limit=60, any_order=True, delays=True),
    dict(name="C6Deep", flavours=["o2"], workers=[1, 4], limit=60, cc=[]),
    dict(name="C7FfiPipe", flavours=["o2"], workers=[2, 8], limit=10, no_ref=True, ref_code=1, feed="stuck", slow=2.0, err_has="string too long"),
]]
if __name__ == "__main__":
    R.main()
