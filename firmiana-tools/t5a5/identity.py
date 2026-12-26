#!/usr/bin/env python3
"""identity.py -- T5-A5: the threaded and the sequential compiler give the same outputs (the typed corpus is
firmiana-tools/t5a4/compare.py identity; this is the rest).

  identity.py --ref BIN --elm BIN --elm-home DIR --work DIR [--only examples,cold,errors]

examples: every project of firmiana-tests/examples.py to x.types (and x.mono), the RUN ones also to C: exit status, text and every
          file written (but d.dat, which holds file times) must be equal
cold:     the same for some of them with no package artifacts in ELM_HOME, so that the packages are built: the artifact files too
errors:   missing module, import cycle, type errors in two modules, corrupt cache files: exit status and text must be equal
          (plain and --report=json)
Each binary has its own copy of --elm-home; both run in the same directory. Exit status 1 on any difference.
"""
import argparse, glob, hashlib, os, shutil, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
TESTS = os.path.join(HERE, "..", "..", "firmiana-tests")
sys.path[:0] = [TESTS, os.path.join(HERE, "..", "t5a4")]
import examples, compare


def run(elm, args, cwd, home):
    env = dict(os.environ, ELM_HOME=home, NO_COLOR="1", GHCRTS="-M5g")
    env.pop("FIRMIANA_HOME", None)
    try:
        p = subprocess.run([elm, "make"] + args, cwd=cwd, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=300)
    except subprocess.TimeoutExpired:
        return 124, b"timeout", b""
    return p.returncode, p.stdout, p.stderr


def files(d, skip=("d.dat", "lock")):
    r = {}
    for base, _, fs in os.walk(d):
        for f in fs:
            if f not in skip:
                q = os.path.join(base, f)
                r[os.path.relpath(q, d)] = hashlib.sha256(open(q, "rb").read()).hexdigest()[:20]
    return r


def differences(a, b):
    return sorted(k for k in set(a) | set(b) if a.get(k) != b.get(k))


class Tally:
    def __init__(self):
        self.cases = self.differ = self.rawdiffer = self.outputs = self.failed = 0

    def check(self, name, ref, new):
        """ref, new: (status, stdout, stderr, files)"""
        self.cases += 1
        self.failed += ref[0] != 0
        self.outputs += len(ref[3])
        bad = []
        if ref[0] != new[0]:
            bad.append("exit %d/%d" % (ref[0], new[0]))
        for what, i in (("stdout", 1), ("stderr", 2)):
            if compare.report(ref[i]) != compare.report(new[i]):
                bad.append(what)
        self.rawdiffer += ref[1:3] != new[1:3]
        bad += differences(ref[3], new[3])
        if bad:
            self.differ += 1
            print("DIFF %s: %s" % (name, ", ".join(bad[:8])), flush=True)
            print("   ref: %r\n   new: %r" % (ref[1][-300:] + ref[2][-600:], new[1][-300:] + new[2][-600:]), flush=True)

    def line(self, what):
        print("%s: %d cases (%d exit with an error), %d files compared, %d differ; raw output bytes differ in %d"
              % (what, self.cases, self.failed, self.outputs, self.differ, self.rawdiffer), flush=True)


def example(name, elm, work, home, cold):
    d = os.path.join(work, "p")
    shutil.rmtree(d, ignore_errors=True)
    shutil.copytree(os.path.join(TESTS, name), d, ignore=shutil.ignore_patterns("elm-stuff"))
    if cold:
        for f in glob.glob(os.path.join(home, "**", "artifacts*.dat"), recursive=True):
            os.remove(f)
    main = sorted(glob.glob(os.path.join(d, "src", "*.fmn")))
    mains = [m for m in main if "\nmain " in open(m).read() or "\nmain=" in open(m).read()] or main
    preferred = [m for m in mains if os.path.basename(m).lower() == name.lower() + ".fmn"]
    target = os.path.relpath((preferred or mains)[0], d)
    out, err, rc = b"", b"", 0
    for output in ["x.types"] + (["x.c"] if name in examples.RUN else []):
        status, o, e = run(elm, [target, "--output=" + output], d, home)
        out, err, rc = out + o, err + e, rc or status
    seen = files(d)
    if cold:
        for f in glob.glob(os.path.join(home, "**", "artifacts*.dat"), recursive=True):
            seen["home/" + os.path.relpath(f, home)] = hashlib.sha256(open(f, "rb").read()).hexdigest()[:20]
    return rc, out, err, seen


