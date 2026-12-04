#!/usr/bin/env python3
"""run.py --elm FICUS --elm-home DIR -- CACHE-1: the package cache that Ficus shares with Elm, and names without primes.

DIR holds a copy of elm-home-difftest/0.19.3 (it is written to). Checks: Ficus's and Elm's JavaScript of a virtual-dom
program parses (node --check) when Ficus fills the cache first, when Elm does, and when they alternate; Ficus reads and
writes artifacts-ficus.dat only; a damaged or short cache file ends in a rebuild or an error, not a hang (upstream f5406f6e,
elm/compiler issue 2367). A primed name, x', is rejected as by Elm 0.19.3, in .elm and .fic, with Elm's report; f'a'
stays a call.

A failing check prints "FAIL name" and, indented by four spaces, its reason and the time of every command it ran under the
fixed timeout; the gate step prints those lines (the log file is deleted with the run directory)."""
import argparse, glob, hashlib, os, shutil, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
TIMEOUT = 60

A = """module A exposing (main)

import B
import Html


main =
    Html.div [] [ Html.text B.x ]
"""
B = """module B exposing (x)


x =
    "x"
"""

checks = fails = 0
times = []      # the commands under TIMEOUT since the last check


def timed(what, cmd, **kw):
    """subprocess.run under TIMEOUT, its time recorded for the next check"""
    t = time.monotonic()
    try:
        return subprocess.run(cmd, timeout=TIMEOUT, **kw)
    finally:
        times.append("%s %.1f s" % (what, time.monotonic() - t))


def check(name, ok, detail=""):
    global checks, fails
    checks += 1
    if not ok:
        fails += 1
    print("%s %s" % ("ok  " if ok else "FAIL", name))
    if not ok:
        reason = detail[-2000:].strip() or "the condition of the check is false (no output)"
        if times:
            reason += "\ntimes (limit %d s each): %s" % (TIMEOUT, ", ".join(times))
        print("\n".join("    " + l for l in reason.splitlines()))
    del times[:]
    sys.stdout.flush()


def elm0193():
    d = HERE
    while d != os.path.dirname(d):
        p = os.path.join(d, "bin", "elm0193")
        if os.path.exists(p):
            return p
        d = os.path.dirname(d)
    sys.exit("cache: bin/elm0193 not found")


