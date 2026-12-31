#!/usr/bin/env python3
"""affected.py -- the gate steps that the files a branch changed can affect (GATES-speed2), by firmiana-tests/affected.map.

  affected.py steps [--repo R] [--base BASE] [--rev REV] [--files F...]
        the steps, in gates.sh order, on one line (empty: none); on stderr, one line on how they were chosen.
        Files: git diff --name-only BASE REV (REV given), else BASE against the working tree plus untracked files;
        BASE: the merge base of REV (or HEAD) with firmiana (mainbranch.py; AFFECTED_BRANCH to change it). --files: these paths instead.
  affected.py script --gates GATES --steps "a b" --w W --r R
        the text of gates.sh with only those steps, W and R fixed (as nq/run.sh's gates_subset; gates.sh --affected runs it)
  affected.py explain [--files F...]     each file and the map line it takes (or "unmapped")
  affected.py selftest [--done DIR] [--old-map REV] [LABEL=BASE...REV ...]
        GATES-speed3: for each branch diff, the steps of the old map (git show REV:firmiana-tests/affected.map, default firmiana) and of
        this one, with the minutes summed from the medians of the STEP lines of DIR/*.summary (default: nq/done of the main checkout)
"""
import argparse, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import mainbranch                                   # noqa: E402
STEP = re.compile(r"^step ([a-z0-9-]+)(;| |$)")
MANUAL = ("benchtime",)    # BENCH-T: timing, submitted alone: no file (nor '*') chooses it


def gate_steps(gates):
    return [m.group(1) for m in (STEP.match(l) for l in open(gates, encoding="utf-8")) if m]


def glob_re(p):
    out, i = "", 0
    while i < len(p):
        if p.startswith("**/", i): out += "(?:.*/)?"; i += 3
        elif p.startswith("**", i): out += ".*"; i += 2
        elif p[i] == "*": out += "[^/]*"; i += 1
        elif p[i] == "?": out += "[^/]"; i += 1
        else: out += re.escape(p[i]); i += 1
    return re.compile("^" + out + "$")


def load_map(path):
    groups, rules = {}, []
    for n, line in enumerate(open(path, encoding="utf-8"), 1):
        line = line.split("#", 1)[0].strip()
        if not line: continue
        m = re.match(r"^@([\w-]+)\s*=\s*(.*)$", line)
        if m: groups[m.group(1)] = m.group(2).split(); continue
        if " : " not in line: raise SystemExit("affected.map:%d: no ' : ' in %r" % (n, line))
        pats, steps = line.split(" : ", 1)
        rules.append((n, [glob_re(p) for p in pats.split()], pats, steps.split()))
    return groups, rules


def expand(words, groups, allsteps, depth=0):
    """the step set of a rule's words: names, @groups, '*', '-name', '-'"""
    out = []
    for w in words:
        if w == "-": continue
        if w == "*": out += [s for s in allsteps if s not in out]
        elif w.startswith("@"):
            if depth > 10 or w[1:] not in groups: raise SystemExit("affected.map: unknown group %s" % w)
            out += [s for s in expand(groups[w[1:]], groups, allsteps, depth + 1) if s not in out]
        elif w.startswith("-"): out = [s for s in out if s != w[1:]]
        elif w not in out: out.append(w)
    return out


def rule_of(path, rules):
    for r in rules:
        if any(rx.match(path) for rx in r[1]): return r
    return None


def git(repo, *args):
    p = subprocess.run(["git", "-C", repo] + list(args), capture_output=True, text=True)
    if p.returncode != 0: raise SystemExit("affected: git %s: %s" % (" ".join(args), p.stderr.strip()[-300:]))
    return p.stdout


def changed(repo, base, rev):
    branch = os.environ.get("AFFECTED_BRANCH") or mainbranch.branch(repo)
    if not base: base = git(repo, "merge-base", rev or "HEAD", branch).strip()
    if rev: files = git(repo, "diff", "--name-only", base, rev).split()
    else:
        files = git(repo, "diff", "--name-only", base).split()
        files += [f for f in git(repo, "ls-files", "--others", "--exclude-standard").split() if f not in files]
    return base, files


def choose(files, mapf, gates):
    allsteps = gate_steps(gates)
    groups, rules = load_map(mapf)
    want, unmapped = set(), []
    for f in files:
        r = rule_of(f, rules)
        if r is None: unmapped.append(f); want.update(allsteps); continue
        want.update(expand(r[3], groups, allsteps))
    steps = [s for s in allsteps if s in want and s != "summary" and s not in MANUAL]
    if steps and "summary" in allsteps: steps.append("summary")
    return steps, unmapped


