"""rowfail.py -- rows of the compile set whose untimed check failed (BENCH-SET5-FIX).

A row that fails is left out, the others go on. compileset.py writes the list beside cases.json (failed.json), and
gate.py prints it, adds the rows to the results JSON with status "failed" and ends the step as failed after the remaining
rows are timed and written."""
import json, os, subprocess

FILE = "failed.json"
LINES = 12


class Failures:
    def __init__(self, errors):
        """errors: the exceptions that fail a row; OSError and a timeout always do"""
        self.errors = tuple(errors) + (OSError, subprocess.TimeoutExpired)
        self.rows = []      # [(row, what)]

    def add(self, row, what):
        text = "\n".join(str(what).strip().split("\n")[-LINES:])
        self.rows.append((row, text))
        print("FAIL %s: %s" % (row, text), flush=True)

    def check(self, row, fn):
        """True when fn() raised none of the errors, else the row is recorded"""
        try:
            fn()
            return True
        except self.errors as e:
            self.add(row, e)
            return False

    def write(self, directory):
        with open(os.path.join(directory, FILE), "w") as f:
            json.dump(self.rows, f, indent=1)


def add_to(path, rows):
    """the failed rows [(row, what)] into the results JSON `path`, so that a reader of it sees them"""
    if not rows:
        return
    with open(path) as f:
        doc = json.load(f)
    doc["programs"] += [{"name": row, "status": "failed", "error": what, "runs": 0} for row, what in rows]
    with open(path, "w") as f:
        json.dump(doc, f, indent=1)
        f.write("\n")


def read(directory):
    """[(row, what)] of a work folder; [] when its script writes no such file"""
    try:
        with open(os.path.join(directory, FILE)) as f:
            return [tuple(x) for x in json.load(f)]
    except FileNotFoundError:
        return []
