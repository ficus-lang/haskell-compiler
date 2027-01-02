#!/usr/bin/env python3
"""steps.py README WORK SECTION.. -- RELEASE-2: runs the steps of a kit's README.md as printed, in WORK (the folder that holds
the download). The code blocks of the named "## " sections become one script, so `set`, `export` and `cd` last as they would in
one window: blocks marked cmd run with cmd.exe, unmarked and sh blocks with bash, and an elm block is saved as src/Hello.fmn at
the place where the README says so. The first command that fails ends the script with its failure. `y` is typed for `fmn init`.
Used by .github/win/wintest.py and .github/workflows/mac.yml."""
import argparse, os, re, subprocess, sys, tempfile


class StepsError(Exception):
    pass


def blocks(readme, sections):
    """[(language, [lines])] of the named sections, in the order of `sections`; each section must have a block"""
    found, head, lang, lines = {}, None, None, []
    for line in open(readme, encoding="utf-8").read().split("\n"):
        if lang is None:
            if line.startswith("## "): head = line[3:].strip()
            m = re.match(r"```(\w*)\s*$", line)
            if m: lang, lines = m.group(1), []
        elif line.startswith("```"):
            found.setdefault(head, []).append((lang, lines)); lang = None
        else:
            lines.append(line)
    out = []
    for s in sections:
        if s not in found: raise StepsError("the README has no code in a section '## %s'" % s)
        out += found[s]
    return out


def script(parts, shell, elm_path, keep=lambda line: True):
    """the text of the script; `keep` drops command lines (for Wine, which has no tar.exe)"""
    out = ["@echo on"] if shell == "cmd" else ["set -euxo pipefail"]
    for lang, lines in parts:
        if lang == "elm":
            out.append('copy /y "%s" src\\Hello.fmn' % elm_path if shell == "cmd" else "cp '%s' src/Hello.fmn" % elm_path)
            if shell == "cmd": out.append("@if errorlevel 1 exit /b 1")
            continue
        if lang not in (("cmd",) if shell == "cmd" else ("", "sh")):
            raise StepsError("a block marked '%s' among the steps for %s" % (lang, shell))
        for line in lines:
            if line.strip() and keep(line):
                out.append(line)
                if shell == "cmd": out.append("@if errorlevel 1 exit /b 1")
    return ("\r\n" if shell == "cmd" else "\n").join(out) + "\n"


def run(readme, sections, work, shell, env=None, keep=lambda line: True, launcher=None, limit=900, dos=lambda p: p):
    """(exit code, output). `launcher`: the words before the script's path; `dos`: a path as the shell writes it"""
    parts = blocks(readme, sections)
    with tempfile.TemporaryDirectory() as tmp:
        elm = os.path.join(tmp, "Hello.fmn")
        text = [l for lang, lines in parts if lang == "elm" for l in lines]
        open(elm, "w", encoding="utf-8").write("\n".join(text) + "\n")
        name = os.path.join(tmp, "steps.cmd" if shell == "cmd" else "steps.sh")
        open(name, "w", encoding="utf-8", newline="").write(script(parts, shell, dos(elm), keep))
        cmd = (launcher if launcher is not None else (["cmd.exe", "/d", "/c"] if shell == "cmd" else ["bash"])) + [dos(name)]
        p = subprocess.run(cmd, cwd=work, env=env, input=b"y\r\n" if shell == "cmd" else b"y\n",
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=limit)
    return p.returncode, p.stdout.decode("utf-8", "replace").replace("\r", "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("readme"); ap.add_argument("work"); ap.add_argument("sections", nargs="+")
    ap.add_argument("--shell", choices=["sh", "cmd"], default="sh")
    ap.add_argument("--expect", action="append", default=[], help="a text that the output must hold")
    a = ap.parse_args()
    try:
        rc, out = run(a.readme, a.sections, a.work, a.shell)
    except (StepsError, subprocess.TimeoutExpired) as e:
        sys.exit("steps: FAIL %s" % e)
    print(out)
    missing = [t for t in a.expect if t not in out]
    for t in missing: print("steps: FAIL the output does not hold %r" % t)
    if rc: print("steps: FAIL exit code %d" % rc)
    print("steps: %s" % ("FAIL" if rc or missing else "ok"))
    sys.exit(1 if rc or missing else 0)


if __name__ == "__main__":
    main()
