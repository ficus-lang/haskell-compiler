#!/usr/bin/env python3
"""replcmds.py --new EXE --ref EXE [--work DIR] [--only pipe,child,pty] [--keep]
WIN-D4b1: `repl`, the self-hosted compiler (NEW: plain lines, each input evaluated in a child process of its own executable) against the
Haskell one (REF: Haskeline, in-process): exit code, stdout and stderr, byte for byte.

pipe  scripts on a pipe: expressions, definitions, types, imports, multi-line input, the commands, errors of the compiler and of the program,
      an input that is not complete at the end, --no-colors, --interpreter with a missing program
child NEW only: a fault of the child that evaluates (it is killed by SIGSEGV, by a made-up interpreter) loses one input and not the session;
      the hidden command with arguments that are not its own
pty   Ctrl+C and Ctrl+D on a pseudo-terminal (ficus-tests/repl/replpty.py, mode plain) for both; the Haskell compiler's own editor features
      (mode full: history file, arrow keys, completion, prefilled text) for REF only

Each compiler has a home of its own, a copy of elm-home-difftest (ELM_HOME; the repl writes its cache and its history there, never in ~/.ficus or
~/.elm), and a working directory of its own. Needs node. The gate step fixedpoint runs this file through e1smoke.py (part repl)."""
import argparse, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1smoke

