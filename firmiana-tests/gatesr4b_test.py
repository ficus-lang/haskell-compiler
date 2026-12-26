#!/usr/bin/env python3
"""gatesr4b_test.py -- proofs of the GATES-R4b changes without a compiler: goldens.py, eco/run.py and xfail.py on made-up results,
and gateverdict.py on made-up logs of the three new steps.  python3 firmiana-tests/gatesr4b_test.py"""
import contextlib, io, json, os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE); sys.path.insert(0, os.path.join(HERE, "eco"))
import goldens, xfail, run as eco      # noqa: E402
from gatesr4a_test import verdict      # noqa: E402

fails = 0


def check(label, got, want):
    global fails
    if got != want: fails += 1
    print("%-4s %-48s %s" % ("ok" if got == want else "FAIL", label, got))


def gold(results, differs=(), cannot=()):
    lines, ok = goldens.judge(results, [list(r) for r in differs], [list(r) for r in cannot])
    return "pass" if ok else "fail"


def main():
    same, diff = ("out", "a: 1\n", "a: 1\n"), ("out", "a: 1\n", "a: 2\n")
    row = ("x/p", "1", "a: 1", "a: 2", "L1", "-")
    check("goldens: equal", gold({"x/p": same}), "pass")
    check("goldens: unlisted difference", gold({"x/p": diff}), "fail")
    check("goldens: listed difference", gold({"x/p": diff}, [row]), "pass")
    check("goldens: listed, no longer differs", gold({"x/p": same}, [row]), "fail")
    check("goldens: listed with another value", gold({"x/p": diff}, [row[:2] + ("a: 3",) + row[3:]]), "fail")
    check("goldens: number default without Elm's type", gold({"x/p": diff}, [row[:4] + ("number default", "-")]), "fail")
    check("goldens: Elm cannot run, unlisted", gold({"x/p": ("error", "no")}), "fail")
    check("goldens: Elm cannot run, listed", gold({"x/p": ("error", "no")}, cannot=[("x/p", "why", "none")]), "pass")
    check("goldens: listed as cannot, Elm runs it", gold({"x/p": same}, cannot=[("x/p", "why", "none")]), "fail")
    check("goldens: listed case that is gone", gold({}, [row]), "fail")

    def suite(**st): return {"projects": {"elm": {k: {"status": v, "reason": "r"} for k, v in st.items()}}}
    listed = {"elm/B": ("why", "elm/compiler#1")}
    j = lambda rep: "pass" if eco.judge(rep, listed, "js")[1] else "fail"
    check("eco: listed failure", j(suite(A="pass", B="fail")), "pass")
    check("eco: unlisted failure", j(suite(A="fail", B="fail")), "fail")
    check("eco: listed test passes", j(suite(A="pass", B="pass")), "fail")
    check("eco: listed test skipped", j(suite(A="pass", B="skip")), "fail")
    check("eco: listed test gone", j(suite(A="pass")), "fail")
    with tempfile.TemporaryDirectory(dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        p = os.path.join(tmp, "l"); open(p, "w").write("js\telm/B\twhy\n")
        check("eco: list line without an id", "refused" if eco.listed(p, "js")[1] else "accepted", "refused")
        q = subprocess.run([sys.executable, os.path.join(HERE, "eco", "run.py"), "--target", "js", "--elm", "x", "--suite", tmp, "--elm-home", tmp,
                            "--work", os.path.join(tmp, "w")], capture_output=True, text=True)
        check("eco: another suite commit", "refused" if q.returncode and "suite-commit says" in q.stderr else q.stderr[-200:], "refused")

        def quiet(n):
            out = io.StringIO()
            with contextlib.redirect_stdout(out): got = xfail.run("c", "I-1", lambda: (print("FAIL c"), n)[1] if n else 0)
            return "%d %s" % (got, out.getvalue().split()[0])
        check("xfail: still failing", quiet(1), "0 XFAIL")
        check("xfail: now passes", quiet(0), "1 FAIL")
        root = os.path.dirname(HERE)
        for label, step, text, want in [
            ("verdict goldens", "goldens", "goldens: 85 cases, 78 equal to Elm, 6 listed differing lines, 5 Elm cannot run, 0 unlisted, 0 stale", "pass"),
            ("verdict goldens: unlisted", "goldens", "DIFF x/p\nFAIL x\ngoldens: 85 cases, 77 equal to Elm, 6 listed differing lines, 5 Elm cannot run, 1 unlisted, 0 stale", "fail"),
            ("verdict goldens: cases gone", "goldens", "goldens: 3 cases, 3 equal to Elm, 0 listed differing lines, 0 Elm cannot run, 0 unlisted, 0 stale", "fail"),
            ("verdict eco-js", "eco-js", "eco-js: 1448 pass, 99 listed failures, 0 skipped, 0 unexpected, 0 stale", "pass"),
            ("verdict eco-js: stale", "eco-js", "eco-js: 1448 pass, 99 listed failures, 0 skipped, 0 unexpected, 1 stale", "fail"),
            ("verdict eco-js: tests gone", "eco-js", "eco-js: 10 pass, 99 listed failures, 0 skipped, 0 unexpected, 0 stale", "fail"),
            ("verdict eco-native: no output", "eco-native", "", "fail"),
        ]:
            check(label, verdict(tmp, root, step, text), want)
    print("gatesr4b: %d failed" % fails)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
