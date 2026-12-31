"""mainbranch.py -- OWN-MEM: the integration branch of a repository, by the names it can have there.

It is `firmiana`; a clone without a local branch of that name has `origin/firmiana`; a repository from before the branch was
renamed has `ficus`.  Used by affected.py, idref.py, bench/ann.py and nq/jobcheck.py."""
import subprocess

NAMES = ("firmiana", "origin/firmiana", "ficus")


def refs(repo):
    """those of NAMES that are commits in `repo`, in that order"""
    return [n for n in NAMES
            if subprocess.run(["git", "-C", repo, "rev-parse", "-q", "--verify", n + "^{commit}"], capture_output=True).returncode == 0]


def branch(repo):
    """the first of them; `firmiana` when there is none, so that git's error names it"""
    return (refs(repo) or [NAMES[0]])[0]
