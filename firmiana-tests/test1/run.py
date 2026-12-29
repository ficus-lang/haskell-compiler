#!/usr/bin/env python3
"""TEST-1 (docs/notes/TEST-1.md): `fmn test` against elm-test.

project/: tests that fail in several ways, a todo, fuzz tests that print the values they get, and modules whose file order tells
localeCompare from byte order. expected/report.out and expected/stream.out are what elm-test (node-test-runner
0.19.1-revision12, elm 0.19.1) writes for it with --seed 42 --fuzz 25: the report from "Running ..." on without its first
and its Duration lines, and the Debug.log lines (each test's in order). `fmn test` must write the same and exit 2, native and, with WASI_SDK_PATH,
--target=wasm. Then: --seed alone decides the run (a second seed gives another stream), and a crash in a test exits 1.
FFI-test: a project with "c-ffi" (cffi.py).

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--no-wasm] [--regen --elm-test JS --elm-ref ELM0191]
"""
import argparse, os, re, shutil, subprocess, sys, tempfile

import cffi

HERE = os.path.dirname(os.path.abspath(__file__))
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5", "300"]
RUN = ["--seed", "42", "--fuzz", "25"]
LOG = re.compile(r"^(int|range|list|float|choice): ")
CRASH = ('module CrashTests exposing (suite)\n\nimport Test\n\n\nsuite =\n    Test.test "boom" <| \\_ -> Debug.todo "kaboom"\n')


def split(text):
    lines = text.splitlines(True)
    # elm-test runs tests in parallel workers, so the lines of different tests mix: each test's own sequence is compared
    stream = "".join(sorted((l for l in lines if LOG.match(l)), key=lambda l: LOG.match(l).group(1)))
    lines = [l for l in lines if not LOG.match(l)]
    start = next((i for i, l in enumerate(lines) if l.startswith("Running ")), len(lines))
    first = lines[start:start + 1]
    count = first[0].split(" To reproduce")[0] + "\n" if first else "no Running line\n"
    return count + "".join(l for l in lines[start + 1:] if not l.startswith("Duration:")), stream


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--no-wasm", action="store_true"); ap.add_argument("--regen", action="store_true")
    ap.add_argument("--elm-test"); ap.add_argument("--elm-ref")
    a = ap.parse_args()
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)     # W1: wasi clang first on PATH
    env = dict(os.environ, PATH=path, ELM_HOME=os.path.abspath(a.elm_home))
    tmp = tempfile.mkdtemp(prefix="test1-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
    proj = os.path.join(tmp, "project")
    shutil.copytree(os.path.join(HERE, "project"), proj)
    paths = [os.path.join(HERE, "expected", n) for n in ("report.out", "stream.out")]
    if a.regen:
        r = subprocess.run(CAP + ["node", a.elm_test, "--compiler", a.elm_ref, "--no-color"] + RUN, cwd=proj, env=env,
                           capture_output=True, text=True)
        if r.returncode != 2: sys.exit("elm-test: exit %d %s" % (r.returncode, (r.stdout + r.stderr)[-600:]))
        for p, text in zip(paths, split(r.stdout)):
            open(p, "w").write(text)
        print("regen done")
        return
    want = [open(p).read() for p in paths]
    ok = bad = 0

    def check(tag, cond, detail=""):
        nonlocal ok, bad
        if cond: print("ok   " + tag); ok += 1
        else: print("FAIL %s %s" % (tag, detail[-600:])); bad += 1

    def firmiana(*args, cwd=proj):
        return subprocess.run(CAP + [a.safe, a.elm, "test", *args], cwd=cwd, env=env, capture_output=True, text=True)

    for target in [[]] + ([] if a.no_wasm else [["--target=wasm"]]):
        name = "wasm" if target else "native"
        r = firmiana(*RUN, *target)
        report, stream = split(r.stdout)
        check(name + " exit 2", r.returncode == 2, "%d %s" % (r.returncode, r.stderr))
        check(name + " report", report == want[0], report)
        check(name + " stream", stream == want[1], stream)
        r = firmiana("--seed=43", "--fuzz=25", "tests/SmokeTests.elm", *target)
        check(name + " another seed", r.returncode == 2 and split(r.stdout)[1] != want[1], r.stdout)
    crash = os.path.join(tmp, "crash")
    shutil.copytree(os.path.join(HERE, "project"), crash)
    shutil.rmtree(os.path.join(crash, "tests"))
    os.makedirs(os.path.join(crash, "tests"))
    open(os.path.join(crash, "tests", "CrashTests.elm"), "w").write(CRASH)
    r = firmiana(cwd=crash)
    check("crash", r.returncode == 1 and "stopped before its summary" in r.stderr, "%d %s" % (r.returncode, r.stderr))
    cffi.run(check, a.elm, a.safe, CAP, tmp, env, not a.no_wasm)     # FFI-test: a project with "c-ffi"
    shutil.rmtree(tmp, ignore_errors=True)
    print("test1: %d ok, %d failures" % (ok, bad))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