def subset_script(gates, steps, w, r):
    """gates.sh with only `steps` (and the summary lines only when summary is wanted), W and R fixed"""
    want, out, cur = set(steps), [], None
    for line in open(gates, encoding="utf-8"):
        if line.startswith("W=$(cd"): out.append("W=%s; R=%s\n" % (w, r)); continue
        m = STEP.match(line)
        if m:
            cur = m.group(1)
            if cur in want: out.append(line)
            if cur != "summary": cur = None
            continue
        if line.startswith('echo "=== DONE'): cur = None
        if cur == "summary" and "summary" not in want: continue
        out.append(line)
    return "".join(out)


SELF_DEFAULT = ["feat/case-sw=0049db43^1...0049db43^2", "feat/io-c=firmiana...feat/io-c", "feat/dom-c=f7e5b436^1...f7e5b436^2",
                "feat/wasm-w4=a82043c6^1...a82043c6^2", "feat/ffi-e2=01cebf61^1...01cebf61^2"]


def step_seconds(done):
    import glob, statistics
    t = {}
    for f in glob.glob(os.path.join(done, "*.summary")):
        for l in open(f, encoding="utf-8", errors="replace"):
            m = re.match(r"^STEP ([a-z0-9-]+) (pass|fail\S*) (\d+)s", l)
            if m: t.setdefault(m.group(1), []).append(int(m.group(3)))
    return {k: statistics.median(v) for k, v in t.items()}


def selftest(a):
    import tempfile
    repo = a.repo
    done = a.done or os.path.join(os.path.dirname(repo), "ficcus-haskell-compiler", "nq", "done")
    secs = step_seconds(done)
    with tempfile.NamedTemporaryFile("w", suffix=".map", delete=False) as t:
        t.write(git(repo, "show", "%s:firmiana-tests/affected.map" % a.old_map)); oldmap = t.name
    gates = os.path.join(HERE, "gates.sh")
    mins = lambda st: sum(secs.get(x, 0) for x in st) / 60.0
    print("%-14s %5s %7s | %5s %7s | %s" % ("branch", "old", "min", "new", "min", "steps only in old"))
    tot = [0, 0]
    for spec in (a.specs or SELF_DEFAULT):
        label, rng = spec.split("=", 1)
        base, rev = rng.split("...")
        if base == mainbranch.NAMES[0]: base = mainbranch.branch(repo)
        files = git(repo, "diff", "--name-only", git(repo, "merge-base", base, rev).strip(), rev).split()
        old, _ = choose(files, oldmap, gates); new, _ = choose(files, a.map, gates)
        tot[0] += mins(old); tot[1] += mins(new)
        print("%-14s %5d %7.1f | %5d %7.1f | %s" % (label, len(old), mins(old), len(new), mins(new), " ".join(x for x in old if x not in new)))
        print("               new: " + " ".join(new))
    print("%-14s %5s %7.1f | %5s %7.1f |" % ("total", "", tot[0], "", tot[1]))
    os.unlink(oldmap)
    return 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["steps", "script", "explain", "selftest"])
    ap.add_argument("--repo", default=os.path.dirname(HERE)); ap.add_argument("--base"); ap.add_argument("--rev")
    ap.add_argument("--files", nargs="*"); ap.add_argument("--map", default=os.path.join(HERE, "affected.map"))
    ap.add_argument("--gates", default=os.path.join(HERE, "gates.sh")); ap.add_argument("--steps", default="")
    ap.add_argument("--w"); ap.add_argument("--r"); ap.add_argument("--done"); ap.add_argument("--old-map")
    ap.add_argument("specs", nargs="*")
    a = ap.parse_args()
    a.old_map = a.old_map or mainbranch.branch(a.repo)
    if a.cmd == "selftest": return selftest(a)
    if a.cmd == "script":
        if not (a.w and a.r): ap.error("script needs --w and --r")
        sys.stdout.write(subset_script(a.gates, a.steps.split(), a.w, a.r)); return 0
    if a.files is not None: base, files = "(given)", a.files
    else: base, files = changed(a.repo, a.base, a.rev)
    if a.cmd == "explain":
        groups, rules = load_map(a.map)
        for f in files:
            r = rule_of(f, rules)
            print("%-50s %s" % (f, "unmapped (every step)" if r is None else "line %d: %s : %s" % (r[0], r[2], " ".join(r[3]))))
        return 0
    steps, unmapped = choose(files, a.map, a.gates)
    print("affected: %d files changed since %s; %d steps%s" % (len(files), base[:8], len(steps),
          "; unmapped (every step): " + " ".join(unmapped[:5]) + (" ..." if len(unmapped) > 5 else "") if unmapped else ""), file=sys.stderr)
    print(" ".join(steps))
    return 0


if __name__ == "__main__":
    sys.exit(main())
