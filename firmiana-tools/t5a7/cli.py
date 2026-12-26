#!/usr/bin/env python3
"""T5-A7: the command line of two compiler binaries (help texts, argument errors): same stdout, stderr and exit status.

  cli.py --ref BIN --elm BIN --work DIR

Both binaries are run under the same file name, in an empty directory, with an empty FIRMIANA_HOME. Only invocations that
stop at the command line, or in an empty directory, are listed: none downloads or waits for input."""
import argparse, os, shutil, subprocess, sys

COMMANDS = ["repl", "init", "version", "reactor", "make", "run", "test", "gui", "install", "bump", "diff", "publish"]

CASES = [[], ["--help"], ["--version"], ["version"], ["frobnicate"], ["mak"], ["inti"], ["xx", "--help"]]
CASES += [[c, "--help"] for c in COMMANDS]
CASES += [
    ["version", "x"], ["version", "--x"],
    ["make"], ["make", "--frob"], ["make", "--optimise"], ["make", "--debug=1"], ["make", "--outpu=x"], ["make", "--output"],
    ["make", "--output="], ["make", "--output=x.zzz"], ["make", "--report=xml"], ["make", "--report"], ["make", "--docs=x.txt"],
    ["make", "--target=foo"], ["make", "--target"], ["make", "--dom-recover=maybe"], ["make", "--cc"], ["make", "--id"],
    ["make", "--id=bad id"], ["make", "foo.txt"], ["make", "a.elm", "foo.txt"], ["make", "a.elm"], ["make", "a.fmn", "--debug", "--optimize"],
    ["make", "-x"], ["make", "--debug", "--debug"], ["make", "--output", "--debug"],
    ["init", "extra"], ["init", "--packag"], ["init", "a", "b"],
    ["repl", "x"], ["repl", "--interpreter"], ["repl", "--no-color"],
    ["reactor", "x"], ["reactor", "--port=abc"], ["reactor", "--port"],
    ["run"], ["run", "a.elm", "b.elm"], ["run", "a.txt"], ["run", "--optimize", "a.elm"], ["run", "a.elm"], ["run", "a.elm", "--", "x"],
    ["test", "--fuzz=abc"], ["test", "--seed=x"], ["test", "--fuzz"], ["test", "--target=x"], ["test"],
    ["install", "nope"], ["install", "a/b", "c"], ["install", "--x"],
    ["bump", "x"], ["bump"], ["publish", "x"], ["publish"],
    ["diff", "1.0"], ["diff", "x"], ["diff", "1.0.0", "2.0.0", "3.0.0", "4.0.0"], ["diff", "elm/json", "1.0.0", "x"],
    ["diff", "nope", "1.0.0", "2.0.0"], ["diff", "--x"],
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ref", required=True)
    ap.add_argument("--elm", required=True)
    ap.add_argument("--work", required=True)
    a = ap.parse_args()
    results = []
    for tag, binary in [("ref", a.ref), ("elm", a.elm)]:
        top = os.path.join(os.path.abspath(a.work), "same", tag)
        shutil.rmtree(top, ignore_errors=True)
        os.makedirs(os.path.join(top, "bin"))
        exe = os.path.join(top, "bin", "fmn")
        shutil.copy2(binary, exe)
        out = []
        for i, args in enumerate(CASES):
            run = os.path.join(os.path.abspath(a.work), "run")
            shutil.rmtree(run, ignore_errors=True)
            os.makedirs(os.path.join(run, "empty"))
            env = dict(os.environ, FIRMIANA_HOME=os.path.join(run, "home"), ELM_HOME=os.path.join(run, "home"))
            p = subprocess.run([exe] + args, cwd=os.path.join(run, "empty"), env=env, stdin=subprocess.DEVNULL,
                               capture_output=True, timeout=60)
            out.append((p.returncode, p.stdout.replace(top.encode(), b"TOP"), p.stderr.replace(top.encode(), b"TOP")))
        results.append(out)
    differ = [c for c, x, y in zip(CASES, *results) if x != y]
    for c in differ:
        i = CASES.index(c)
        print("DIFF", c, "\n  ref:", results[0][i], "\n  elm:", results[1][i])
    codes = {}
    for code, _, _ in results[0]:
        codes[code] = codes.get(code, 0) + 1
    print("cli: %d cases, exit statuses %s, %d differ" % (len(CASES), codes, len(differ)))
    return 1 if differ else 0


if __name__ == "__main__":
    sys.exit(main())
