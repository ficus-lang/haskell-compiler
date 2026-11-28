"""Where `safe` (the memory and time cap of every compile and run) is: $FICUS_SAFE, else the repository's ficus-tools/safe,
else the workspace's tools/safe (R1 gates: a moved or renamed directory must not leave the tests without the cap)."""
import os

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def safe():
    env = os.environ.get("FICUS_SAFE")
    if env:
        return os.path.abspath(env)
    for p in (os.path.join(REPO, "ficus-tools", "safe"), os.path.join(os.path.dirname(REPO), "tools", "safe")):
        if os.access(p, os.X_OK):
            return p
    raise SystemExit("safe not found: set FICUS_SAFE, or restore ficus-tools/safe (%s)" % REPO)
