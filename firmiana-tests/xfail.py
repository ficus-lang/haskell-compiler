"""xfail.py -- known bugs as failing tests (GATES-R4b). firmiana-tests/xfail.tsv: "case<TAB>issue id<TAB>reason"; the case's expected
output is Elm 0.19.3's (step goldens checks it). While the case fails it is reported as XFAIL; when it passes, the step fails (XPASS):
the line is then removed. examples.py uses it."""
import contextlib, io, os

HERE = os.path.dirname(os.path.abspath(__file__))


def known(path=os.path.join(HERE, "xfail.tsv")):
    """case -> (issue id, reason); a line without an id is an error"""
    out = {}
    for n, line in enumerate(open(path, encoding="utf-8"), 1):
        line = line.rstrip("\n")
        if not line or line.startswith("#"): continue
        f = line.split("\t")
        if len(f) != 3 or not all(x.strip() for x in f): raise SystemExit("FAIL xfail.tsv:%d: want case<TAB>issue id<TAB>reason" % n)
        out[f[0]] = (f[1], f[2])
    return out


def run(name, issue, test):
    """test() prints and returns its number of failures -> the number that count"""
    said = io.StringIO()
    with contextlib.redirect_stdout(said):
        bad = test()
    if bad:
        print("XFAIL %s (%s)" % (name, issue)); return 0
    print("FAIL %s: XPASS, the known bug %s no longer shows: remove it from firmiana-tests/xfail.tsv" % (name, issue)); return 1
