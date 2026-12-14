#!/usr/bin/env python3
"""idref.py -- the reference binary of the identity steps: a build of the merge base of the branch with ficus (GATES-identity).

  idref.py ref [--repo R] [--base COMMIT] [--no-build]       prints the reference's path, or nothing when there is none
  idref.py list                                              the cached references

a3b-identity, t1a (identity part) and dx0 (HTML and .c of REF) compare the branch's output with the output of the compiler the
branch started from, so a difference is one the branch made: the merge base of HEAD with ficus (IDREF_BRANCH to change it),
built once per merge base and kept under <workspace>/results/gatecache/refs/<commit>/ (IDREF_DIR to change it).
The build: one private git worktree refs/src (detached; checked out at each merge base, so a later build is incremental), the
same cabal command as nq's build step, under refs/.build.lock (one build at a time; a second caller waits and then finds it).
The first build seeds refs/src/dist-newstyle with a reflink copy of the repository's.
When there is no merge base, the build fails, or IDREF_BUILD=0 (and the reference is not cached), it prints nothing and says
why on stderr ("idref: no merge base reference (...)"): gates.sh then uses the step's fixed reference (ID_REF, ...).
Notes go to stderr, one line ("idref: ..."); gates.sh shows it in each identity step."""
import argparse, fcntl, os, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))


def root():
    d = os.environ.get("IDREF_DIR")
    if d: return d
    import gatecache
    return os.path.join(gatecache.root(), "refs")


def note(s):
    print("idref: " + s, file=sys.stderr)


def git(repo, *args, check=True):
    p = subprocess.run(["git", "-C", repo] + list(args), capture_output=True, text=True)
    if check and p.returncode != 0: raise RuntimeError("git %s: %s" % (" ".join(args), p.stderr.strip()[-300:]))
    return p.stdout.strip()


def exe_name(src):
    try: text = open(os.path.join(src, "elm.cabal"), encoding="utf-8").read()
    except OSError: return "elm"
    return "ficus" if "\nexecutable ficus" in text else "elm"


def build(repo, base, dst):
    r = root(); src = os.path.join(r, "src"); log = os.path.join(os.path.dirname(dst), "build.log")
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    if not os.path.isdir(os.path.join(src, ".git")) and not os.path.isfile(os.path.join(src, ".git")):
        shutil.rmtree(src, ignore_errors=True)
        git(repo, "worktree", "add", "--detach", src, base)
        seed = os.path.join(repo, "dist-newstyle")
        if os.path.isdir(seed):
            subprocess.run(["cp", "-r", "--reflink=auto", seed, os.path.join(src, "dist-newstyle")])
    else:
        git(src, "checkout", "--detach", "--force", base)
    exe = exe_name(src)
    t0 = time.time()
    with open(log, "w") as lf:
        p = subprocess.run(["cabal", "-j1", "build", "exe:" + exe, "--ghc-options=+RTS -M6g -RTS"], cwd=src,
                           stdout=lf, stderr=subprocess.STDOUT)
        if p.returncode != 0: raise RuntimeError("cabal build failed (exit %d, %s)" % (p.returncode, log))
        b = subprocess.run(["cabal", "list-bin", "exe:" + exe], cwd=src, capture_output=True, text=True)
    path = b.stdout.strip().splitlines()[-1] if b.returncode == 0 and b.stdout.strip() else ""
    if not os.path.isfile(path): raise RuntimeError("cabal list-bin gave no binary (%s)" % log)
    tmp = dst + ".tmp"; shutil.copy2(path, tmp); os.replace(tmp, dst)
    return time.time() - t0


def ref(repo, base=None, no_build=False):
    branch = os.environ.get("IDREF_BRANCH", "ficus")
    try:
        base = git(repo, "rev-parse", "--verify", (base or git(repo, "merge-base", "HEAD", branch)) + "^{commit}")
    except RuntimeError as e:
        note("no merge base reference (%s)" % e); return None
    short = base[:8]
    dst = os.path.join(root(), base, "ficus")
    if os.access(dst, os.X_OK):
        note("reference = merge base %s with %s (cached build)" % (short, branch)); return dst
    if no_build or os.environ.get("IDREF_BUILD") == "0":
        note("no merge base reference (%s with %s not built; IDREF_BUILD=0)" % (short, branch)); return None
    os.makedirs(root(), exist_ok=True)
    with open(os.path.join(root(), ".build.lock"), "w") as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)
        if os.access(dst, os.X_OK):
            note("reference = merge base %s with %s (built by another run)" % (short, branch)); return dst
        try:
            sec = build(repo, base, dst)
        except (RuntimeError, OSError) as e:
            note("no merge base reference (%s: %s)" % (short, e)); return None
    note("reference = merge base %s with %s (built now, %d s)" % (short, branch, sec))
    return dst


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["ref", "list"])
    ap.add_argument("--repo", default=os.path.dirname(HERE)); ap.add_argument("--base"); ap.add_argument("--no-build", action="store_true")
    a = ap.parse_args()
    if a.cmd == "list":
        r = root()
        for c in sorted(os.listdir(r)) if os.path.isdir(r) else []:
            f = os.path.join(r, c, "ficus")
            if os.path.isfile(f): print(c, time.strftime("%F %T", time.localtime(os.path.getmtime(f))))
        return 0
    p = ref(os.path.abspath(a.repo), a.base, a.no_build)
    import identity_expect
    why = identity_expect.runtime_reason()
    if why: note("identity-expect.txt RUNTIME (%s): the identity steps compare the C with the embedded runtime text cut out (runtime_cut.py)" % why)
    if p: print(p)
    return 0


if __name__ == "__main__":
    sys.path.insert(0, HERE)
    sys.exit(main())
