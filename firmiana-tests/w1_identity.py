#!/usr/bin/env python3
"""W1 identity: the native C text changes only by the runtime edits of this branch.

The runtime files (runtime/fmn_*.h) are embedded verbatim in every generated C file, so a runtime fix changes the C text of
every program and a3b_identity reports them all. This check applies the runtime diff (git diff BASE -- runtime/fmn_*.h, hunk
by hunk: old lines -> new lines) to the reference compiler's C text and compares the result with the new compiler's C text,
byte for byte. A hunk whose old text is absent (that runtime piece is not emitted by the program) is skipped.

  python3 firmiana-tests/w1_identity.py --elm BIN --ref REF_BIN --base COMMIT --elm-home H [--more]

Programs and modes as a3b_identity.py (the suite, with --more also e1p, effects, effects2; --rc and --no-rc).
Prints one line per program and mode; exit 1 when any C text differs after the substitution.
"""
import argparse, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import a3b_identity  # noqa: E402  (programs, compile_c)


def runtime_hunks(base):
    """[(old_text, new_text)] of the runtime diff BASE..worktree, one per hunk, with the hunk's context lines on both sides"""
    root = os.path.dirname(HERE)
    diff = subprocess.run(["git", "diff", "-U2", base, "--", "runtime/"], cwd=root, capture_output=True, text=True, check=True).stdout
    hunks, old, new, inside = [], [], [], False
    for line in diff.split("\n"):
        if line.startswith("@@"):
            if inside: hunks.append(("".join(old), "".join(new)))
            old, new, inside = [], [], True
        elif line.startswith("diff ") or line.startswith("index ") or line.startswith("--- ") or line.startswith("+++ "):
            if inside: hunks.append(("".join(old), "".join(new)))
            inside = False
        elif inside and line.startswith("\\"):
            continue
        elif inside:
            tag, text = line[:1], line[1:] + "\n"
            if tag in (" ", "-"): old.append(text)
            if tag in (" ", "+"): new.append(text)
    if inside: hunks.append(("".join(old), "".join(new)))
    return [h for h in hunks if h[0] != h[1]]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--elm", required=True); ap.add_argument("--ref", required=True); ap.add_argument("--base", required=True)
    ap.add_argument("--elm-home", required=True); ap.add_argument("--more", action="store_true")
    a = ap.parse_args()
    elm, ref = os.path.abspath(a.elm), os.path.abspath(a.ref)
    hunks = runtime_hunks(a.base)
    bad = n = 0
    for name, src in a3b_identity.programs(a.more):
        for mode in ("--no-rc", "--rc"):
            x, ex = a3b_identity.compile_c(elm, src, mode, a.elm_home)
            y, ey = a3b_identity.compile_c(ref, src, mode, a.elm_home)
            n += 1
            if x is None or y is None:
                print("ERROR     %-28s %s  %s" % (name, mode, ex or ey)); bad += 1; continue
            used = 0
            for old, new in hunks:
                if old in y: y = y.replace(old, new, 1); used += 1
            if x != y:
                print("DIFFERENT %-28s %s" % (name, mode)); bad += 1
            else:
                print("identical %-28s %s  (runtime hunks applied: %d of %d)" % (name, mode, used, len(hunks)))
    print("w1_identity: %d compiles compared, %d differ beyond the runtime diff (%d hunks)" % (n, bad, len(hunks)))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
