#!/usr/bin/env python3
"""gatesr4a_test.py -- proofs of the GATES-R4a changes, without a compiler: made-up step logs judged by gateverdict.py against the
expected texts of gates.sh, and nq/jobcheck.py on a scratch repository.

  python3 firmiana-tests/gatesr4a_test.py [--old REV]     (--old: also print the verdicts of REV's gateverdict.py, gates.sh, expected.txt)
"""
import argparse, os, shutil, subprocess, sys, tempfile

R = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FAILRE = next(l for l in open(os.path.join(R, "nq", "run.sh")) if l.startswith("FAILRE="))[8:].rstrip("\n")[:-1]
ELMDIFF = "VERDICT_DIFF       pkg %s check\nVERDICT_DIFF       pkg %s docs\n1175 comparisons."
T1C2 = "t1c2 totals: owner checks 597471 faults 0, TSan reports 0, %d builds\nt1c2: all ok"

# (label, step, output, verdict wanted)
LOGS = [
    ("lib-rcsan: empty", "lib-rcsan", "", "fail"),
    ("lib-rcsan: no safe", "lib-rcsan", "libsuite.sh: no safe (x): not running without the memory cap", "fail"),
    ("lib-rcsan: 3 cases", "lib-rcsan", "{'PASS': 3}", "fail"),
    ("lib-rcsan: full", "lib-rcsan", "{'PASS': 108, 'FIXED': 59}", "pass"),
    ("cache: 10 fail", "cache", "cache: 131 checks, 10 fail", "fail"),
    ("cache: grown", "cache", "cache: 140 checks, 0 fail", "pass"),
    ("cache: shrunk", "cache", "cache: 130 checks, 0 fail", "fail"),
    ("attach: grown", "attach", "420 cases, 0 differ", "pass"),
    ("attach: shrunk", "attach", "412 cases, 0 differ", "fail"),
    ("rangeguard: more faults", "rangeguard", "rangeguard: 20 cases, 0 failed, 321 faults rejected", "pass"),
    ("p1: 10 failed", "p1", "p1: 22 cases, 10 failed", "fail"),
    ("elmdiff: listed", "elmdiff", ELMDIFF % (("the-sett/salix-aws-spec",) * 2), "pass"),
    ("elmdiff: other packages", "elmdiff", ELMDIFF % (("elm/core",) * 2), "fail"),
    ("elmdiff: nothing compared", "elmdiff", "0 comparisons.", "fail"),
    ("t1c4: 0 runs", "t1c4", "t1c4: 0 runs; stress lines 0 ok, 0 failed; findings reproduced 0, not reproduced 0", "fail"),
    ("rcfaults: 0 mutations", "rcfaults", "total 0 mutations, 0 missed", "fail"),
    ("t1c2: 0 builds", "t1c2", T1C2 % 0, "fail"),
    ("t1c2: full", "t1c2", T1C2 % 132, "pass"),
    ("wasm: SKIP", "wasm", "wasm: SKIP (WASI_SDK_PATH is not set)", "fail"),
    ("tcc: SKIP", "tcc", "tcc: SKIP (no tcc)", "fail"),
    ("fbip: silent", "fbip", "", "fail"),
    ("detail lines only read", "p1", "p1: 22 cases, 0 failed\n--- detail: p1.txt: FAIL x 3 failed", "pass"),
]
fails = 0


def check(label, got, want, extra=""):
    global fails
    if got != want: fails += 1
    print("%-4s %-40s %s%s" % ("ok" if got == want else "FAIL", label, got, extra))


def verdict(tmp, root, step, text, *more):
    log = os.path.join(tmp, "log")
    open(log, "w").write("=== %s 10:00:00\n%s%s=== DONE 10:00:01\n" % (step, text, "\n" if text else ""))
    p = subprocess.run([sys.executable, os.path.join(root, "firmiana-tests", "gateverdict.py"), "--log", log, "--steps", step, "--gates",
                        os.path.join(root, "firmiana-tests", "gates.sh"), "--expected", os.path.join(root, "nq", "expected.txt"),
                        "--failre", FAILRE, "--end", "10:00:01", *more], capture_output=True, text=True, check=True)
    return p.stdout.split()[1]


