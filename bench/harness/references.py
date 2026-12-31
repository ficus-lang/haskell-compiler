"""references.py -- what a timing result was built with (BENCH-PAGE2): the reference builds (references.json) and the
compiler under test (its version text, and its commit from bin/BUILDS.txt)."""
import hashlib, json, os, re, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
WORK_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
TABLE = os.path.join(HERE, "references.json")
CHANGED = "reference changed"


def load(path=TABLE):
    with open(path) as f:
        return json.load(f)


def full_hash(path):
    """sha256 of a file, or None"""
    if not os.path.isfile(path):
        return None
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


def lookup(table, name, exe, ref_dir, work_root=WORK_ROOT):
    """the entry of one row, or None: {group, versions, flags, [extra], [sha8], [changed]}. `name` is the row's,
    `exe` its program. A binary under `ref_dir` (or named by its absolute path) is found by its path; a program built
    in each run by the row's name, and its tool's sha8 is the one compared."""
    ref_dir = os.path.abspath(ref_dir)
    key = os.path.relpath(exe, ref_dir) if exe.startswith(ref_dir + os.sep) else exe
    entry = table["binaries"].get(key)
    if entry:
        have, want = full_hash(exe), entry["sha8"]
        out = {"group": entry["group"], "sha8": have and have[:8]}
    else:
        entry = next((p for p in table["per_run"] if re.search(p["rows"], name)), None)
        if entry is None:
            return None
        want = entry.get("tool_sha8")
        have = full_hash(os.path.join(work_root, entry["tool"])) if want else None
        out = {"group": entry["group"]}
        if want:
            out["sha8"] = have and have[:8]
    out.update(table["groups"][entry["group"]])
    if "extra" in entry:
        out["extra"] = entry["extra"]
    if want and (not have or not have.startswith(want)):
        out["changed"] = True
    return out


def builds_line(builds_txt, names, digest):
    """the line of BUILDS.txt for a binary: one of its names first, else a line that records its sha256"""
    try:
        with open(builds_txt, errors="replace") as f:
            lines = f.read().splitlines()
    except FileNotFoundError:
        return None
    for name in names:
        hits = [l for l in lines if l.startswith(name + ":")]
        if hits:
            return hits[-1]
    hits = [l for l in lines if digest and re.search(r"sha256 [0-9a-f ]*\b" + digest[:16], l)]
    return hits[-1] if hits else None


def commit_of(line):
    """the first commit hash of a BUILDS.txt line, after the binary's name"""
    if line is None:
        return None
    words = re.findall(r"\b[0-9a-f]{7,40}\b", line.split(":", 1)[1])
    return next((w for w in words if re.search(r"\d", w) and re.search(r"[a-f]", w)), words[0] if words else None)


def names_of(path, digest):
    """the file's name, then the names of its copies in the same folder (elmficHead is one)"""
    folder, own = os.path.dirname(path), os.path.basename(path)
    out = [own]
    if digest is None:
        return out
    size = os.path.getsize(path)
    for n in sorted(os.listdir(folder or ".")):
        p = os.path.join(folder, n)
        if n != own and os.path.isfile(p) and os.path.getsize(p) == size and full_hash(p) == digest:
            out.append(n)
    return out


def compiler(path, work_root=WORK_ROOT):
    """{version, commit} of the compiler under test; a key is None when it cannot be told"""
    path = os.path.realpath(path)
    digest = full_hash(path)
    version = None
    if digest and os.access(path, os.X_OK):
        try:
            p = subprocess.run([path, "--version"], capture_output=True, text=True, errors="replace", timeout=30)
            if p.returncode == 0:
                version = p.stdout.strip().split("\n")[0] or None
        except (OSError, subprocess.TimeoutExpired):
            pass
    line = builds_line(os.path.join(work_root, "bin", "BUILDS.txt"), names_of(path, digest), digest)
    return {"version": version, "commit": commit_of(line)}
