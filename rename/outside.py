"""outside.py [--apply] [--ws DIR]: the rules of rename/outside.sh (INTEG-37).

Converts, under the workspace DIR, what the gates and the compiler share outside the compiler repository:
  1. the git repositories there, with the rules of firmiana.py (edits and `git mv`, staged, NOT committed);
  2. targets/run_all.py, which reads the key of runall/suite.json that names a test's source (tracked by the workspace,
     as is the link tests/attach);
  3. the untracked tool directories of the main tree's ficus-tools/, moved to firmiana-tools/;
  4. the links of the workspace into the compiler repository (tools, tests/attach).
It deletes nothing and commits nothing. A second run changes nothing.

Not converted, on purpose: compat-eco (the gates read it at the commit of eco/suite-commit, which names nothing of the
language; converting it would move that commit), corpus (only .elm is read), elm-home-difftest, and the other packages/
(no gate reads their names; they are renamed with the site and the documents).
"""
import glob
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPOS = ["tests/types", "tests/lib", "gui-host", "packages/lazy-list", "packages/linear-algebra", "packages/harness"]
MAIN = "ficcus-haskell-compiler"                       # the main tree: a directory name, kept
TOOL_DIRS = ["llvm-mingw-20261202", "win-host", "dom/node_modules"]      # untracked: `git mv` leaves them behind
LINKS = [("tools", [MAIN + "/ficus-tools"], MAIN + "/firmiana-tools"),
         ("tests/attach", ["../%s/ficus-tests/attach" % MAIN, "../%s/ficcus-tests/attach" % MAIN], "../%s/firmiana-tests/attach" % MAIN)]
RUN_ALL = [('if self.a.ficcus_cmd and t.get("fic"):', 'if self.a.ficcus_cmd and (t.get("fmn") or t.get("fic")):'),
           ('fsrc = os.path.join(ROOT, t["fic"])', 'fsrc = os.path.join(ROOT, t.get("fmn") or t["fic"])')]


def git(repo, *args):
    return subprocess.run(["git", "-C", repo] + list(args), check=True, capture_output=True, text=True).stdout


def stops(ws, repos):
    """why --apply must not run now"""
    why = []
    jobs = [j for d in ("jobs", "running") for j in glob.glob(os.path.join(ws, MAIN, "nq", d, "*.job"))]
    if jobs: why.append("nq has queued or running jobs, which read these folders: " + " ".join(sorted(map(os.path.basename, jobs))))
    for r in repos:
        changed = git(os.path.join(ws, r), "status", "--porcelain", "--untracked-files=no").strip()
        if changed: why.append("%s has uncommitted changes, commit them first:\n      %s" % (r, changed.replace("\n", "\n      ")))
    if git(ws, "status", "--porcelain", "--untracked-files=no", "--", "targets/run_all.py").strip() and not run_all_done(ws):
        why.append("targets/run_all.py has uncommitted changes, commit them first")
    return why


def run_all_done(ws):
    with open(os.path.join(ws, "targets", "run_all.py")) as f: s = f.read()
    return all(new in s for _, new in RUN_ALL)


