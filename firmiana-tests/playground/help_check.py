#!/usr/bin/env python3
"""PG-3 (docs/notes/PG-3.md): `help` and `--help` of every command.

  help_check.py --firmiana BIN [--firmiana BIN2 ...] [--wine]      (a name in bin/ or a path; --wine: fmn.exe under wine)

The commands are those that `fmn --help` lists (`fmn NAME --help` lines), so a command added to the list is checked without a
change here. For each: `fmn NAME --help` exits 0 and names the command; `fmn help NAME` prints the same and exits 0. Also: `fmn help`
is `fmn --help` (exit 0), `fmn help nothing` exits 1 with Elm's hint, and `playground` and `help` itself are known. Prints ok/FAIL
lines and `help: N checks, M failed`; exit 1 on a failure.
REPL-BITS: the overview names `fmn help COMMAND` beside the --help flag; `fmn --version` is `0.19.3` on stdout in every case (tools
copy it into elm.json), and only when stdout and stderr are both a terminal one more line on stderr names Firmiana (pseudo-terminals;
not under wine).
"""
import argparse, os, re, select, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
W = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=10G", "-p", "MemorySwapMax=0", "--", "timeout", "120"]
checks = failed = 0
VERSION = re.search(r'^firmianaVersion = "([^"]*)"', open(os.path.join(HERE, "..", "..", "compiler", "src", "Firmiana", "Dist.hs")).read(), re.M).group(1)
NOTICE = 'This is Firmiana %s; see "fmn version".' % VERSION


def check(name, ok, detail=""):
    global checks, failed
    checks += 1
    if ok: print("ok   " + name)
    else:
        failed += 1
        print("FAIL " + name + (("\n     " + str(detail)[:1500]) if detail != "" else ""))


def one(cmd, label, env):
    def go(*args):
        p = subprocess.run(CAP + cmd + list(args), capture_output=True, text=True, errors="replace", env=env, stdin=subprocess.DEVNULL)
        # Elm prints the overview on stderr and a command's help on stdout: both are compared, each as it is
        return p.returncode, (p.stdout + "\0" + p.stderr).replace("\r\n", "\n"), p.stderr
    rc, overview, err = go("--help")
    check(label + ": --help exits 0", rc == 0, (rc, err))
    names = re.findall(r"^\s+\S+ (\S+)\s+--help$", overview, re.M)
    check(label + ": --help names `fmn help COMMAND`", "and so does `fmn help COMMAND`." in overview and "Adding the --help flag" in overview, overview)
    check(label + ": --help lists commands, playground among them", len(names) >= 8 and "playground" in names, names)
    check(label + ": --help lists lsp (L5: the self-hosted compiler too)", "lsp" in names, names)
    rc2, out2, _ = go("help")
    check(label + ": help is --help", rc2 == 0 and out2 == overview, (rc2, out2[:300]))
    for name in names:
        rc, out, err = go(name, "--help")
        check("%s: %s --help exits 0 and names it" % (label, name), rc == 0 and ("`%s`" % name in out or " %s" % name in out), (rc, out[:300], err[:300]))
        rc2, out2, err2 = go("help", name)
        check("%s: help %s is %s --help" % (label, name, name), rc2 == 0 and out2 == out, (rc2, out2[:300], err2[:300]))
    rc, out, err = go("help", "nothing")
    check(label + ": help nothing exits 1 with the hint", rc == 1 and "There is no nothing command" in (out + err), (rc, out, err))
    return names


def version(cmd, label, env, out_tty, err_tty):
    """(exit code, stdout through the pipe, stderr through the pipe, what the pseudo-terminal got)"""
    master, slave = os.openpty()
    p = subprocess.Popen(CAP + cmd + ["--version"], env=env, stdin=subprocess.DEVNULL,
                         stdout=slave if out_tty else subprocess.PIPE, stderr=slave if err_tty else subprocess.PIPE)
    os.close(slave)
    out, err = p.communicate(timeout=150)
    seen = b""
    while select.select([master], [], [], 10)[0]:
        try: more = os.read(master, 4096)
        except OSError: break      # the last writer has gone
        if not more: break
        seen += more
    os.close(master)
    return p.returncode, out or b"", err or b"", seen.replace(b"\r\n", b"\n")


def versions(cmd, label, env):
    line, notice = b"0.19.3\n", NOTICE.encode() + b"\n"
    for what, out_tty, err_tty, want in (
            ("pipes: stdout 0.19.3, stderr empty", False, False, (0, line, b"", b"")),
            ("a terminal: both lines", True, True, (0, b"", b"", line + notice)),
            ("stdout piped, stderr a terminal: no extra line", False, True, (0, line, b"", b"")),
            ("stdout a terminal, stderr piped: no extra line", True, False, (0, b"", b"", line))):
        got = version(cmd, label, env, out_tty, err_tty)
        check("%s: --version, %s" % (label, what), got == want, got)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--firmiana", action="append", required=True)
    ap.add_argument("--wine", action="store_true")
    a = ap.parse_args()
    env = dict(os.environ, https_proxy="http://127.0.0.1:9", WINEDEBUG="-all")
    for b in a.firmiana:
        exe = os.path.abspath(b if os.sep in b else os.path.join(W, "bin", b))
        one(["wine", exe] if a.wine else [exe], os.path.basename(exe), env)
        if not a.wine: versions([exe], os.path.basename(exe), env)
    print("help: %d checks, %d failed" % (checks, failed))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