ROOT = os.path.dirname(os.path.dirname(HERE))
PTY = os.path.join(ROOT, "ficus-tests", "repl", "replpty.py")
CAP = ["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "300"]

# (name, what is typed, arguments of `repl`)
CASES = [
    ("expressions", "1 + 2\n3.5 * 2\n\"hello\" ++ \" \" ++ \"world\"\n'c'\nTrue && False\n", []),
    ("collections", "[1,2,3]\n(1, \"x\")\n{ a = 1, b = \"two\" }\nList.map (\\n -> n * n) [1,2,3,4]\n", []),
    ("definitions", "x = 5\nx * 2\ny = x + 1\ny\n", []),
    ("function", "f a = a + 1\nf 41\n", []),
    ("annotation", "double : Int -> Int\ndouble x = x * 2\n\ndouble 4\n", []),
    ("type", "type Color = Red | Green\nRed\nGreen\n", []),
    ("alias", "type alias Point = { x : Int, y : Int }\nPoint 3 4\n", []),
    ("import", "import List\nList.sum [1,2,3]\nimport Maybe exposing (withDefault)\nwithDefault 0 (Just 3)\n", []),
    ("multi-line", "case 1 of\n  1 -> \"a\"\n  _ -> \"b\"\n\n1 + 1\n", []),
    ("multi-line declaration", "g n =\n  if n > 0 then\n    n\n  else\n    0\n\ng 5\n", []),
    ("help", ":help\n:help foo\n:frob\n", []),
    ("reset", "x = 1\nx\n:reset\nx\n1 + 1\n", []),
    ("exit", "1 + 1\n:exit\n2 + 2\n", []),
    ("quit", ":quit\n", []),
    ("end of input", "1 + 1\n", []),
    ("blank lines", "\n   \n1 + 1\n\n", []),
    ("name error", "foo\n1 + 1\n", []),
    ("type error", "1 + \"a\"\n2 + 2\n", []),
    ("syntax error", "1 +* 2\n3 + 3\n", []),
    ("unknown import", "import NoSuchModule\n1 + 1\n", []),
    ("runtime crash", "Debug.todo \"boom\"\n1 + 1\n", []),
    ("crash in a definition", "z = Debug.todo \"bad\"\nz\n2 + 2\n", []),
    ("Debug.log", "Debug.log \"hello\" 5\n", []),
    ("port", "port foo : Int -> Cmd msg\n1 + 1\n", []),
    ("unicode", "\"h\u00e9llo \u2713\"\nString.length \"\u2713\"\n\"\\n\"\n", []),
    ("not complete at the end", "(1 +\n", []),
    ("not complete at the end, after input", "1 + 1\ng a =\n  a +\n", []),
    ("no newline at the end", "1 + 2", []),
    ("carriage returns", "1 + 2\r\n3 + 4\r\n", []),
    ("legacy backslash", "1 + 2\\\n3 + 4\n", []),
    ("no colors", "1 + 2\n\"s\"\n[1]\n", ["--no-colors"]),
    ("interpreter node", "1 + 2\n", ["--interpreter", "node"]),
    ("interpreter missing", "1 + 2\n", ["--interpreter", "no-such-interpreter-xyz"]),
    ("a failing input between good ones", "a = 1\nb = a +\n\nc = a + 1\nc\n", []),
]


def run(exe, args, cwd, env, stdin, limit=300):
    p = subprocess.run(CAP[:-1] + [str(limit), exe] + args, cwd=cwd, env=env, input=stdin, capture_output=True)
    return p.returncode, p.stdout, p.stderr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--new", required=True); ap.add_argument("--ref", required=True)
    ap.add_argument("--work", default=os.path.join(os.environ.get("TMPDIR", "/tmp"), "t5-repl"))
    ap.add_argument("--only", default="pipe,child,pty")
    a = ap.parse_args()
    only = a.only.split(",")
    comps = {"new": os.path.abspath(a.new), "ref": os.path.abspath(a.ref)}
    work = os.path.abspath(a.work)
    shutil.rmtree(work, ignore_errors=True); os.makedirs(work)
    bad, count = [], [0]

    def say(ok, text):
        count[0] += 1
        print(("OK   " if ok else "FAIL ") + text, flush=True)
        if not ok: bad.append(text)

    if "pipe" in only:
        homes = {k: e1smoke.fresh_home(os.path.join(work, "home-" + k)) for k in comps}
        dirs = {}
        for k in comps:
            dirs[k] = os.path.join(work, "cwd-" + k); os.makedirs(dirs[k])
        for name, text, args in CASES:
            got = {}
            for k, exe in comps.items():
                code, out, err = run(exe, ["repl"] + args, dirs[k], e1smoke.env_for(homes[k]), text.encode())
                fix = lambda t: t.replace(dirs[k].encode(), b"DIR").replace(homes[k].encode(), b"HOME")
                got[k] = (code, fix(out), fix(err))
            same = got["new"] == got["ref"]
            say(same, "pipe, %s: exit code %d, stdout and stderr equal" % (name, got["ref"][0]))
            if not same:
                for k in ("new", "ref"):
                    print("  %s: exit %d\n    stdout %r\n    stderr %r" % (k, got[k][0], got[k][1][-1200:], got[k][2][-1200:]))

    if "child" in only:
        d = os.path.join(work, "cwd-child"); os.makedirs(d)
        home = e1smoke.fresh_home(os.path.join(work, "home-child"))
        # an interpreter that kills the process that started it (the child of `repl`) when the program has the word CRASHME, otherwise it is node
        script = os.path.join(work, "crashing-interpreter.sh")
        open(script, "w").write("#!/bin/sh\nf=$(mktemp)\ncat > \"$f\"\nif grep -q CRASHME \"$f\"; then kill -SEGV $PPID; sleep 5; exit 1; fi\nnode < \"$f\"\ncode=$?\nrm -f \"$f\"\nexit $code\n")
        os.chmod(script, 0o755)
        code, out, err = run(comps["new"], ["repl", "--no-colors", "--interpreter", script], d, e1smoke.env_for(home), b"x = 1\n\"CRASHME\"\nx + 1\n:exit\n")
        text = out.decode(errors="replace")
        say(code == 0 and "1 : number" in text and "2 : number" in text and text.count("> ") >= 4, "child: killed by SIGSEGV loses one input, the session goes on and keeps x (exit %d, %r)" % (code, text[-200:]))
        code, out, err = run(comps["new"], ["__repl-eval", "a"], d, e1smoke.env_for(home), b"")
        say(code == 2 and not out, "child: the hidden command with wrong arguments: exit 2 (%d)" % code)
        code, out, err = run(comps["new"], ["repl", "--no-colors", "--interpreter", "/bin/false"], d, e1smoke.env_for(home), b"1 + 1\n2 + 2\n")
        say(code == 0, "child: an interpreter that fails: the session goes on, exit 0 (%d)" % code)

    if "pty" in only:
        for label, exe, mode in (("new", comps["new"], "plain"), ("ref", comps["ref"], "plain"), ("ref", comps["ref"], "full")):
            w = os.path.join(work, "pty-%s-%s" % (label, mode))
            p = subprocess.run(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "1500",
                                sys.executable, PTY, "--exe", exe, "--mode", mode, "--work", w], capture_output=True, text=True)
            lines = [l for l in p.stdout.split("\n") if l.startswith(("OK", "FAIL"))]
            fails = [l for l in lines if l.startswith("FAIL")]
            say(p.returncode == 0 and not fails and len(lines) > 5, "pty %s, %s: %d checks%s" % (label, mode, len(lines), "" if not fails else "; " + "; ".join(f[:300] for f in fails)))
            if p.returncode or fails: print(p.stdout[-3000:], p.stderr[-1500:])

    print("replcmds: %d checks, %d failed" % (count[0], len(bad)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
