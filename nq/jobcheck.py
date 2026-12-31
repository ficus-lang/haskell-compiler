#!/usr/bin/env python3
"""jobcheck.py -- what nq/submit.sh refuses beyond a bad step or a dirty tree (GATES-R4a; docs/NQ.md).

  jobcheck.py --nq DIR --wt WORKTREE --commit C --name NAME --steps "a b" [--bin B] [--merge-reason TEXT]

Exit status 0, or 2 with the reasons on stderr:
  post    a post job (NAME starts with "firmiana-post") lacks a step of the worktree's gates.sh that nq/post-exclude.txt ("step reason")
          does not list
  merged  a branch merged into C since firmiana has no finished job that ran the steps it affects (the INTEG rule), and no reason given
  bin     without a build step: the commit that `BIN version` prints has other compiler sources than C
"""
import argparse, glob, os, re, subprocess, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "firmiana-tests"))
import mainbranch                                   # noqa: E402

STEP = re.compile(r"^step ([a-z0-9-]+)(;| |$)", re.M)
# what goes into the compiler binary (hs-source-dirs, the embedded files and the build files)
SOURCES = ["compiler", "builder", "terminal", "src", "reactor", "runtime", "overlay", "core-packages",
           "elm.cabal", "cabal.config", "cabal.project*"]


def git(wt, *args, check=True):
    p = subprocess.run(["git", "-C", wt] + list(args), capture_output=True, text=True)
    if check and p.returncode != 0: raise SystemExit("nq submit: git %s: %s" % (" ".join(args), p.stderr.strip()[-200:]))
    return p


def ancestor(wt, a, b):
    return git(wt, "merge-base", "--is-ancestor", a, b, check=False).returncode == 0


def post_job(wt, name, steps):
    if not name.startswith("firmiana-post"): return []
    gates = os.path.join(wt, "firmiana-tests", "gates.sh")
    if not os.path.isfile(gates): return []
    excluded, bad = set(), []
    path = os.path.join(wt, "nq", "post-exclude.txt")
    if os.path.isfile(path):
        for line in open(path, encoding="utf-8"):
            f = line.split("#", 1)[0].split(None, 1)
            if not f: continue
            if len(f) < 2: bad.append("post-exclude.txt: step %s has no reason" % f[0])
            else: excluded.add(f[0])
    lacking = [s for s, _ in STEP.findall(open(gates, encoding="utf-8").read()) if s not in steps and s not in excluded]
    if lacking: bad.append("post job %s lacks the gate step(s) %s (add them, or list them with a reason in nq/post-exclude.txt)" % (name, " ".join(lacking)))
    return bad


def merged_heads(wt, commit):
    """the second parents of the merges on the first-parent line from firmiana to commit that firmiana does not hold"""
    known = mainbranch.refs(wt)
    if not known: return []
    heads = []
    for line in git(wt, "rev-list", "--first-parent", "--merges", "--parents", commit, *["^" + r for r in known]).stdout.split("\n"):
        for p in line.split()[2:]:
            if p not in heads and not any(ancestor(wt, p, r) for r in known): heads.append(p)
    return heads


def affected(wt, rev, base=None):
    cmd = [sys.executable, os.path.join(wt, "firmiana-tests", "affected.py"), "steps", "--repo", wt, "--rev", rev]
    p = subprocess.run(cmd + (["--base", base] if base else []), capture_output=True, text=True)
    if p.returncode != 0: raise SystemExit("nq submit: affected.py: %s" % p.stderr.strip()[-200:])
    return p.stdout.split()


def finished_jobs(nq):
    for f in glob.glob(os.path.join(nq, "done", "*.summary")):
        v = {}
        for line in open(f, encoding="utf-8", errors="replace"):
            if not line.strip(): break
            k, _, val = line.rstrip("\n").partition("=")
            v[k] = val
        if v.get("RESULT") in ("pass", "fail"): yield v


def covering_job(wt, jobs, head):
    """a finished job of head, or of an ancestor after which nothing changed that affects a step, that ran what it affects"""
    for v in jobs:
        c = v.get("COMMIT", "")
        if not c or git(wt, "cat-file", "-e", c + "^{commit}", check=False).returncode != 0 or not ancestor(wt, c, head): continue
        if any(ancestor(wt, c, r) for r in mainbranch.refs(wt)) or (c != head and affected(wt, head, base=c)): continue
        gates = git(wt, "show", c + ":firmiana-tests/gates.sh", check=False).stdout
        there = {s for s, _ in STEP.findall(gates)}                     # a step added since is not owed by that job
        if set(affected(wt, c)) & there <= set(v.get("STEPS", "").split()): return v
    return None


def merged(wt, nq, commit, reason):
    heads = merged_heads(wt, commit)
    if not heads: return []
    jobs, bad = list(finished_jobs(nq)), []
    for h in heads:
        v = covering_job(wt, jobs, h)
        if v: print("nq submit: merged %s: covered by job %s (%s)" % (h[:8], v.get("NAME"), v.get("RESULT")))
        else:
            what = "%s (%s)" % (h[:8], git(wt, "log", "-1", "--format=%s", h).stdout.strip()[:60])
            if reason: print("nq submit: merged %s has no finished affected job; reason given: %s" % (what, reason))
            else: bad.append("merged %s has no finished affected job (run one, or give MERGE_REASON=\"...\")" % what)
    return bad


def binary(wt, commit, steps, name):
    if not name or "build" in steps or not any(not s.startswith("run:") for s in steps): return []
    path = name if name.startswith("/") else os.path.join(os.path.dirname(wt), "bin", name)
    if not os.path.isfile(path): return ["BIN %s: no file %s" % (name, path)]
    try:
        out = subprocess.run([path, "version"], capture_output=True, text=True, timeout=30).stdout
    except (OSError, subprocess.TimeoutExpired) as e:
        return ["BIN %s: `version` failed: %s" % (name, e)]
    m = re.search(r"\(([0-9a-f]{7,40}), ", out)
    if not m: return ["BIN %s: `version` prints no commit" % name]
    built = m.group(1)
    if git(wt, "rev-parse", "-q", "--verify", built + "^{commit}", check=False).returncode != 0:
        return ["BIN %s was built from %s, which this repository does not have" % (name, built)]
    changed = git(wt, "diff", "--name-only", built, commit, "--", *[":(glob)" + s if "*" in s else s for s in SOURCES]).stdout.split()
    if changed: return ["BIN %s was built from %s: the compiler sources of %s differ (%s%s)" %
                        (name, built, commit[:8], " ".join(changed[:4]), " ..." if len(changed) > 4 else "")]
    return []


def main():
    ap = argparse.ArgumentParser()
    for a in ("--nq", "--wt", "--commit", "--name", "--steps"): ap.add_argument(a, required=True)
    ap.add_argument("--bin", default=""); ap.add_argument("--merge-reason", default="")
    a = ap.parse_args()
    steps = a.steps.split()
    bad = post_job(a.wt, a.name, steps) + merged(a.wt, a.nq, a.commit, a.merge_reason) + binary(a.wt, a.commit, steps, a.bin)
    for b in bad: print("nq submit: " + b, file=sys.stderr)
    return 2 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
