#!/usr/bin/env python3
"""replpty.py --exe EXE [--mode full|plain] [--work DIR] [--home DIR]
WIN-D4b1: `repl` on a pseudo-terminal.

full   the Haskell compiler's repl (Haskeline): history file, arrow keys, completion of commands and of names of the session, text that is
       prefilled, multi-line input, Ctrl+C (drops the line; stops an evaluation), Ctrl+D (ends; drops a multi-line input)
plain  what both compilers share: multi-line input, Ctrl+C, Ctrl+D (the self-hosted compiler reads plain lines: the terminal edits them)
Both modes print `OK name` or `FAIL name: why` and the exit code of the program at the end of each part. Needs a package home with
elm/core, elm/json and elm/html (a copy of elm-home-difftest); the repl never touches another home: ELM_HOME is set, not FIRMIANA_HOME.
A program run here has the memory cap of systemd-run, but not `timeout`: timeout catches Ctrl+C and sends it on, so that the program gets two.
This script has its own time limits and kills what it started."""
import argparse, os, shutil, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from ptyterm import Term

ROOT = os.path.dirname(os.path.dirname(HERE))
W = os.path.dirname(ROOT) if os.path.isdir(os.path.join(os.path.dirname(ROOT), "targets")) else ROOT
HOME_SRC = os.path.join(W, "elm-home-difftest", "0.19.3")

UP, LEFT, TAB = "\x1b[A", "\x1b[D", "\t"
BAD = []


def check(name, ok, why=""):
    print(("OK   " if ok else "FAIL ") + name + ("" if ok else ": " + why), flush=True)
    if not ok: BAD.append(name)


def start(exe, home, cwd):
    env = dict(os.environ, ELM_HOME=home, TERM="xterm", https_proxy="http://127.0.0.1:9", CC="gcc")
    for k in ("FIRMIANA_HOME", "FIRMIANA_SELFHOST"): env.pop(k, None)
    t = Term(["systemd-run", "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", exe, "repl"], env, cwd)
    t.expect(r"(?:^|\n)> $", 90)
    return t


def ask(t, line, pattern=r"(?:^|\n)> $", timeout=90):
    """send a line (the Enter key too), the text that came before the next prompt"""
    t.send(line + "\r")
    return t.expect(pattern, timeout)


def part_common(exe, home, cwd, label):
    """Ctrl+C, Ctrl+D, multi-line: the same in both"""
    t = start(exe, home, cwd)
    out = ask(t, "1 + 2"); check(label + " eval", out is not None and "3 : number" in out, repr(out))
    # Ctrl+C at the prompt drops the line: it is not evaluated
    t.send("abc"); time.sleep(0.6); t.interrupt()
    out = t.expect(r"(?:^|\n)> $", 15); check(label + " ctrl-c at prompt: new prompt", out is not None, repr(t.rest()))
    out = ask(t, "1 + 1"); check(label + " ctrl-c at prompt: line dropped", out is not None and "2 : number" in out and "NAMING" not in out, repr(out))
    # multi-line: the continuation prompt, the answer after the empty line
    out = ask(t, "(1 +", r"\| ?\s*$", 30); check(label + " multi-line: continuation prompt", out is not None, repr(t.rest()))
    t.send("  2)\r"); t.expect(r"\| ?\s*$", 30)
    out = ask(t, ""); check(label + " multi-line: answer", out is not None and "3 : number" in out, repr(out))
    # Ctrl+C in a multi-line input drops all of it
    ask(t, "(1 +", r"\| ?\s*$", 30); time.sleep(0.6); t.interrupt()
    out = t.expect(r"(?:^|\n)> $", 15); check(label + " ctrl-c in multi-line: new prompt", out is not None, repr(t.rest()))
    out = ask(t, "5 + 5"); check(label + " ctrl-c in multi-line: input dropped", out is not None and "10 : number" in out, repr(out))
    # Ctrl+D in a multi-line input drops it (not the session): on an empty line (Haskeline's prefilled indentation is taken back first)
    ask(t, "(1 +", r"\| ?\s*$", 30); time.sleep(0.6); t.send("\x7f\x7f"); time.sleep(0.3); t.send("\x04")
    out = t.expect(r"(?:^|\n)> $", 15); check(label + " ctrl-d in multi-line: new prompt", out is not None, repr(t.rest()))
    out = ask(t, "7 + 7"); check(label + " ctrl-d in multi-line: session goes on", out is not None and "14 : number" in out, repr(out))
    # Ctrl+C stops an evaluation that does not end; the session goes on and its state is kept
    ask(t, "y = 9")
    t.send("let loop n = loop n in loop 0\r"); time.sleep(4); t.interrupt()
    out = t.expect(r"(?:^|\n)> $", 20); check(label + " ctrl-c in evaluation: <cancelled> and a prompt", out is not None and "<cancelled>" in out, repr(out))
    out = ask(t, "y + 1"); check(label + " ctrl-c in evaluation: state kept", out is not None and "10 : number" in out, repr(out))
    # Ctrl+D at the prompt ends the session with 0
    t.send("\x04"); code = t.wait(30)
    check(label + " ctrl-d at prompt: exit code 0", code == 0, "exit %r, rest %r" % (code, t.rest()))
    # ELM_HOME is deprecated: said once at the start on a terminal, not for each input (a child process of the translated compiler says it again)
    check(label + " the ELM_HOME warning once", t.seen.count("ELM_HOME is deprecated") == 1, "%d times" % t.seen.count("ELM_HOME is deprecated"))
    t.close()


