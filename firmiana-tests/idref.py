#!/usr/bin/env python3
"""idref.py -- the reference binary of the identity steps: a build of the merge base of the branch with firmiana (GATES-identity).

  idref.py ref [--repo R] [--base COMMIT] [--no-build]       prints the reference's path, or nothing when there is none
  idref.py list                                              the cached references

a3b-identity, t1a (identity part) and dx0 (HTML and .c of REF) compare the branch's output with the output of the compiler the
branch started from, so a difference is one the branch made: the merge base of HEAD with firmiana (mainbranch.py;
IDREF_BRANCH to change it),
built once per merge base and kept under <workspace>/results/gatecache/refs/<commit>/ (IDREF_DIR to change it).
The build: one private git worktree refs/src (detached; checked out at each merge base, so a later build is incremental), the
same cabal command as nq's build step, under refs/.build.lock (one build at a time; a second caller waits and then finds it).
The first build seeds refs/src/dist-newstyle with a reflink copy of the repository's.
When there is no merge base, the build fails, or IDREF_BUILD=0 (and the reference is not cached), it prints nothing and says
why on stderr ("idref: no merge base reference (...)"): gates.sh then uses the step's fixed reference (ID_REF, ...).
Across the rename to Firmiana (INTEG-37): when the merge base is from before the rename, or is HEAD itself on the branch that
made the rename, the reference is P, the last commit before the rename, and the identity steps give it the programs under
their old names (oldnames.py). When P cannot be built the note says FAIL, which fails each identity step.
Notes go to stderr, one line ("idref: ..."); gates.sh shows it in each identity step."""
import argparse, fcntl, os, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import mainbranch                                   # noqa: E402
import oldnames                                     # noqa: E402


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
    return next((e for e in (oldnames.NEW_EXE, oldnames.OLD_EXE) if "\nexecutable " + e in text), "elm")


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


def cached(base):
    for e in (oldnames.NEW_EXE, oldnames.OLD_EXE):
        f = os.path.join(root(), base, e)
        if os.access(f, os.X_OK): return f
    return None


def before_rename(repo, base):
    """P when the reference has to be the last commit before the rename, else None. That is when the merge base lacks the
    rename commit, or when it is HEAD itself and no merge follows the rename (the integration of the rename, already in
    fmn: a build of HEAD would compare the compiler with itself)."""
    found = git(repo, "log", "--format=%H %ct %s", "HEAD").split("\n")
    renames = [l.split(" ", 2) for l in found if l.split(" ", 2)[2:] == [oldnames.RENAME_SUBJECT]]
    if not renames: return None
    r = min(renames, key=lambda x: int(x[1]))[0]      # the first one: a converted branch also has its own
    has = subprocess.run(["git", "-C", repo, "merge-base", "--is-ancestor", r, base], capture_output=True).returncode == 0
    head = git(repo, "rev-parse", "HEAD")
    if has and not (base == head and not git(repo, "rev-list", "--merges", r + "..HEAD")): return None
    return git(repo, "rev-parse", r + "^")


def ref(repo, base=None, no_build=False):
    branch = os.environ.get("IDREF_BRANCH") or mainbranch.branch(repo)
    try:
        base = git(repo, "rev-parse", "--verify", (base or git(repo, "merge-base", "HEAD", branch)) + "^{commit}")
        p = before_rename(repo, base)
    except RuntimeError as e:
        note("no merge base reference (%s)" % e); return None
    short = base[:8]
    what, failed = "merge base %s with %s" % (short, branch), "no merge base reference"
    if p:
        what = ("P = %s, the last commit before the rename to Firmiana (merge base with %s: %s); the programs are compiled under "
                "their old names and the new output is compared with names mapped back" % (p[:8], branch, short))
        base, short, failed = p, p[:8], "FAIL no reference across the rename"
    dst = cached(base)
    if dst:
        note("reference = %s (cached build)" % what); return dst
    if no_build or os.environ.get("IDREF_BUILD") == "0":
        note("%s (%s not built; IDREF_BUILD=0)" % (failed, what)); return None
    os.makedirs(root(), exist_ok=True)
    with open(os.path.join(root(), ".build.lock"), "w") as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)
        dst = cached(base)
        if dst:
            note("reference = %s (built by another run)" % what); return dst
        dst = os.path.join(root(), base, oldnames.OLD_EXE if p else oldnames.NEW_EXE)
        try:
            sec = build(repo, base, dst)
        except (RuntimeError, OSError) as e:
            note("%s (%s: %s)" % (failed, short, e)); return None
    note("reference = %s (built now, %d s)" % (what, sec))
    return dst


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["ref", "list"])
    ap.add_argument("--repo", default=os.path.dirname(HERE)); ap.add_argument("--base"); ap.add_argument("--no-build", action="store_true")
    a = ap.parse_args()
    if a.cmd == "list":
        r = root()
        for c in sorted(os.listdir(r)) if os.path.isdir(r) else []:
            f = cached(c)
            if f: print(c, time.strftime("%F %T", time.localtime(os.path.getmtime(f))))
        return 0
    p = ref(os.path.abspath(a.repo), a.base, a.no_build)
    import identity_expect
    why = identity_expect.runtime_reason()
    if why: note("identity-expect.txt RUNTIME (%s): the identity steps compare the C with the embedded runtime text cut out (runtime_cut.py)" % why)
    if p: print(p)
    return 0


if __name__ == "__main__":
    sys.exit(main())