def sh(cwd, *cmd, **env):
    return subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, env=dict(os.environ, **env))


def verdicts(tmp, old):
    oldroot = None
    if old:
        oldroot = os.path.join(tmp, "old")
        for f in ("firmiana-tests/gateverdict.py", "firmiana-tests/gates.sh", "nq/expected.txt"):
            os.makedirs(os.path.dirname(os.path.join(oldroot, f)), exist_ok=True)
            open(os.path.join(oldroot, f), "w").write(sh(R, "git", "show", "%s:%s" % (old, f)).stdout)
    for label, step, text, want in LOGS:
        check(label, verdict(tmp, R, step, text), want, "  (%s: %s)" % (old, verdict(tmp, oldroot, step, text)) if oldroot else "")
    check("wasm: SKIP, run by hand", verdict(tmp, R, "wasm", "wasm: SKIP (WASI_SDK_PATH is not set)", "--allow-skip"), "pass")


def jobcheck(tmp, main):
    """main: the name of the only integration branch of the scratch repository (mainbranch.py)"""
    tmp = os.path.join(tmp, "with-" + main); os.makedirs(tmp)
    wt, nq = os.path.join(tmp, "wt"), os.path.join(tmp, "nq")
    os.makedirs(os.path.join(wt, "firmiana-tests")); os.makedirs(os.path.join(wt, "nq")); os.makedirs(os.path.join(wt, "compiler")); os.makedirs(os.path.join(nq, "done"))
    for f in ("affected.py", "mainbranch.py"): shutil.copy(os.path.join(R, "firmiana-tests", f), os.path.join(wt, "firmiana-tests"))
    def write(f, t): open(os.path.join(wt, f), "w").write(t)
    write("firmiana-tests/gates.sh", "step alpha; true\nstep beta; true\nstep summary\n")
    write("firmiana-tests/affected.map", "compiler/** : alpha\ndocs* : -\nnq/** firmiana-tests/** : beta\n")
    def git(*a): return sh(wt, "git", "-c", "user.name=t", "-c", "user.email=t@t", *a).stdout.strip()
    def commit(f, t):
        write(f, t); git("add", "-A"); git("commit", "-qm", f); return git("rev-parse", "HEAD")
    git("init", "-q", "-b", main); commit("compiler/a.hs", "1")
    def run(label, want, name="x-affected", steps="build alpha summary", at="HEAD", message="", **kw):
        a = [sys.executable, os.path.join(R, "nq", "jobcheck.py"), "--nq", nq, "--wt", wt, "--commit", git("rev-parse", at), "--name", name, "--steps", steps]
        for k, v in kw.items(): a += ["--" + k.replace("_", "-"), v]
        p = sh(wt, *a)
        got = "accepted" if p.returncode == 0 else "refused"
        if message and message not in p.stdout + p.stderr: got += " without %r: %s" % (message, (p.stdout + p.stderr)[-200:])
        check(label, got, want)
    run("post job lacks a step", "refused", name="firmiana-post-1", message="lacks the gate step(s) beta")
    run("post job with every step", "accepted", name="firmiana-post-1", steps="build alpha beta summary")
    write("nq/post-exclude.txt", "beta run by hand\n")
    run("post job, step excluded with a reason", "accepted", name="firmiana-post-1")
    write("nq/post-exclude.txt", "beta\n")
    run("post job, exclusion without a reason", "refused", name="firmiana-post-1", message="has no reason")
    os.remove(os.path.join(wt, "nq", "post-exclude.txt"))

    git("checkout", "-q", "-b", "feat"); head = commit("compiler/b.hs", "1"); doc = commit("docs.md", "note")
    git("checkout", "-q", "-b", "integ", main); git("merge", "-q", "--no-ff", "-m", "Merge feat", "feat")
    run("merged branch without a job", "refused", message="has no finished affected job")
    run("merged branch, reason given", "accepted", merge_reason="run in the post job", message="reason given")
    def job(result, steps, c):
        open(os.path.join(nq, "done", "f.summary"), "w").write("NAME=f\nRESULT=%s\nCOMMIT=%s\nSTEPS=%s\n\n" % (result, c, steps))
    job("pass", "build summary", doc); run("its job lacks an affected step", "refused")
    job("stale", "build alpha summary", doc); run("its job was stale", "refused")
    job("fail", "build alpha summary", doc); run("its job finished", "accepted", message="covered by job f (fail)")
    job("pass", "build alpha summary", head); run("job before a docs-only commit", "accepted", message="covered by job f")
    git("checkout", "-q", "feat"); commit("compiler/c.hs", "2"); git("checkout", "-q", "integ"); git("merge", "-q", "--no-ff", "-m", "Merge feat 2", "feat")
    run("job before a compiler change", "refused")
    os.remove(os.path.join(nq, "done", "f.summary"))

    built = git("rev-parse", "--short=8", "HEAD")
    exe = os.path.join(tmp, "elmfake")
    open(exe, "w").write("#!/bin/sh\necho 'fmn 0.1.0-dev (%s, 2026-12-14)'\n" % built); os.chmod(exe, 0o755)
    r = {"bin": exe, "steps": "alpha", "merge_reason": "t"}
    run("BIN of the job's commit", "accepted", **r)
    commit("docs.md", "more"); run("BIN older, same compiler sources", "accepted", **r)
    commit("compiler/a.hs", "3"); run("BIN older, compiler changed", "refused", message="compiler sources", **r)
    open(exe, "w").write("#!/bin/sh\necho 0.19.3\n"); run("BIN prints no commit", "refused", **r)