MAIN = "module Main exposing (main)\n\nimport Html\n%s\n\nmain =\n    Html.text %s\n"
ERRORS = {
    "missing-module": {"Main": MAIN % ("import Nope\nimport A", "A.a"), "A": "module A exposing (a)\n\nimport Gone.Too\n\n\na =\n    \"a\"\n"},
    "import-cycle": {"Main": MAIN % ("import A", "A.a"), "A": "module A exposing (a)\n\nimport B\n\n\na =\n    B.b\n",
                     "B": "module B exposing (b)\n\nimport A\n\n\nb =\n    A.a\n"},
    "two-type-errors": {"Main": MAIN % ("import A\nimport B", "(A.a ++ B.b)"),
                        "A": "module A exposing (a)\n\n\na : String\na =\n    1\n",
                        "B": "module B exposing (b)\n\n\nb : String\nb =\n    True\n"},
}
GOOD = {"Main": MAIN % ("import A", "A.a"), "A": "module A exposing (a)\n\nimport B\n\n\na =\n    B.b\n",
        "B": "module B exposing (b)\n\n\nb =\n    \"b\"\n"}
# the cache file to overwrite, and the module to touch so that the next build reads it
CORRUPT = {"i.dat": ("**/i.dat", "A"), "o.dat": ("**/o.dat", None), "elmi": ("**/B.elmi", "A"), "elmo": ("**/B.elmo", None), "d.dat": ("**/d.dat", "A")}


def project(d, modules):
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(os.path.join(d, "src"))
    open(os.path.join(d, "elm.json"), "w").write("""{ "type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
  "dependencies": { "direct": { "elm/core": "1.0.5", "elm/html": "1.0.0" }, "indirect": { "elm/json": "1.1.3", "elm/virtual-dom": "1.0.3" } },
  "test-dependencies": { "direct": {}, "indirect": {} } }""")
    for name, text in modules.items():
        open(os.path.join(d, "src", name + ".elm"), "w").write(text)


def error(name, elm, work, home, report):
    d = os.path.join(work, "p")
    flags = ["src/Main.elm", "--output=x.js"] + report
    if name.startswith("corrupt "):
        pattern, touch = CORRUPT[name.split()[1]]
        project(d, GOOD)
        status, _, e = run(elm, flags, d, home)
        assert status == 0, e
        hits = glob.glob(os.path.join(d, "elm-stuff", pattern), recursive=True)
        assert hits, (name, pattern)
        for h in hits:
            open(h, "wb").write(b"\xff\x00garbage")
        os.remove(os.path.join(d, "x.js"))
        if touch:
            f = os.path.join(d, "src", touch + ".elm")
            open(f, "a").write("\n\nextra =\n    1\n")
    else:
        project(d, ERRORS[name])
    status, o, e = run(elm, flags, d, home)
    return status, o, e, {"x.js": hashlib.sha256(open(os.path.join(d, "x.js"), "rb").read()).hexdigest()[:20]} if os.path.exists(os.path.join(d, "x.js")) else {}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ref", required=True); ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", required=True); ap.add_argument("--work", required=True)
    ap.add_argument("--only", default="examples,cold,errors")
    args = ap.parse_args()
    bins = [os.path.abspath(args.ref), os.path.abspath(args.elm)]
    work = os.path.abspath(args.work)
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    homes = []
    for i in range(2):
        homes.append(os.path.join(work, "home%d" % i))
        subprocess.run(["cp", "-r", "--reflink=auto", args.elm_home, homes[i]], check=True)
    failed = 0
    for part in args.only.split(","):
        t = Tally()
        if part in ("examples", "cold"):
            names = examples.NAMES if part == "examples" else ["fib", "dict", "jsondeep", "indirectregex", "parse", "rand", "vec", "consts"]
            for name in names:
                t.check(name, *(example(name, b, work, h, part == "cold") for b, h in zip(bins, homes)))
        else:
            for name in list(ERRORS) + ["corrupt " + c for c in CORRUPT]:
                for report in ([], ["--report=json"]):
                    res = [error(name, b, work, h, report) for b, h in zip(bins, homes)]
                    t.check(" ".join([name] + report), *res)
                    if not report:
                        print("-- %s: exit %d, %d bytes of report%s" % (name, res[0][0], len(res[0][2]), ", corrupt-file message" if b"Corrupt File" in res[0][2] else ""))
        t.line(part)
        failed += t.differ
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
