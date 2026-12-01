#!/usr/bin/env python3
"""affected.py -- the gate steps that the files a branch changed can affect (GATES-speed2), by ficus-tests/affected.map.

  affected.py steps [--repo R] [--base BASE] [--rev REV] [--files F...]
        the steps, in gates.sh order, on one line (empty: none); on stderr, one line on how they were chosen.
        Files: git diff --name-only BASE REV (REV given), else BASE against the working tree plus untracked files;
        BASE: the merge base of REV (or HEAD) with ficus (AFFECTED_BRANCH to change it). --files: these paths instead.
  affected.py script --gates GATES --steps "a b" --w W --r R
        the text of gates.sh with only those steps, W and R fixed (as nq/run.sh's gates_subset; gates.sh --affected runs it)
  affected.py explain [--files F...]     each file and the map line it takes (or "unmapped")
"""
import argparse, os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
STEP = re.compile(r"^step ([a-z0-9-]+)(;| |$)")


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
    branch = os.environ.get("AFFECTED_BRANCH", "ficus")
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
    steps = [s for s in allsteps if s in want and s != "summary"]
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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["steps", "script", "explain"])
    ap.add_argument("--repo", default=os.path.dirname(HERE)); ap.add_argument("--base"); ap.add_argument("--rev")
    ap.add_argument("--files", nargs="*"); ap.add_argument("--map", default=os.path.join(HERE, "affected.map"))
    ap.add_argument("--gates", default=os.path.join(HERE, "gates.sh")); ap.add_argument("--steps", default="")
    ap.add_argument("--w"); ap.add_argument("--r")
    a = ap.parse_args()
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