class Run:
    def __init__(self, args):
        self.ficus = os.path.abspath(args.elm)
        self.elm = elm0193()
        self.work = tempfile.mkdtemp(prefix="cache.")
        home = os.path.join(os.path.abspath(args.elm_home), "0.19.3")
        self.pristine = os.path.join(self.work, "pristine")
        shutil.copytree(home, self.pristine, ignore=shutil.ignore_patterns("artifacts*.dat"))
        self.home = os.path.join(self.work, "home")
        self.proj = os.path.join(self.work, "proj")
        os.makedirs(os.path.join(self.proj, "src"))
        shutil.copy(os.path.join(HERE, "elm.json"), self.proj)
        for n, t in (("A", A), ("B", B)):
            with open(os.path.join(self.proj, "src", n + ".elm"), "w") as f:
                f.write(t)

    def reset(self):
        shutil.rmtree(self.home, ignore_errors=True)
        shutil.copytree(self.pristine, self.home)
        self.clean()

    def clean(self):
        shutil.rmtree(os.path.join(self.proj, "elm-stuff"), ignore_errors=True)

    def make(self, compiler, out="out.js"):
        """(exit status or None for a time out, output text)"""
        env = dict(os.environ, ELM_HOME=self.home, FICUS_HOME=self.home)
        path = os.path.join(self.proj, out)
        if os.path.exists(path):
            os.remove(path)
        try:
            p = timed("make", [compiler, "make", "src/A.elm", "--output=" + out], cwd=self.proj, env=env,
                      stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        except subprocess.TimeoutExpired:
            return None, "time out after %d s" % TIMEOUT
        return p.returncode, p.stdout.decode("utf-8", "replace")

    def good(self, name, compiler):
        code, text = self.make(compiler)
        if code != 0:
            check(name, False, "exit %s\n%s" % (code, text))
            return None
        path = os.path.join(self.proj, "out.js")
        try:
            p = timed("node --check", ["node", "--check", path], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        except subprocess.TimeoutExpired:
            check(name, False, "node --check: time out after %d s" % TIMEOUT)
            return None
        check(name, p.returncode == 0, "node --check: exit %d\n%s" % (p.returncode, p.stdout.decode("utf-8", "replace")))
        with open(path, "rb") as f:
            return f.read()

    def dats(self, name):
        return sorted(glob.glob(os.path.join(self.home, "**", name), recursive=True))

    def sums(self, name):
        return {p: hashlib.sha256(open(p, "rb").read()).hexdigest() for p in self.dats(name)}


def order(r, label, compilers):
    r.reset()
    outputs = []
    for i, who in enumerate(compilers):
        r.clean()
        before_elm, before_ficus = r.sums("artifacts.dat"), r.sums("artifacts-ficus.dat")
        outputs.append(r.good("%s: build %d (%s), node --check" % (label, i + 1, who), r.ficus if who == "ficus" else r.elm))
        if who == "ficus":
            check("%s: build %d leaves Elm's artifacts.dat" % (label, i + 1), r.sums("artifacts.dat") == before_elm,
                  "an artifacts.dat was written, changed or removed")
            check("%s: build %d has artifacts-ficus.dat" % (label, i + 1), len(r.dats("artifacts-ficus.dat")) > 0,
                  "no artifacts-ficus.dat in ELM_HOME")
        else:
            check("%s: build %d leaves artifacts-ficus.dat" % (label, i + 1), r.sums("artifacts-ficus.dat") == before_ficus,
                  "an artifacts-ficus.dat was written, changed or removed")
    check(label + ": every output equals the first", all(o is not None and o == outputs[0] for o in outputs),
          "output sizes (None: no output): %s" % [None if o is None else len(o) for o in outputs])


def damage(r):
    r.reset()
    first = r.good("damage: first build", r.ficus)

    # Elm's file is not read: garbage in it changes nothing
    for p in r.dats("artifacts-ficus.dat"):
        with open(p[:-len("artifacts-ficus.dat")] + "artifacts.dat", "wb") as f:
            f.write(b"\x01\x02\x03")
    r.clean()
    code, text = r.make(r.ficus)
    check("damage: garbage in artifacts.dat is not read", code == 0 and "Corrupt File" not in text, text)

    for size in (0, 5, None):
        what = "half" if size is None else "%d bytes" % size
        files = r.dats("artifacts-ficus.dat")
        for p in files:
            os.truncate(p, os.path.getsize(p) // 2 if size is None else size)
        r.clean()
        code, text = r.make(r.ficus)
        same = code == 0 and open(os.path.join(r.proj, "out.js"), "rb").read() == first
        check("damage: artifacts-ficus.dat cut to %s: rebuild, same output" % what, bool(files) and same,
              "files cut %d, exit %s, output %s\n%s" % (len(files), code, "equal" if same else "not equal or missing", text))

    # the project's own cache files (upstream 2367): any end but a hang
    for name in ("B.elmi", "B.elmo", "d.dat", "i.dat", "o.dat"):
        for size in (0, 5):
            r.clean()
            r.make(r.ficus)
            found = glob.glob(os.path.join(r.proj, "elm-stuff", "**", name), recursive=True)
            for p in found:
                os.truncate(p, size)
            # a changed A is compiled again, so B's interface is read
            with open(os.path.join(r.proj, "src", "A.elm"), "a") as f:
                f.write("\n")
            code, text = r.make(r.ficus)
            check("damage: %s cut to %d bytes: no hang, no crash" % (name, size),
                  bool(found) and code in (0, 1), "found %d, exit %s\n%s" % (len(found), code, text))


# name, text after the imports, accepted by Elm
PRIMES = [
    ("definition", "x' =\n    1\n\n\nmain =\n    Html.text \"\"\n", False),
    ("function", "f x' =\n    1\n\n\nmain =\n    Html.text \"\"\n", False),
    ("use", "x =\n    1\n\n\nmain =\n    Html.text (String.fromInt x')\n", False),
    ("call with a Char", "f c =\n    String.fromChar c\n\n\nmain =\n    Html.text (f'a')\n", True),
]


def primes(r):
    r.reset()
    src = os.path.join(r.proj, "src")
    elm_file, fic_file = os.path.join(src, "A.elm"), os.path.join(src, "A.fic")
    for name, body, accepted in PRIMES:
        text = "module A exposing (main)\n\nimport Html\n\n\n" + body

        def report(compiler, path):
            with open(path, "w") as f:
                f.write(text)
            r.clean()
            env = dict(os.environ, ELM_HOME=r.home, FICUS_HOME=r.home)
            try:
                p = timed("make " + os.path.basename(path), [compiler, "make", os.path.relpath(path, r.proj), "--output=out.js",
                          "--report=json"], cwd=r.proj, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            except subprocess.TimeoutExpired:
                return None, "time out after %d s" % TIMEOUT
            finally:
                os.remove(path)
            return p.returncode, p.stderr.decode("utf-8", "replace").replace("A.fic", "A.elm")

        want = report(r.elm, elm_file)
        check("prime, %s: elm0193 %s" % (name, "accepts" if accepted else "rejects"), want[0] == (0 if accepted else 1), want[1])
        for path in (elm_file, fic_file):
            got = report(r.ficus, path)
            ext = os.path.splitext(path)[1]
            same = got[0] == want[0] and (accepted or got[1] == want[1])
            check("prime, %s: %s as elm0193" % (name, ext), same, "exit %s\n%s\nelm: %s" % (got[0], got[1], want[1]))
    with open(elm_file, "w") as f:
        f.write(A)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", required=True)
    r = Run(ap.parse_args())
    try:
        order(r, "ficus first", ["ficus", "elm"])
        order(r, "elm first", ["elm", "ficus"])
        order(r, "alternating", ["ficus", "elm", "ficus", "elm", "ficus"])
        damage(r)
        primes(r)
    finally:
        shutil.rmtree(r.work, ignore_errors=True)
    print("cache: %d checks, %d fail" % (checks, fails))
    sys.exit(1 if fails else 0)


main()
