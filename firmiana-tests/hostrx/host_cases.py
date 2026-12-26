"""GUI-R3a: Firmiana.Host.call natively (src/RxHost.fmn, the script src/RxHost.txt: the driver is the GUI host, `hoststart SERVICE REQUEST
TOKEN` its host_start hook, `cmp` its answer). An answer, every error code, an unknown one (Failed), an empty text, two calls at once
answered out of order, kill before the answer (hostcancel), an answer to a dead token (killed, or answered before) and a stop with a
call pending. The log must be expected/RxHost.txt, also with one step per call (the WASM side: wasmports/hostcases.py, hostapi);
then the script twice in one process (stop, start): the second run as the first. No sanitizer report, live 0."""
import os

HERE = os.path.dirname(os.path.abspath(__file__))


def run_cases(elm, home, work, build, run, clean):
    """[(ok, line)]"""
    exes, why = build(elm, home, work, "RxHost", ".fmn", ("rx",))
    if exes is None:
        return [(False, "FAIL RxHost: " + why)]
    with open(os.path.join(HERE, "expected", "RxHost.txt")) as f:
        want = f.read()
    script = os.path.join(HERE, "src", "RxHost.txt")
    twice = os.path.join(work, "RxHostTwice.txt")
    with open(script) as f, open(twice, "w") as g:
        g.write(f.read() * 2)
    res = []
    for name, path, steps, exp in (("RxHost", script, "", want), ("RxHost steps=1", script, "1", want),
                                   ("RxHost restart", twice, "", want * 2)):
        rc, out, err = run(exes["rx"], path, steps)
        bad = clean(rc, err)
        if out != exp:
            bad.append("output differs from expected/RxHost.txt:\n" + out)
        res.append((not bad, "ok " + name if not bad else "FAIL %s: %s" % (name, "; ".join(bad))))
    # GUI-R3b: Firmiana.Host.Dialog and Firmiana.Host.File (src/RxWrap.fmn, src/RxWrap.txt, expected/RxWrap.txt): the requests as the
    # host's hook sees them, the answers, "" for a cancelled dialog, each error; also one step per call, and twice in one process
    exes, why = build(elm, home, work, "RxWrap", ".fmn", ("rx",))
    if exes is None:
        return res + [(False, "FAIL RxWrap: " + why)]
    with open(os.path.join(HERE, "expected", "RxWrap.txt")) as f:
        want = f.read()
    script = os.path.join(HERE, "src", "RxWrap.txt")
    twice = os.path.join(work, "RxWrapTwice.txt")
    with open(script) as f, open(twice, "w") as g:
        g.write(f.read() * 2)
    for name, path, steps, exp in (("RxWrap", script, "", want), ("RxWrap steps=1", script, "1", want), ("RxWrap restart", twice, "", want * 2)):
        rc, out, err = run(exes["rx"], path, steps)
        bad = clean(rc, err)
        if out != exp:
            bad.append("output differs from expected/RxWrap.txt:\n" + out)
        res.append((not bad, "ok " + name if not bad else "FAIL %s: %s" % (name, "; ".join(bad))))
    return res
