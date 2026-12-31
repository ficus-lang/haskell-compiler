#!/usr/bin/env python3
"""binguard.py -- which program each row really times (BENCH-SET5-REDO).

BENCH-SET5 timed OUR binary-trees in the rows of the C reference: both programs are called binary-trees, so they shared
one set of layout binaries, and their output is the same, so no check saw it. So for every row: the files it times, their
sha8 (into the results JSON, bin_sha8), and one rule before anything is timed: rows whose programs differ (the language,
or the path the row names) never run compiled programs with the same bytes. Compiled: ELF and WASM. JavaScript is left
out of the rule: ours is Elm's byte for byte.
Tests: python3 -B bench/harness/test_binguard.py
"""
import hashlib, os, shlex, shutil

COMPILED = (b"\x7fELF", b"\0asm")


def identify(case):
    """(the program as the case names it, [the files that are timed]) of one expanded case"""
    cmd = case["cmd"]
    if os.path.basename(cmd[0]) == "sh" and cmd[1:2] == ["-c"]:     # compileset.py: sh -c SCRIPT FOLDER PRODUCT PROGRAM ...
        cmd = cmd[5:]
        cc = next((w[len("--cc="):] for w in cmd if w.startswith("--cc=")), None)     # ccdivided.py: its C compiler
        if cc:
            cmd = shlex.split(cc)
    name = cmd[0]
    if os.path.basename(name) == "node":     # jsset.py: the .wasm, or a runner that requires the .js beside it
        name = [w for w in cmd[1:] if os.path.isfile(w)][-1]
        if name.endswith(".run.js"):
            name = name[:-len(".run.js")] + ".js"
    path = name if os.sep in name else shutil.which(name) or name
    return name, list(case["exes"]) if case.get("exes") else [path]


def check(cases):
    """sets case["bin_sha8"] (a list, one per binary; None for a file that is not there) and gives the complaints"""
    seen, bad = {}, []     # sha256 -> (program, row)
    for case in cases:
        program, files = identify(case)
        program = (case.get("lang"), program)
        case["bin_sha8"] = []
        for path in files:
            if not os.path.isfile(path):
                case["bin_sha8"].append(None)     # the run will fail and say so
                continue
            with open(path, "rb") as f:
                data = f.read()
            digest = hashlib.sha256(data).hexdigest()
            case["bin_sha8"].append(digest[:8])
            if not data.startswith(COMPILED):
                continue
            first, row = seen.setdefault(digest, (program, case["name"]))
            if first[1] != program[1] or (first[0] and program[0] and first[0] != program[0]):
                text = "%s and %s run the same binary (sha8 %s), but they are different programs: %s, %s" % (
                    row, case["name"], digest[:8], " ".join(x for x in first if x), " ".join(x for x in program if x))
                if text not in bad:
                    bad.append(text)
    return bad
