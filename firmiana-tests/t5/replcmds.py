#!/usr/bin/env python3
"""replcmds.py --new EXE --ref EXE [--work DIR] [--only pipe,fmn,elm,child,pty] [--elm ELM] [--keep]
WIN-D4b1: `repl`, the self-hosted compiler (NEW: plain lines, each input evaluated in a child process of its own executable) against the
Haskell one (REF: Haskeline, in-process): exit code, stdout and stderr, byte for byte.

pipe  scripts on a pipe: expressions, definitions, types, imports, multi-line input, the commands, errors of the compiler and of the program,
      an input that is not complete at the end, --no-colors, --interpreter with a missing program
fmn   REPL-FMN, Firmiana syntax: ranges (one line, several lines, definitions, wrong ones) and `import Vector`, in the repl's own directory and in
      a project; `extern` stays an Elm name. NEW against REF, and the text that must appear
elm   plain Elm inputs, incomplete ones included: NEW and REF against Elm 0.19.3 (--elm, default bin/elm0193 of the workspace), byte for byte
      after the banner (WIN-FIX1: ours says Firmiana and its version, checked apart)
child NEW only: a fault of the child that evaluates (it is killed by SIGSEGV, by a made-up interpreter) loses one input and not the session;
      the hidden command with arguments that are not its own
pty   Ctrl+C and Ctrl+D on a pseudo-terminal (firmiana-tests/repl/replpty.py, mode plain) for both; the Haskell compiler's own editor features
      (mode full: history file, arrow keys, completion, prefilled text) for REF only

Each run of a compiler in pipe, fmn and elm has a home of its own, a new copy of elm-home-difftest (ELM_HOME; the repl writes its cache and its
history there, never in ~/.firmiana or ~/.elm), so no two processes ever share one; each compiler has a working directory of its own.

Elm 0.19.3 itself can stop with "d.dat: withBinaryFile: resource busy (file is locked)": one process starts the write of d.dat in a thread and
writes the file again while the first write is open (GHC's file locks are per process, so a private home does not help; shown with strace, d.dat's
writes delayed: 3 runs of 3). Firmiana has a lock for it (src/threaded/ThreadSafe/Writes.hs). A run of the reference Elm that ends that way, and only that
one, is done again (at most RETRIES times) and a NOTE says so; the same message from a Firmiana compiler is a failure. Needs node. The gate step fixedpoint runs this file through e1smoke.py (part repl)."""
import argparse, itertools, os, re, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import e1smoke

# the version in the banner of `repl` (compiler/src/Firmiana/Dist.hs firmianaVersion)
FIRMIANA_VERSION = re.search(r'^firmianaVersion = "([^"]*)"', open(os.path.join(os.path.dirname(os.path.dirname(HERE)), "compiler", "src", "Firmiana", "Dist.hs")).read(), re.M).group(1)

ROOT = os.path.dirname(os.path.dirname(HERE))
PTY = os.path.join(ROOT, "firmiana-tests", "repl", "replpty.py")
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


# (name, what is typed, texts that must appear in stdout + stderr)
FMN = [
    ("range on one line", "import Iter\nIter.toList (1 .. 3)\n", ["[1,2,3] : List Int"]),
    ("range with a step", "import Iter\nIter.toList (10 .. -2 .. 1)\n", ["[10,8,6,4,2] : List Int"]),
    ("range of floats", "import Iter\nIter.toList (1.0 .. 0.5 .. 2)\n", ["[1,1.5,2] : List Float"]),
    ("a range value", "1 .. 3\n", ["Iter"]),
    ("range over several lines", "import Iter\nIter.toList (1 ..\n  4)\n\n", ["| | ", "[1,2,3,4] : List Int"]),
    ("range in a definition", "f n = 1 .. n\nimport Iter\nIter.toList (f 4)\n", [": number -> FmnRange.Iter ( Int, number, Bool ) number", "[1,2,3,4] : List Int"]),
    ("range in an annotated definition", "import Iter\ng : Int -> List Int\ng n = Iter.toList (1 .. n)\n\ng 3\n", ["<function> : Int -> List Int", "[1,2,3] : List Int"]),
    ("range in a list", "[1..3]\n1 + 1\n", ["RANGE IN A LIST", "2 : number"]),
    ("range in a list, in a definition", "h = [1 .. 3]\n1 + 1\n", ["RANGE IN A LIST", "2 : number"]),
    ("range without an end", "1 ..\n\n1 + 1\n", ["MISSING EXPRESSION", "2 : number"]),
    ("import Vector", "import Vector\nv = Vector.fromList [1,2,3]\nVector.length v\nVector.toList v\n", ["3 : Int", "[1,2,3] : List number"]),
    ("extern is a name", "extern \"a\" = 1\nextern \"a\"\n", ["UNSAFE PATTERN", "I cannot find a `extern` variable"]),
    ("extern with an argument", "extern a = a\nextern 5\n", ["5 : number"]),
    # REPL-BITS: the bitwise operators without an import and with it (the values: firmiana-tests/bitops/run.py)
    ("bit operators", "6 &&& 3\n6 ||| 3\n6 ^^^ 3\n5 <<< 40\n6000000000000 >>> 8\nmix a b = (a &&& b) ||| (a <<< 4)\nmix 6000000000 5000000001\n",
     ["2 : ", "7 : ", "5 : ", "5497558138880 : ", "23437500000 : "]),
    ("bit operators with the import", "import Bits exposing (..)\n6 &&& 3\n5 <<< 40\n", ["2 : ", "5497558138880 : "]),
]

