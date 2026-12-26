#!/usr/bin/env python3
"""MT-F1 (docs/notes/MT-F1.md): await in an MT program without the home worker of the awaited process (runtime/fmn_mt_await.h).

The cases (src/F*.fmn) are judged by firmiana-tests/t1c3r/run.py's loop: O2, ThreadSanitizer, ASan+UBSan and FMN_CHECK (owner faults 0), each
number of workers, with and without the random delays (three more points here); exit code and stdout equal the FMN_WORKERS=0 run,
live 0, no report. Then the counter-proof: the order rule taken out of the generated C, F1Order must fail. Last, DROPALL-MT: -DFMN_DROP_ALL with
workers (dropall.py; alone: --only dropall).

  python3 firmiana-tests/mtf1/run.py --elm B --elm-home H [--runs 10] [--only a,b] [--no-tsan] [--no-asan] [--keep DIR]"""
import importlib.util, os, re, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import dropall
spec = importlib.util.spec_from_file_location("t1c3r_run", os.path.join(HERE, "..", "t1c3r", "run.py"))
R = importlib.util.module_from_spec(spec); spec.loader.exec_module(R)

R.FLAVOURS["check"] = ["-O1", "-DFMN_CHECK", "-DFMN_STATS"]
R.DELAY_POINTS = R.DELAY_POINTS + [
    ("await: before the push", "  n->p = p; n->from = fmn_mt_self;\n", "  n->p = p; n->from = fmn_mt_self;\n  fmn_r3_delay(16);\n"),
    ("await: the end is seen, before the waiter posts its wake", "  if (!fmn_mt_waiter_push(c, p)) fmn_mt_wake_post(",
     "  if (!fmn_mt_waiter_push(c, p)) fmn_r3_delay(17), fmn_mt_wake_post("),
    ("end: the list is closed, before the waiters are woken", "  while (n != NULL) { fmn_mt_waiter *next = n->next; n->next = first;",
     "  fmn_r3_delay(18);\n  while (n != NULL) { fmn_mt_waiter *next = n->next; n->next = first;"),
]
RULE = "  if (!fmn_mt_waiter_push(c, p)) fmn_mt_wake_post(c, p, fmn_mt_self);   /* the order rule */\n"
NO_RULE = "  if (!fmn_mt_waiter_push(c, p)) { FMN_RC_DROP(p); FMN_RC_DUP(c->exitv); return fmn_w_p(fmn_task_succeed(fmn_w_p(c->exitv), 1)); }\n"

problems = R.problems
def with_owner(case, flav, code, out, err, secs, ref, ref_code):
    why = problems(case, flav, code, out, err, secs, ref, ref_code)
    if flav == "check" and code == 0:
        m = re.search(r"FMN_CHECK owner: checks (\d+) faults (\d+)", err)
        if not m: why.append("no FMN_CHECK owner line")
        elif m.group(2) != "0": why.append("owner faults " + m.group(2))
    return why
R.problems = with_owner


def no_rule(a, elm, proj, tmp, cap):
    """F1Order with the order rule taken out: the runs that go wrong, of 5 each at 2 and 8 workers"""
    src = os.path.join(tmp, "F1Order", "rc.c")
    if not os.path.exists(src): return
    text = open(src).read(); what = "F1Order without the order rule must fail"
    if text.count(RULE) != 1: yield False, what, "the rule's line was found %d times" % text.count(RULE); return
    bad = os.path.join(tmp, "F1Order", "norule"); open(bad + ".c", "w").write(text.replace(RULE, NO_RULE))
    b = subprocess.run(cap + ["gcc", "-std=c99", "-ffp-contract=off", "-w", *R.FLAVOURS["o2"], bad + ".c", "-o", bad, "-lm", "-pthread"], capture_output=True)
    if b.returncode != 0: yield False, what, b.stderr.decode()[-600:]; return
    ref = R.execute(bad, {"FMN_WORKERS": "0"}, 60)[1]
    for w in (2, 8):
        outs = [R.execute(bad, {"FMN_WORKERS": str(w)}, 60) for _ in range(5)]
        k = sum(o[0] == 0 and o[1] != ref for o in outs)
        yield k > 0, "%s: N=%d, %d of 5 runs found a message missing" % (what, w, k), outs[0][1][-300:]


def after(a, elm, proj, tmp, cap):
    yield from no_rule(a, elm, proj, tmp, cap)
    if not a.only or "dropall" in a.only.split(","): yield from dropall.cases(R, elm, a.elm_home, proj, tmp, cap)


ALL = ["o2", "tsan", "asan", "check"]
R.HERE = HERE; R.NAME = "mtf1"; R.AFTER = after
R.CASES = [dict(dict(finding=None, flavours=ALL, workers=[1, 2, 8, 16], limit=120), **c) for c in [
    dict(name="F1Order", delays=True),
    dict(name="F2Race", delays=True),
    dict(name="F3Many", delays=True),
    dict(name="F4Kill", delays=True),
    dict(name="F5Left"),
    dict(name="F6Busy", flavours=["o2"]),
    dict(name="F7Wake", workers=[1]),
    dict(name="F8Reuse", workers=[2, 8]),      # REUSE2-REV: nested patterns on a tree shared by 8 workers and the parent (docs/notes/REUSE-2-REVIEW.md)
]]
if __name__ == "__main__":
    R.main()
