#!/usr/bin/env python3
"""compare.py REF HELD ELM_HOME WORK DIR... -- two builds of the compiler on every program below the directories: REF as GHC makes it, HELD
with HeldPlugin (what a constructor, a list or an unknown function gets is computed at once, as in Firmiana; see build.sh). Each file with a
`main` is compiled to C, and every fourth one to C without counts, JavaScript and types too. Exit status, messages and output must be equal: a crash or a loop of
HELD alone is a place where the translated compiler would fail. Corpora of packages: firmiana-tools/t5a4/compare.py identity."""
import hashlib, json, os, re, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

OUTPUTS = [("c", ["--output=x.c"]), ("c-no-rc", ["--no-rc", "--output=y.c"]), ("js", ["--optimize", "--output=x.js"]), ("types", ["--output=x.types"])]
PACKAGES = {"elm/browser": "1.0.2", "elm/bytes": "1.0.8", "elm/core": "1.0.5", "elm/html": "1.0.0", "elm/json": "1.1.3", "elm/time": "1.0.0", "elm/random": "1.0.0", "elm/url": "1.0.0",
            "elm/virtual-dom": "1.0.3", "elm/http": "2.0.0", "elm/file": "1.0.5", "elm/regex": "1.0.0", "elm/parser": "1.1.0", "elm/svg": "1.0.1"}
PROGRESS = re.compile(r"\s*$|(Verifying|Compiling|Downloading)\b.*\(?")
MAIN = re.compile(r"^main( :| =|$)", re.M)


def programs(dirs):
    for d in dirs:
        for b, ds, fs in os.walk(d):
            ds[:] = sorted(x for x in ds if x not in ("elm-stuff", "node_modules", ".git"))
            for f in sorted(fs):
                p = os.path.join(b, f)
                if f.endswith((".fmn", ".elm")) and MAIN.search(open(p, encoding="utf-8", errors="replace").read()): yield p


def project(p):
    """(directory to copy, the file in it, its elm.json or None)"""
    m = re.search(r"^(?:port |effect )?module ([\w.]+)", open(p, encoding="utf-8", errors="replace").read(), re.M)
    root = os.path.dirname(p)
    for _ in (m.group(1).split(".")[1:] if m else []): root = os.path.dirname(root)
    up = root
    for _ in range(3):
        if os.path.exists(os.path.join(up, "elm.json")): return up, os.path.relpath(p, up), True
        up = os.path.dirname(up)
    return root, os.path.relpath(p, root), False


def one(job):
    n, p, builds, home, work = job
    top, file, own = project(p)
    rows = {}
    for side, exe in builds:
        # the same path on both sides: the messages name it
        d = os.path.join(work, side, "%04d" % n, "p")
        shutil.rmtree(d, ignore_errors=True)
        shutil.copytree(top, d, ignore=shutil.ignore_patterns("elm-stuff", "node_modules", ".git"), symlinks=False, ignore_dangling_symlinks=True)
        if not own: json.dump({"type": "application", "source-directories": ["."], "elm-version": "0.19.3", "dependencies": {"direct": PACKAGES, "indirect": {}}, "test-dependencies": {"direct": {}, "indirect": {}}}, open(os.path.join(d, "elm.json"), "w"))
        env = dict(os.environ, ELM_HOME=home + "-" + side, NO_COLOR="1", GHCRTS="-M4g"); env.pop("FIRMIANA_HOME", None)
        for name, args in OUTPUTS if n % 4 == 0 else OUTPUTS[:1]:
            try: r = subprocess.run([exe, "make", file] + args, cwd=d, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=150); rc, said = r.returncode, (r.stdout + r.stderr).decode("utf-8", "replace")
            except subprocess.TimeoutExpired: rc, said = 124, "time out"
            out = os.path.join(d, args[-1].split("=")[1])
            rows.setdefault(name, []).append((rc, "\n".join(l for l in re.split(r"[\r\n]+", re.sub(r"\S*/(want|held)/", "/", said)) if not PROGRESS.match(l)), hashlib.sha256(open(out, "rb").read()).hexdigest() if os.path.exists(out) else ""))
        shutil.rmtree(os.path.dirname(d), ignore_errors=True)
    return p, rows


def parted(a, b):
    for x, y in zip(a.split("\n") + [""], b.split("\n") + [""]):
        if x != y: return "%s\n    %s" % (x[:300], y[:300])
    return b.strip()[-300:]


def main():
    ref, held, home, work = [os.path.abspath(x) for x in sys.argv[1:5]]
    shutil.rmtree(work, ignore_errors=True); os.makedirs(work)
    for s in ("want", "held"): subprocess.run(["cp", "-r", "--reflink=auto", home, os.path.join(work, "home-" + s)], check=True)
    seen, jobs = set(), []
    for p in (q for d in sys.argv[5:] for q in ([d] if os.path.isfile(d) else programs([d]))):
        h = hashlib.sha256(open(p, "rb").read()).hexdigest()
        if h not in seen: seen.add(h); jobs.append((len(jobs), p, [("want", ref), ("held", held)], os.path.join(work, "home"), work))
    total = same = accepted = 0
    with ThreadPoolExecutor(max_workers=2) as ex:
        for p, rows in ex.map(one, jobs):
            for name, (a, b) in rows.items():
                total += 1; same += a == b; accepted += a[0] == 0
                if a != b: print("DIFF %s %s: exit %d and %d, output %s\n    %s" % (p, name, a[0], b[0], "same" if a[2] == b[2] else "differs", parted(a[1], b[1]))); sys.stdout.flush()
    print("%d programs, %d outputs (%d accepted), %d same" % (len(jobs), total, accepted, same))
    return total != same


if __name__ == "__main__": sys.exit(main())