def part_full(exe, home, cwd):
    """Haskeline: history, arrow keys, completion, prefilled text"""
    hist = os.path.join(home, "0.19.3", "repl", "history")
    if os.path.exists(hist): os.remove(hist)
    t = start(exe, home, cwd)
    ask(t, "1 + 2"); ask(t, "x = 5")
    t.send(":exit\r"); code = t.wait(30)
    check("full :exit exit code 0", code == 0, repr(code))
    t.close()
    text = open(hist).read() if os.path.exists(hist) else ""
    check("full history file has the lines", "1 + 2" in text and "x = 5" in text and ":exit" in text, repr(text))
    # a second session: the up arrow takes them back, the third from the end is `1 + 2`
    t = start(exe, home, cwd)
    t.send(UP + UP + UP + "\r"); out = t.expect(r"(?:^|\n)> $", 60)
    check("full history: three times up gives the third line from the end", out is not None and "3 : number" in out, repr(out))
    # arrow keys: left, then insert
    t.send("2 * 5"); t.send(LEFT); t.send("1"); t.send("\r"); out = t.expect(r"(?:^|\n)> $", 60)
    check("full left arrow and insert: 2 * 15", out is not None and "30 : number" in out, repr(out))
    # completion of a command: `:ex` is `:exit` (otherwise ":ex" is an unknown command)
    ask(t, "foobar = 7")
    t.send("foob" + TAB + "\r"); out = t.expect(r"(?:^|\n)> $", 60)
    check("full completion of a name of the session", out is not None and "7 : number" in out, repr(out))
    ask(t, "type Color = Red | Green")
    t.send("Gree"); t.send(TAB); t.send("\r"); out = t.expect(r"(?:^|\n)> $", 60)
    # the constructor is not completed (only the type's name is), so this is an unknown name
    check("full completion does not know constructors", out is not None and "Gree" in out and "NAMING ERROR" in out, repr(out))
    t.send("Colo" + TAB + "\r"); out = t.expect(r"(?:^|\n)> $", 60)
    check("full completion of a type name", out is not None and "I cannot find a `Color` variant" in out, repr(out))
    # prefilled text: after an annotation the next line starts with the name
    ask(t, "f : Int -> Int", r"\| .*$", 30)
    t.send("x = x + 1\r"); t.expect(r"\| .*$", 30)
    out = ask(t, "")
    out2 = ask(t, "f 2"); check("full prefilled text: `f ` is in front of the second line", out2 is not None and "3 : Int" in out2, repr((out, out2)))
    t.send(":ex" + TAB + "\r"); code = t.wait(30)
    check("full completion of :exit ends the session", code == 0 and "I do not recognize" not in t.seen, repr((code, t.rest())))
    t.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", required=True)
    ap.add_argument("--mode", default="full", choices=["full", "plain"])
    ap.add_argument("--work", default=os.path.join(os.environ.get("TMPDIR", "/tmp"), "repl-pty"))
    a = ap.parse_args()
    exe = os.path.abspath(a.exe)
    work = os.path.abspath(a.work); shutil.rmtree(work, ignore_errors=True); os.makedirs(work)
    home = os.path.join(work, "home"); os.makedirs(home)
    subprocess.run(["cp", "-r", "--reflink=auto", HOME_SRC, home + "/"], check=True)
    cwd = os.path.join(work, "cwd"); os.makedirs(cwd)
    part_common(exe, home, cwd, a.mode)
    if a.mode == "full": part_full(exe, home, cwd)
    print("replpty %s: %s" % (a.mode, "FAIL " + ", ".join(BAD) if BAD else "all ok"))
    return 1 if BAD else 0


if __name__ == "__main__":
    sys.exit(main())
