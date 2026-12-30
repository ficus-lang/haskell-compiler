"""roc.py -- the Roc programs of the Morphic cases and of json-comb (BENCH-ROC), and where the programs of a case live.

A case NAME has its sources in morphic/NAME, except json-comb, which is in bench/json-comb (firmiana/ and roc/).
The Roc programs are built by roc-build.sh in three ways; a way without its compiler is skipped with one line.
"""
import os, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
JSON_COMB = os.path.join(os.path.dirname(HERE), "json-comb")
MODES = ["roc", "roc-native", "roc-nightly"]
ROW_SUFFIXES = ["-firmiana", "-bi", "-perceus", "-koka"] + ["-" + m for m in MODES]
JSON_COMB_RECORDS = 375000


def case_dir(name):
    """the folder that has expected.txt"""
    return JSON_COMB if name == "json-comb" else os.path.join(HERE, name)


def firmiana_dir(name):
    """the folder of the Firmiana project"""
    return os.path.join(JSON_COMB, "firmiana") if name == "json-comb" else os.path.join(HERE, name)


def roc_dir(name):
    """the folder of the Roc program, or None"""
    path = os.path.join(case_dir(name), "roc")
    return path if os.path.isfile(os.path.join(path, "main.roc")) else None


def program_of_row(row):
    """the case that the row `morphic-NAME-KIND` or `json-comb-KIND` belongs to"""
    name = row[len("morphic-"):] if row.startswith("morphic-") else row
    for suffix in ROW_SUFFIXES:
        if name.endswith(suffix):
            return name[:-len(suffix)]
    raise ValueError("%s: not a row of a Morphic case" % row)


def json_comb_document(work):
    """the document of firmiana-tools/gen_json.py, as bytes"""
    import importlib.util, sys
    path = os.path.join(work, "firmiana-tools", "gen_json.py")
    spec = importlib.util.spec_from_file_location("gen_json", path)
    gen = importlib.util.module_from_spec(spec)
    sys.dont_write_bytecode = True
    spec.loader.exec_module(gen)
    return gen.Gen().document(JSON_COMB_RECORDS).encode("ascii")


def build(names, out):
    """({case: {mode: [program]}}, [complaints]) for the cases among `names` that have a Roc program"""
    have = [n for n in names if roc_dir(n)]
    programs, bad = {n: {} for n in have}, []
    for mode in MODES:
        if not have:
            break
        p = subprocess.run(["bash", os.path.join(HERE, "roc-build.sh"), mode, out] +
                           ["%s=%s" % (n, roc_dir(n)) for n in have])
        if p.returncode == 3:     # no compiler for this way; roc-build.sh has said so
            continue
        for n in have:
            exe = os.path.join(out, "%s-%s" % (n, mode))
            if os.path.isfile(exe):
                programs[n][mode] = [exe]
            elif mode != "roc-nightly":     # a nightly that does not build a program leaves its row out
                bad.append("%s %s build" % (n, mode))
    return programs, bad