# plain Elm: the same result and the same prompts as Elm 0.19.3
ELM = [
    ("expressions", "1 + 2\n\"a\" ++ \"b\"\n[1,2,3]\n{ a = 1 }\n1.5e3\n0x1F\n"),
    ("definitions", "x = 5\nx * 2\ndouble : Int -> Int\ndouble n = n * 2\n\ndouble x\n"),
    ("type", "type Color = Red | Green\nRed\ntype alias P = { x : Int }\nP 3\n"),
    ("import", "import List exposing (..)\nsum [1,2]\nimport Json.Encode as E\nE.encode 0 (E.int 1)\n"),
    ("exposing all of a type", "import Maybe exposing (Maybe(..))\nJust 1\n"),
    ("incomplete, completed", "(1 +\n 2)\n\n[1,\n2]\n\nif True then\n  1\nelse\n  2\n\n"),
    ("incomplete definition", "f a =\n  a +\n  1\n\nf 2\n"),
    ("incomplete at the end", "{ a =\n"),
    ("case and let", "case Just 1 of\n  Just n -> n\n  Nothing -> 0\n\nlet\n  y = 1\nin\ny\n\n"),
    ("accessors", "r = { a = { b = 1 } }\nr.a.b\nList.map .a [r]\n(.) 1\n\n"),
    ("floats", "1.\n\n2.5\n"),
    ("extern, partial pattern", "extern \"a\" = 1\nextern \"a\"\n"),
    ("name error", "foo\n1\n"),
    ("type error", "1 + \"a\"\n"),
    ("Bitwise", "import Bitwise\nBitwise.and 6 3\nBitwise.or 6000000000 5\nBitwise.shiftLeftBy 40 5\nBitwise.complement 0\n"),
]


def run(exe, args, cwd, env, stdin, limit=300):
    p = subprocess.run(CAP[:-1] + [str(limit), exe] + args, cwd=cwd, env=env, input=stdin, capture_output=True)
    return p.returncode, p.stdout, p.stderr


# the first two lines of the repl's output without their colors (the third, 80 dashes, and the empty line are the same in both and stay compared)
FIRMIANA_BANNER = ("---- Firmiana %s %s" % (FIRMIANA_VERSION, "-" * (68 - len(FIRMIANA_VERSION))), "Say :help for help and :exit to exit!")
ELM_BANNER = ("---- Elm 0.19.3 " + "-" * 64, "Say :help for help and :exit to exit! More at <https://elm-lang.org/0.19.3/repl>")


def banner(out):
    """(the length of the banner at the start of `out`: its first two lines, those lines without colors)"""
    lines = out.split(b"\n", 2)
    if len(lines) < 3: return 0, None
    plain = tuple(re.sub(rb"\x1b\[[0-9;]*m", b"", l).decode(errors="replace") for l in lines[:2])
    return len(lines[0]) + len(lines[1]) + 2, plain


RETRIES = 4


