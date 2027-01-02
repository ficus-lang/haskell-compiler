#!/usr/bin/env python3
"""G1: `fmn gui run` and `fmn gui pack` (terminal/src/GuiCmd.hs) against a made-up share/firmiana/gui-host, a shell script
that prints its arguments and exits with $FAKE_EXIT. No GUI libraries, no compile.

    run.py --elm BIN
"""
import argparse, os, shutil, subprocess, sys, tempfile

ap = argparse.ArgumentParser()
ap.add_argument("--elm", required=True)
args = ap.parse_args()

S = tempfile.mkdtemp(prefix="guicmd.", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
FIRMIANA = os.path.join(S, "prefix", "bin", "fmn")
HOST = os.path.join(S, "prefix", "share", "firmiana", "gui-host")
os.makedirs(os.path.dirname(FIRMIANA))
os.makedirs(os.path.dirname(HOST))
shutil.copy(os.path.abspath(args.elm), FIRMIANA)
os.chmod(FIRMIANA, 0o755)
with open(HOST, "w") as f:
    f.write('#!/bin/sh\nfor a in "$@"; do printf "[%s]\\n" "$a"; done\necho to-stderr >&2\n'
            '[ -z "$FAKE_KILL" ] || kill -TERM $$\nexit ${FAKE_EXIT:-0}\n')
os.chmod(HOST, 0o755)
count = failed = 0


def check(name, ok, detail=""):
    global count, failed
    count += 1
    if ok:
        print("ok   " + name)
    else:
        failed += 1
        print("FAIL " + name + (": " + str(detail)[-600:] if detail else ""))


# LEVEL1-CI (docs/notes/LEVEL1-CI.md): `gui run` and `gui pack` call execv (terminal/src/ExecHost.hs) while the threaded runtime may still be
# making a thread, and Linux refuses a new thread during an execve: rarely, and before anything has happened. A fault of the compiler, known
# (docs/KNOWN-ISSUES.md). Exactly that ending is run once more and printed; anything else, and a second one, is judged as it is.
EXEC_RACE = (1, "", "fmn: failed to create OS thread: Resource temporarily unavailable\n")


def firmiana(*a, **env):
    def run():
        return subprocess.run([FIRMIANA, *a], cwd=S, env=dict(os.environ, **env), capture_output=True, text=True, timeout=60)
    r = run()
    if a[:2] in (("gui", "run"), ("gui", "pack")) and shows(r) == EXEC_RACE:
        print("known: fmn %s %s: failed to create OS thread, run again (ExecHost.hs, docs/KNOWN-ISSUES.md)" % a[:2], flush=True)
        r = run()
    return r


def passed(r):
    return [line[1:-1] for line in r.stdout.splitlines()]


def shows(r):
    return (r.returncode, r.stdout, r.stderr)


r = firmiana("--help")
text = " ".join((r.stdout + r.stderr).split())
check("fmn --help lists both", r.returncode == 0 and "fmn gui run PAGE.html" in text
      and "fmn gui pack PAGE.html -o OUT" in text, shows(r))
for a in ([], ["--help"], ["run", "--help"], ["pack", "--help"]):
    r = firmiana("gui", *a)
    check("fmn %s lists both" % " ".join(["gui", *a]),
          r.returncode == 0 and "fmn gui run PAGE.html" in r.stdout and "fmn gui pack PAGE.html -o OUT" in r.stdout, shows(r))
for a in (["fly"], ["run"], ["pack"], ["pack", "p.html"], ["pack", "-o", "x"], ["pack", "p.html", "-o", "x", "--bad"],
          ["pack", "p.html", "q.html", "-o", "x"]):
    r = firmiana("gui", *a)
    check("bad command line: gui %s (exit 64, nothing run)" % " ".join(a),
          r.returncode == 64 and r.stdout == "" and "fmn gui run PAGE.html" in r.stderr, shows(r))

r = firmiana("gui", "run", "my page.html")
check("run: the page", r.returncode == 0 and passed(r) == ["my page.html"] and r.stderr == "to-stderr\n", shows(r))
rest = ["p.html", "--size", "800x600", "--id", "a b", "--help", "--", "é", ""]
r = firmiana("gui", "run", *rest)
check("run: every argument after the page goes to the host", r.returncode == 0 and passed(r) == rest, shows(r))
for code in (7, 66, 69):
    r = firmiana("gui", "run", "p.html", FAKE_EXIT=str(code))
    check("run: exit status %d" % code, r.returncode == code, shows(r))
    r = firmiana("gui", "pack", "p.html", "-o", "app", FAKE_EXIT=str(code))
    check("pack: exit status %d" % code, r.returncode == code, shows(r))
r = firmiana("gui", "run", "p.html", FAKE_KILL="1")
check("run: a host killed by a signal is the command killed by it (exec)", r.returncode == -15, shows(r))

# the default id is `make --output=NAME.gui`'s: the file name without its extension, reduced (GuiApp.outputId)
for out, ident in (("app", "app"), ("out/My App", "my-app"), ("MyApp.bin", "myapp"), ("d.x/__Tool 2__", "tool-2"),
                   ("a" * 70, "a" * 63)):
    r = firmiana("gui", "pack", "p.html", "-o", out)
    check("pack: default id of -o %s" % out[:20],
          r.returncode == 0 and passed(r) == ["pack", "p.html", "-o", out, "--id", ident], shows(r))
for a in (["--id", "other"], ["--id=other"]):
    r = firmiana("gui", "pack", "-o", "app", *a, "p.html")
    check("pack: %s, any order" % " ".join(a),
          r.returncode == 0 and passed(r) == ["pack", "p.html", "-o", "app", "--id", "other"], shows(r))
r = firmiana("gui", "pack", "p.html", "-o", "___")
check("pack: an output name without letters or digits: NO APP ID, host not run",
      r.returncode == 1 and r.stdout == "" and "NO APP ID" in r.stderr and "--id" in r.stderr, shows(r))

os.remove(HOST)
for a in (["run", "p.html"], ["pack", "p.html", "-o", "app"]):
    r = firmiana("gui", *a)
    check("%s without the host: NO GUI HOST with its path" % a[0],
          r.returncode == 1 and "NO GUI HOST" in r.stderr and HOST in r.stderr, shows(r))

dist = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "scripts", "dist.sh")).read()
check("dist.sh ships no bin/firmiana-gui", "firmiana-gui" not in dist)

shutil.rmtree(S)
print("gui-cmd: %d checks, %d failed" % (count, failed))
sys.exit(1 if failed else 0)
