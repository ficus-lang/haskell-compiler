#!/usr/bin/env python3
"""oldnames.py -- the identity steps across the rename Ficus -> Firmiana (INTEG-37). rename/firmiana.py leaves this file as it is.

A compiler from before the rename reads .fic files, the FICUS_ variables and writes fic_ names. The identity steps give such
a reference each program under the old names (convert, on a private copy of the project), and compare its output with the
output of the compiler under test read back under the old names (back). So they compare: the C (or HTML) of the compiler
under test, names mapped back, with the reference's output for the same program under its old names. For a reference from
after the rename nothing is changed.

The mapping is the inverse of rename/firmiana.py on the test programs and their output: no source file from before the
rename holds "firmiana" or "fmn".

  oldnames.py is-old BIN              exit 0 when BIN is from before the rename
  oldnames.py convert DIR             give the files of DIR (a private copy) their old names and text
  oldnames.py back REF IN OUT         OUT = IN under the old names when REF is old, else IN
  oldnames.py make REF ARGS...        run the compiler REF here with ARGS; old REF: ARGS and variables under the old names
  oldnames.py env REF CMD...          run CMD (a program REF built) with the variables REF's programs read
"""
import os, re, subprocess, sys

OLD_EXE = "ficus"
NEW_EXE = "fmn"                       # the command (INTEG-37b); the language is Firmiana
RENAME_SUBJECT = "Rename Ficus to Firmiana (rename/firmiana.sh --apply)"
PAIRS = (("FIRMIGUI", "FICUSGUI"), ("Firmiana", "Ficus"), ("firmiana", "ficus"), ("FIRMIANA", "FICUS"), ("Fmn", "Fic"), ("fmn", "fic"), ("FMN", "FIC"))
SPLIT = (('fm" "n_', 'fi" "c_'), ('FM" "N_', 'FI" "C_'))     # CGen/LiteralGuard splits a string literal inside the prefix
COMMAND = re.compile(r"(?<![A-Za-z0-9_.])fmn(?![A-Za-z0-9_-])")   # the command, not the prefix (fmn_, .fmn, fmn-exe)

_old = {}


def is_old(binary):
    """a compiler from before the rename: its `version` begins with neither new name (integ/dec37 said the language's)"""
    b = os.path.realpath(binary)
    if b not in _old:
        p = subprocess.run([b, "version"], capture_output=True, text=True, errors="replace", timeout=60)
        _old[b] = not p.stdout.startswith((NEW_EXE + " ", "firmiana "))
    return _old[b]


def back(text):
    """text under the old names (None stays None)"""
    if text is None: return None
    text = COMMAND.sub(OLD_EXE, text)
    for new, old in SPLIT + PAIRS: text = text.replace(new, old)
    return text


def against(ref, text):
    """the output of the compiler under test as it is compared with the output of REF"""
    return back(text) if is_old(ref) else text


def old_env(env):
    """env with every FIRMIANA_ and FMN_ variable also under its old name"""
    out = dict(env)
    for k, v in env.items():
        if k.startswith(("FIRMIANA_", "FMN_")): out[back(k)] = v
    return out


def convert(top):
    """give the files and directories under top their old names and text (top: a private copy of a test project)"""
    for d, subs, files in os.walk(top, topdown=False):
        for f in files:
            p = os.path.join(d, f)
            if os.path.islink(p): continue
            with open(p, "rb") as h: raw = h.read()
            if b"\0" not in raw[:8000]:
                new = back(raw.decode("latin-1")).encode("latin-1")     # the mapping touches ASCII only
                if new != raw:
                    with open(p, "wb") as h: h.write(new)
            if back(f) != f: os.rename(p, os.path.join(d, back(f)))
        for s in subs:
            if back(s) != s: os.rename(os.path.join(d, s), os.path.join(d, back(s)))


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    if cmd == "is-old": return 0 if is_old(args[0]) else 1
    if cmd == "convert": convert(args[0]); return 0
    if cmd == "back":
        ref, src, dst = args
        with open(src, "rb") as h: raw = h.read()
        with open(dst, "wb") as h: h.write(against(ref, raw.decode("latin-1")).encode("latin-1"))
        return 0
    if cmd in ("make", "env"):
        ref, rest = args[0], args[1:]
        old = is_old(ref)
        argv = ([ref] + [back(a) for a in rest] if old else [ref] + rest) if cmd == "make" else rest
        os.execvpe(argv[0], argv, old_env(os.environ) if old else os.environ)
    sys.exit("oldnames.py: unknown command " + cmd)


if __name__ == "__main__":
    sys.exit(main())