def mainbranches(tmp):
    """OWN-MEM, mainbranch.py: repositories with only `firmiana`, only origin/firmiana (beside an old `ficus`), only `ficus`, neither"""
    sys.path.insert(0, os.path.join(R, "firmiana-tests")); import mainbranch, affected
    def repo(name, first):
        d = os.path.join(tmp, "branch-" + name); os.makedirs(d)
        sh(d, "git", "init", "-q", "-b", first)
        sh(d, "git", "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-q", "--allow-empty", "-m", "c")
        return d
    for name, first, others, want in [("new", "firmiana", [], "firmiana"), ("old", "ficus", [], "ficus"), ("neither", "work", [], "firmiana"),
                                      ("remote", "ficus", ["refs/remotes/origin/firmiana"], "origin/firmiana")]:
        d = repo(name, first)
        for r in others: sh(d, "git", "update-ref", r, "HEAD")
        check("mainbranch: " + name, mainbranch.branch(d), want)
        if name != "neither":
            os.environ.pop("AFFECTED_BRANCH", None)
            check("affected.py's merge base: " + name, affected.changed(d, None, "HEAD")[0], sh(d, "git", "rev-parse", "HEAD").stdout.strip())


def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--old")
    a = ap.parse_args()
    with tempfile.TemporaryDirectory(prefix="gatesr4a.", dir=os.environ.get("CLAUDE_CODE_TMPDIR")) as tmp:
        verdicts(tmp, a.old); mainbranches(tmp)
        for main in ("firmiana", "ficus"): jobcheck(tmp, main)
    # the repository's own post list: every step of gates.sh
    sys.path.insert(0, os.path.join(R, "nq")); import jobcheck as jc
    check("post-steps.txt covers gates.sh", str(jc.post_job(R, "firmiana-post-0", open(os.path.join(R, "nq", "post-steps.txt")).read().split())), "[]")
    print("gatesr4a: %d failed" % fails)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