def elm_locked(code, err):
    """did Elm 0.19.3 lose the race with its own write of d.dat? (see the top)"""
    return code != 0 and b"d.dat: withBinaryFile: resource busy (file is locked)" in err


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--new", required=True); ap.add_argument("--ref", required=True)
    ap.add_argument("--work", default=os.path.join(os.environ.get("TMPDIR", "/tmp"), "t5-repl"))
    ap.add_argument("--only", default="pipe,fmn,elm,child,pty")
    ap.add_argument("--elm", default=os.path.join(os.path.dirname(ROOT), "bin", "elm0193"))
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

    serial = itertools.count(1)
    pool = ThreadPoolExecutor(2)          # the compilers of a case run two at a time: they share no directory

    def capture(exe, d, text, args=(), elm=False):
        """one session with a new home, which is removed when the process has ended"""
        for attempt in range(1 + (RETRIES if elm else 0)):
            home = e1smoke.fresh_home(os.path.join(work, "home-%d" % next(serial)))
            code, out, err = run(exe, ["repl"] + list(args), d, e1smoke.env_for(home), text.encode())
            shutil.rmtree(home, ignore_errors=True)
            if not (elm and elm_locked(code, err)): break
            print("NOTE Elm 0.19.3 lost the race with its own write of d.dat (attempt %d)" % (attempt + 1), flush=True)
        fix = lambda t: t.replace(d.encode(), b"DIR").replace(home.encode(), b"HOME")
        return code, fix(out), fix(err)

    def each(exes, f):
        """{k: f(k, exe)} for the compilers of a case"""
        return dict(zip(exes, pool.map(lambda ke: f(*ke), list(exes.items()))))

    if "pipe" in only:
        dirs = {}
        for k in comps:
            dirs[k] = os.path.join(work, "cwd-" + k); os.makedirs(dirs[k])
        for name, text, args in CASES:
            got = each(comps, lambda k, exe: capture(exe, dirs[k], text, args))
            same = got["new"] == got["ref"]
            say(same, "pipe, %s: exit code %d, stdout and stderr equal" % (name, got["ref"][0]))
            if not same:
                for k in ("new", "ref"):
                    print("  %s: exit %d\n    stdout %r\n    stderr %r" % (k, got[k][0], got[k][1][-1200:], got[k][2][-1200:]))

    if "fmn" in only:
        for where in ("repl", "project"):
            dirs = {}
            for k in comps:
                dirs[k] = os.path.join(work, "cwd-fmn-%s-%s" % (where, k)); os.makedirs(dirs[k])
                if where == "project":
                    os.makedirs(os.path.join(dirs[k], "src"))
                    open(os.path.join(dirs[k], "elm.json"), "w").write('{"type":"application","source-directories":["src"],"elm-version":"0.19.3",'
                        '"dependencies":{"direct":{"elm/core":"1.0.5","elm/json":"1.1.3"},"indirect":{}},"test-dependencies":{"direct":{},"indirect":{}}}')
            for name, text, wanted in FMN:
                got = each(comps, lambda k, exe: capture(exe, dirs[k], text, ["--no-colors"]))
                all_text = (got["ref"][1] + got["ref"][2]).decode(errors="replace")
                lost = [w for w in wanted if w not in all_text]
                say(got["new"] == got["ref"] and not lost, "fmn in the %s, %s%s" % (where, name, "" if not lost else ": missing %r" % lost))
                if lost or got["new"] != got["ref"]:
                    for k in ("new", "ref"):
                        print("  %s: exit %d\n    stdout %r\n    stderr %r" % (k, got[k][0], got[k][1][-900:], got[k][2][-900:]))

    if "elm" in only:
        every = dict(comps, elm=os.path.abspath(a.elm))
        dirs = {}
        for k in every:
            dirs[k] = os.path.join(work, "cwd-elm-" + k); os.makedirs(dirs[k])
        for name, text in ELM:
            got = each(every, lambda k, exe: capture(exe, dirs[k], text, elm=k == "elm"))
            # WIN-FIX1: the banner says Firmiana and its version (Repl.hs): checked for NEW and REF, and left out of the comparison with Elm
            banners = {k: banner(got[k][1]) for k in every}
            say(banners["new"][1] == banners["ref"][1] == FIRMIANA_BANNER and banners["elm"][1] == ELM_BANNER,
                "Elm 0.19.3, %s: the banners (%r)" % (name, {k: b[1] for k, b in banners.items()}))
            got = {k: (c, o[banners[k][0]:], e) for k, (c, o, e) in got.items()}
            same = got["new"] == got["ref"] == got["elm"]
            say(same, "Elm 0.19.3, %s: exit code, stdout after the banner and stderr equal" % name)
            if not same:
                for k in every:
                    print("  %s: exit %d\n    stdout %r\n    stderr %r" % (k, got[k][0], got[k][1][-900:], got[k][2][-900:]))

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