def main():
    args = sys.argv[1:]
    apply = "--apply" in args
    ws = os.path.dirname(os.path.dirname(HERE))
    if "--ws" in args:
        i = args.index("--ws"); ws = os.path.abspath(args[i + 1]); del args[i:i + 2]
    if [a for a in args if a != "--apply"]: sys.exit("usage: outside.sh [--apply] [--ws DIR]")
    repos = [r for r in REPOS if os.path.isdir(os.path.join(ws, r, ".git"))]
    absent = [r for r in REPOS if r not in repos]
    print("== workspace: %s" % ws)
    if absent: sys.exit("not a git repository there: " + " ".join(absent))
    def rules(r, *more):
        return subprocess.run([sys.executable, "-I", os.path.join(HERE, "firmiana.py"), os.path.join(ws, r), "--other-repo"] + list(more),
                              capture_output=True, text=True)
    # a repository that a first run has converted holds staged changes and is not converted twice
    done = set()
    for r in repos:
        out = rules(r).stdout
        if "== paths: 0 tracked files" in out and "== contents: 0 files" in out: done.add(r)
    todo = [r for r in repos if r not in done]
    if apply:
        why = stops(ws, todo)
        if why: sys.exit("not applied:\n  " + "\n  ".join(why))

    # ---- 1. the repositories ----
    for r in repos:
        if r in done:
            print("== %s: nothing to convert" % r); continue
        p = rules(r, *(["--apply"] if apply else []))
        show, kept = [], False       # the summary, and the places where `ficus` alone becomes `firmiana`, not `fmn`
        for l in p.stdout.split("\n"):
            if l.startswith("== "): kept = l.startswith("== `ficus` alone")
            if kept or l.startswith(("== paths", "== contents", "== the command", "== WARNING", "== link", "== applied")): show.append(l)
        print("== %s\n   %s" % (r, "\n   ".join(show)))
        if p.returncode != 0: sys.exit("outside.sh: %s failed: %s" % (r, (p.stderr or p.stdout).strip()[-600:]))
        untracked = [l[3:] for l in git(os.path.join(ws, r), "status", "--porcelain").split("\n") if l.startswith("??")]
        if untracked: print("   untracked, not converted: " + " ".join(untracked))

    # ---- 2. targets/run_all.py ----
    path = os.path.join(ws, "targets", "run_all.py")
    if run_all_done(ws):
        print("== targets/run_all.py: done")
    else:
        with open(path) as f: s = f.read()
        for old, new in RUN_ALL:
            if old not in s: sys.exit("outside.sh: targets/run_all.py has no line: " + old)
            s = s.replace(old, new)
        if apply:
            with open(path, "w") as f: f.write(s)
        print("== targets/run_all.py: reads the source key \"fmn\" (and still \"fic\")%s" % ("" if apply else " [dry run]"))

    # ---- 3. untracked tool directories ----
    for d in TOOL_DIRS:
        src, dst = (os.path.join(ws, MAIN, t, d) for t in ("ficus-tools", "firmiana-tools"))
        if not os.path.isdir(src) or os.path.lexists(dst):
            print("== %s/firmiana-tools/%s: %s" % (MAIN, d, "there" if os.path.isdir(dst) else "no such directory, nothing moved")); continue
        print("== move %s/ficus-tools/%s -> firmiana-tools/%s%s" % (MAIN, d, d, "" if apply else " [dry run]"))
        if apply:
            os.makedirs(os.path.dirname(dst), exist_ok=True); shutil.move(src, dst)

    # ---- 4. links ----
    for name, olds, new in LINKS:
        path = os.path.join(ws, name)
        now = os.readlink(path) if os.path.islink(path) else None
        if now == new: print("== link %s: done" % name); continue
        if now not in olds: print("== WARNING: %s is %s, not the expected link; left alone" % (name, "-> " + now if now else "not a link")); continue
        print("== link %s: %s -> %s%s" % (name, now, new, "" if apply else " [dry run]"))
        if apply:
            os.remove(path); os.symlink(new, path)       # the link only: nothing it points to is touched

    if not apply:
        print("== dry run (--apply to act)")
        return
    print("== applied. Now commit, in each repository that changed:")
    for r in todo: print("   git -C %s commit -m 'Rename Ficus to Firmiana'" % r)
    print("   git commit -m 'Firmiana: targets/run_all.py, the tests/attach link' -- targets/run_all.py tests/attach")
    print("== then build the GUI host again (build/ and dist/ hold the old names, and the guiapp gate packs with dist/):")
    print("   make -C gui-host clean && make -C gui-host && make -C gui-host B=dist dist/gui-host dist/gui-native/link.txt dist/gui-host-services.txt")


if __name__ == "__main__":
    main()
