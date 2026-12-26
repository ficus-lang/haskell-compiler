"""Where `safe` (the memory and time cap of every compile and run) is: $FIRMIANA_SAFE, else the repository's firmiana-tools/safe,
else the workspace's tools/safe (R1 gates: a moved or renamed directory must not leave the tests without the cap)."""
import os

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def safe():
    env = os.environ.get("FIRMIANA_SAFE")
    if env:
        return os.path.abspath(env)
    for p in (os.path.join(REPO, "firmiana-tools", "safe"), os.path.join(os.path.dirname(REPO), "tools", "safe")):
        if os.access(p, os.X_OK):
            return p
    raise SystemExit("safe not found: set FIRMIANA_SAFE, or restore firmiana-tools/safe (%s)" % REPO)
