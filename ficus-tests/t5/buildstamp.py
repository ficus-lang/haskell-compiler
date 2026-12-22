"""buildstamp.py: the (commit, date) that the self-hosted ficus built by e1build.py carries (Ficus.BuildInfo).
GATE-FIX 1 (WINSELF-VER): they are the stamp of the compiler under test, as `COMPILER version` prints it, not the HEAD of the
tree. A job whose binary was built at an earlier commit (nq BIN reused after a commit that changed no compiler source, job rt2b:
binary a9cd31cc, tree 4f3ecdfc) printed two stamps, and winsmoke (layer version) compares `ficus version` of ficus.exe with
the compiler under test. For a binary built at HEAD the two are the same as before. Without a stamp in the output (not a Ficus
compiler) the caller falls back to git."""
import re, subprocess

_RE = re.compile(r"^ficus \S+ \(([^,()]+), ([^()]+)\)", re.M)


def of_compiler(compiler):
    """(commit, date) from `compiler version`, or None"""
    try:
        p = subprocess.run([compiler, "version"], capture_output=True, text=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return None
    m = _RE.search(p.stdout) if p.returncode == 0 else None
    return (m.group(1), m.group(2)) if m else None
