#!/usr/bin/env python3
"""run.py --elm FIRMIANA --elm-home DIR [--old FIRMIANA] -- CACHE-1: the package cache that Firmiana shares with Elm, and names
without primes. CACHE-4: cached files say which Firmiana build made them.

DIR holds a copy of elm-home-difftest/0.19.3 (it is written to). Checks: Firmiana's and Elm's JavaScript of a virtual-dom
program parses (node --check) when Firmiana fills the cache first, when Elm does, and when they alternate; Firmiana reads and
writes artifacts-firmiana.dat only; a damaged or short cache file ends in a rebuild or an error, not a hang (upstream f5406f6e,
elm/compiler issue 2367). A primed name, x', is rejected as by Elm 0.19.3, in .elm and .fmn, with Elm's report; f'a'
stays a call.

INTEG-42: a damaged interface file that blocks a module ends in the CORRUPT CACHE report and exit status 1; a native build
repairs it.

CACHE-4: d.dat and artifacts-firmiana.dat start with the build's stamp. Files of another build (the stamp rewritten: older,
newer, none, damaged; their content and that of the other cache files replaced by garbage, so that decoding any would show)
are compiled again without a message and the stamp is written; a build killed at several times, files another build keeps
rewriting, the same build twice, the repl and a C build's cache directory; Elm's own files stay as they are. With --old, a
second Firmiana (of another stamp or none) builds between two builds of the one under test.

A failing check prints "FAIL name" and, indented by four spaces, its reason and the time of every command it ran under the
fixed timeout; the gate step prints those lines (the log file is deleted with the run directory)."""
import argparse, glob, hashlib, os, shutil, subprocess, sys, tempfile, threading, time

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
        self.firmiana = os.path.abspath(args.elm)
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
        env = dict(os.environ, ELM_HOME=self.home, FIRMIANA_HOME=self.home)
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
        before_elm, before_firmiana = r.sums("artifacts.dat"), r.sums("artifacts-firmiana.dat")
        outputs.append(r.good("%s: build %d (%s), node --check" % (label, i + 1, who), r.firmiana if who == "firmiana" else r.elm))
        if who == "firmiana":
            check("%s: build %d leaves Elm's artifacts.dat" % (label, i + 1), r.sums("artifacts.dat") == before_elm,
                  "an artifacts.dat was written, changed or removed")
            check("%s: build %d has artifacts-firmiana.dat" % (label, i + 1), len(r.dats("artifacts-firmiana.dat")) > 0,
                  "no artifacts-firmiana.dat in ELM_HOME")
        else:
            check("%s: build %d leaves artifacts-firmiana.dat" % (label, i + 1), r.sums("artifacts-firmiana.dat") == before_firmiana,
                  "an artifacts-firmiana.dat was written, changed or removed")
    check(label + ": every output equals the first", all(o is not None and o == outputs[0] for o in outputs),
          "output sizes (None: no output): %s" % [None if o is None else len(o) for o in outputs])


def damage(r):
    r.reset()
    first = r.good("damage: first build", r.firmiana)

    # Elm's file is not read: garbage in it changes nothing
    for p in r.dats("artifacts-firmiana.dat"):
        with open(p[:-len("artifacts-firmiana.dat")] + "artifacts.dat", "wb") as f:
            f.write(b"\x01\x02\x03")
    r.clean()
    code, text = r.make(r.firmiana)
    check("damage: garbage in artifacts.dat is not read", code == 0 and "Corrupt File" not in text, text)

    for size in (0, 5, None):
        what = "half" if size is None else "%d bytes" % size
        files = r.dats("artifacts-firmiana.dat")
        for p in files:
            os.truncate(p, os.path.getsize(p) // 2 if size is None else size)
        r.clean()
        code, text = r.make(r.firmiana)
        same = code == 0 and open(os.path.join(r.proj, "out.js"), "rb").read() == first
        check("damage: artifacts-firmiana.dat cut to %s: rebuild, same output" % what, bool(files) and same,
              "files cut %d, exit %s, output %s\n%s" % (len(files), code, "equal" if same else "not equal or missing", text))

    # the project's own cache files (upstream 2367): any end but a hang
    for name in ("B.elmi", "B.elmo", "d.dat", "i.dat", "o.dat"):
        for size in (0, 5):
            r.clean()
            r.make(r.firmiana)
            found = glob.glob(os.path.join(r.proj, "elm-stuff", "**", name), recursive=True)
            for p in found:
                os.truncate(p, size)
            # a changed A is compiled again, so B's interface is read
            with open(os.path.join(r.proj, "src", "A.elm"), "a") as f:
                f.write("\n")
            code, text = r.make(r.firmiana)
            check("damage: %s cut to %d bytes: no hang, no crash" % (name, size),
                  bool(found) and code in (0, 1), "found %d, exit %s\n%s" % (len(found), code, text))


# INTEG-42: a damaged interface file ---------------------------------------------------------------------------------

PROGRAM = """
main : Program () () ()
main =
    Platform.worker { init = \\_ -> ( (), Cmd.none ), update = \\_ m -> ( m, Cmd.none ), subscriptions = \\_ -> Sub.none }
"""
FOO = "module Foo exposing (x)\n\n\nx : Int\nx =\n    1\n"
MID = "module Mid exposing (y)\n\nimport Foo\n\n\ny : Int\ny =\n    Foo.x\n"
MAIN = "module %s exposing (main)\n\nimport %s\n\n\nz : Int\nz =\n    %s\n\n" + PROGRAM
ALONE = "module Main exposing (main)\n\n" + PROGRAM
PACKAGE = ('{"type":"package","name":"author/project","summary":"s","license":"BSD-3-Clause","version":"1.0.0",'
           '"exposed-modules":["A"],"elm-version":"0.19.0 <= v < 0.20.0",'
           '"dependencies":{"elm/core":"1.0.0 <= v < 2.0.0"},"test-dependencies":{}}')
EXPOSED = "module A exposing (y)\n\n{-| A\n\n@docs y\n\n-}\n\nimport B\n\n\n{-| y -}\ny : Int\ny =\n    B.x\n"


def blocked(r):
    """a module whose interface file is damaged and that is not compiled again blocks its importers: the CORRUPT CACHE
    report and exit status 1 (before: an internal error, a root missing without a word, or "Success!" for a package)"""
    r.reset()
    proj = os.path.join(r.work, "blocked")
    env = dict(os.environ, ELM_HOME=r.home, FIRMIANA_HOME=r.home)

    def new(files):
        shutil.rmtree(proj, ignore_errors=True)
        for name, text in files.items():
            os.makedirs(os.path.dirname(os.path.join(proj, name)), exist_ok=True)
            with open(os.path.join(proj, name), "w") as f:
                f.write(text)
        if "elm.json" not in files:
            shutil.copy(os.path.join(HERE, "elm.json"), proj)

    def make(*args):
        try:
            p = timed("make", [r.firmiana, "make"] + list(args), cwd=proj, env=env, stdout=subprocess.PIPE,
                      stderr=subprocess.STDOUT)
        except subprocess.TimeoutExpired:
            return None, "time out after %d s" % TIMEOUT
        return p.returncode, p.stdout.decode("utf-8", "replace")

    def empty(name):
        found = glob.glob(os.path.join(proj, "elm-stuff", "**", name), recursive=True)
        for p in found:
            os.truncate(p, 0)
        return len(found) == 1

    def edit(name):
        with open(os.path.join(proj, name), "a") as f:
            f.write("\n")

    def case(name, files, args, damaged, edited=None, output=None):
        new(files)
        first = make(*[a for a in args if not a.startswith("--docs")])
        ok = first[0] == 0 and empty(damaged)
        check("blocked, %s: first build" % name, ok, first[1])
        if edited:
            edit(edited)
        for i in (1, 2):
            if output and os.path.exists(os.path.join(proj, output)):
                os.remove(os.path.join(proj, output))
            code, text = make(*args)
            left = output and os.path.exists(os.path.join(proj, output))
            check("blocked, %s: build %d reports CORRUPT CACHE, exit 1" % (name, i),
                  code == 1 and "-- CORRUPT CACHE" in text and "Success" not in text and "compiler bug" not in text and not left,
                  "exit %s%s\n%s" % (code, ", %s written" % output if left else "", text))

    foo = {"src/Foo.elm": FOO}
    app = dict(foo, **{"src/Main.elm": MAIN % ("Main", "Foo", "Foo.x")})
    case("a root", app, ["src/Main.elm", "--output=out.js"], "Foo.elmi", edited="src/Main.elm", output="out.js")
    middle = dict(foo, **{"src/Mid.elm": MID, "src/Main.elm": MAIN % ("Main", "Mid", "Mid.y")})
    case("a module in the middle", middle, ["src/Main.elm", "--output=out.js"], "Foo.elmi", edited="src/Mid.elm",
         output="out.js")
    outside = dict(foo, **{"ext/Main.elm": MAIN % ("Main", "Foo", "Foo.x")})
    case("a root outside the source directories", outside, ["ext/Main.elm", "--output=out.js"], "Foo.elmi",
         output="out.js")
    two = dict(foo, **{"src/Main.elm": ALONE, "ext/Other.elm": MAIN % ("Other", "Foo", "Foo.x")})
    case("the second of two roots", two, ["src/Main.elm", "ext/Other.elm", "--output=out.js"], "Foo.elmi", output="out.js")
    package = {"elm.json": PACKAGE, "src/A.elm": EXPOSED, "src/B.elm": "module B exposing (x)\n\n\nx : Int\nx =\n    1\n"}
    case("a package", package, [], "B.elmi", edited="src/A.elm")
    case("a package's docs", package, ["--docs=docs.json"], "B.elmi", output="docs.json")

    # beside an error of its own, a blocked module is left to that error's report
    new(dict(middle, **{"src/Bad.elm": "module Bad exposing (b)\n\n\nb : Int\nb =\n    2\n",
                        "src/Main.elm": MAIN % ("Main", "Bad\nimport Mid", "Mid.y + Bad.b")}))
    first = make("src/Main.elm", "--output=out.js")
    damaged = empty("Foo.elmi")
    edit("src/Mid.elm")
    with open(os.path.join(proj, "src", "Bad.elm"), "a") as f:
        f.write("\n\nc : Int\nc =\n    \"c\"\n")
    code, text = make("src/Main.elm", "--output=out.js")
    check("blocked, beside a type error: the type error alone", first[0] == 0 and damaged and code == 1
          and "-- TYPE MISMATCH" in text and "CORRUPT CACHE" not in text, "exit %s\n%s" % (code, text))

    # a build to C compiles every module again: it repairs the file and succeeds
    new(app)
    first = make("src/Main.elm", "--output=prog")
    damaged = empty("Foo.elmi")
    edit("src/Main.elm")
    if first[0] == 0:
        os.remove(os.path.join(proj, "prog"))
    code, text = make("src/Main.elm", "--output=prog")
    check("blocked: a native build recovers", first[0] == 0 and damaged and code == 0
          and os.path.exists(os.path.join(proj, "prog")) and "CORRUPT CACHE" not in text,
          "exit %s\n%s\n%s" % (code, first[1], text))


# CACHE-4 ------------------------------------------------------------------------------------------------------------

MARK = b"\xff\xff\xff\xfffirmiana-stamp "
GARBAGE = b"\x01\x02\x03" * 40
# what stands where this build's header was (None: no header, as a Firmiana without stamps writes)
OTHERS = [("an older build's stamp", MARK + b"0.0.1 00000000\n"),
          ("a newer build's stamp", MARK + b"9.9.9 ffffffff\n"),
          ("a dirty build's stamp", MARK + b"0.1.0-dev 00000000+dirty 1 2000-01-01 00:00:00 UTC\n"),
          ("no stamp", None),
          ("a stamp cut short", MARK[:9]),
          ("a damaged stamp", b"\xff\xff\xff\xfffirmiana-stamq 0\n"),
          ("an empty file", b"")]


def read(path):
    with open(path, "rb") as f:
        return f.read()


def stamp_of(path):
    """the header line of a stamped file, or None"""
    data = read(path)
    if not data.startswith(MARK):
        return None
    return data[:data.index(b"\n", len(MARK)) + 1]


def replace(path, data):
    with open(path + ".test-tmp", "wb") as f:
        f.write(data)
    os.replace(path + ".test-tmp", path)


def stamped_files(r):
    return glob.glob(os.path.join(r.proj, "elm-stuff", "*-firmiana*", "d.dat")) + r.dats("artifacts-firmiana.dat")


def cache_files(r):
    """every file Firmiana caches, with what changes when it is written"""
    found = r.dats("artifacts-firmiana.dat")
    for pattern in ("*.dat", "*.elmi", "*.elmo"):
        found += glob.glob(os.path.join(r.proj, "elm-stuff", "*-firmiana*", pattern))
    return {p: (os.stat(p).st_ino, os.stat(p).st_mtime_ns) for p in found}


def elm_files(r):
    """what belongs to Elm: the package home without Firmiana's files and locks, and Elm's elm-stuff"""
    found = {}
    for root in (r.home, os.path.join(r.proj, "elm-stuff", "0.19.3")):
        for d, dirs, names in os.walk(root):
            dirs[:] = [x for x in dirs if x != "repl"]
            for n in names:
                if n != "artifacts-firmiana.dat" and n != "lock":
                    p = os.path.join(d, n)
                    found[p] = hashlib.sha256(read(p)).hexdigest()
    return found


def clean_firmiana(r):
    """remove Firmiana's cache directories of the project, not Elm's"""
    for d in glob.glob(os.path.join(r.proj, "elm-stuff", "*-firmiana*")):
        shutil.rmtree(d)


def foreign(r, header, garbage=True, which=None):
    """give the stamped files another build's header; with garbage, nothing in them or beside them can be decoded"""
    for p in stamped_files(r) if which is None else which:
        data = read(p)
        ours = stamp_of(p) or b""      # no stamp: the tests that need one have failed by now
        body = GARBAGE if garbage else data[len(ours):]
        replace(p, b"" if header == b"" else (header or b"") + body)
    if garbage and which is None:
        for p in cache_files(r):
            if os.path.basename(p) not in ("d.dat", "artifacts-firmiana.dat"):
                replace(p, GARBAGE)


def rebuilt(r, name, first, compiles=2):
    """build: exit 0, no message of a bad file, the output of a clean build, the project's modules compiled"""
    code, text = r.make(r.firmiana)
    path = os.path.join(r.proj, "out.js")
    quiet = "Corrupt" not in text and "corrupt" not in text
    same = code == 0 and os.path.exists(path) and read(path) == first
    compiled = compiles is None or ("Compiled %d module" % compiles) in text
    check(name, same and quiet and compiled, "exit %s, output %s, %s modules compiled\n%s"
          % (code, "equal" if same else "not equal or missing", "expected" if compiled else "not the expected", text))


def stamps(r, old):
    r.reset()
    r.good("stamp: Elm builds first", r.elm)
    elm_before = elm_files(r)
    first = r.good("stamp: clean build", r.firmiana)
    files = stamped_files(r)
    ours = {stamp_of(p) for p in files}
    check("stamp: d.dat and every artifacts-firmiana.dat carry one stamp", len(files) > 1 and len(ours) == 1 and None not in ours,
          "files %d, stamps %s" % (len(files), ours))
    ours = ours.pop()

    # the same build twice: nothing is compiled, no package or module file is written
    before = cache_files(r)
    code, text = r.make(r.firmiana)
    changed = sorted(os.path.basename(p) for p, v in cache_files(r).items() if before.get(p) != v)
    check("stamp: the same build twice compiles nothing", code == 0 and "Compiling (" not in text and "Verifying" not in text
          and set(changed) <= {"d.dat"} and read(os.path.join(r.proj, "out.js")) == first,
          "exit %s, written %s\n%s" % (code, changed, text))
    # a second project in the same home: the packages are not compiled again
    before = r.sums("artifacts-firmiana.dat")
    inodes = {p: os.stat(p).st_ino for p in before}
    clean_firmiana(r)
    rebuilt(r, "stamp: a new project in the same home", first)
    check("stamp: a new project leaves the package files", {p: os.stat(p).st_ino for p in r.dats("artifacts-firmiana.dat")} == inodes,
          "an artifacts-firmiana.dat was written again")

    for what, header in OTHERS:
        r.make(r.firmiana)
        foreign(r, header)
        rebuilt(r, "stamp: %s: compiled again, no message" % what, first)
        check("stamp: %s: the stamp is written" % what, {stamp_of(p) for p in stamped_files(r)} == {ours},
              "stamps %s" % {stamp_of(p) for p in stamped_files(r)})
        # intact files of the other build: compiled again all the same
        foreign(r, header, garbage=False)
        rebuilt(r, "stamp: %s, files intact: compiled again" % what, first)

    r.make(r.firmiana)
    project = [p for p in stamped_files(r) if p.endswith("d.dat")]
    before = {p: os.stat(p).st_ino for p in r.dats("artifacts-firmiana.dat")}
    foreign(r, OTHERS[0][1], which=project)
    rebuilt(r, "stamp: another build's d.dat only: the modules are compiled again", first)
    check("stamp: another build's d.dat only: the package files stay",
          {p: os.stat(p).st_ino for p in r.dats("artifacts-firmiana.dat")} == before, "an artifacts-firmiana.dat was written again")

    # this build's stamp on a damaged body: silent
    clean_firmiana(r)
    for p in r.dats("artifacts-firmiana.dat"):
        replace(p, (ours or b"") + GARBAGE)
    rebuilt(r, "stamp: damaged package files under this stamp: compiled again, no message", first)

    elm_after = elm_files(r)
    changed = sorted(p for p in set(elm_before) | set(elm_after) if elm_before.get(p) != elm_after.get(p))
    check("stamp: Elm's own files are untouched", len(elm_before) > 20 and not changed,
          "%d files, changed: %s" % (len(elm_before), changed[:10]))

    stopped(r, first, ours)
    two_builds(r, first)
    other_dirs(r)
    if old:
        old_and_new(r, first, ours, old)


def registry_whole(r):
    """registry.dat is there and Elm 0.19.3 reads it: `elm` has no command that reads it alone, so its size and the one
    decoding Firmiana does (a build that reports nothing of it) stand for it; here: present and not empty"""
    p = registry_path(r)
    return os.path.exists(p) and os.path.getsize(p) > 1000


def registry_cases(r, first):
    """CACHE-5: registry.dat is Elm's file, written whole (temporary file, rename) and made again, with one message, when it is damaged"""
    r.reset()
    r.make(r.firmiana)
    good = read(registry_path(r))
    # a build stopped before the rename leaves the temporary file beside the old registry: nothing reads it
    packages = os.path.dirname(registry_path(r))
    replace(os.path.join(packages, "newregistry123.firmiana-tmp"), GARBAGE)
    r.clean()
    rebuilt(r, "registry: a temporary file left beside registry.dat is not read", first, compiles=None)
    for name, data in (("empty", b""), ("5 bytes", good[:5]), ("half", good[:len(good) // 2]), ("garbage", GARBAGE),
                       ("a byte missing", good[:-1])):
        r.reset()
        replace(registry_path(r), data)
        r.clean()
        code, text = r.make(r.firmiana)
        lines = [l for l in text.splitlines() if "registry.dat" in l and "damaged" in l]
        same = code == 0 and os.path.exists(os.path.join(r.proj, "out.js")) and read(os.path.join(r.proj, "out.js")) == first
        check("registry: registry.dat %s: made again, one message, same output" % name,
              same and len(lines) == 1 and "Corrupt" not in text and registry_whole(r), "exit %s, %d message lines\n%s" % (code, len(lines), text))
        r.clean()
        code, text = r.make(r.firmiana)
        check("registry: registry.dat %s: the next build is silent about it" % name, code == 0 and "damaged" not in text, text)



def registry_path(r):
    return os.path.join(r.home, "0.19.3", "packages", "registry.dat")


def stuff_dirs(r):
    return glob.glob(os.path.join(r.proj, "elm-stuff", "*-firmiana*"))


def _any(r, pattern):
    return bool(glob.glob(pattern))


# CACHE-5: fixed points of a build, by what it has written (not by time: the time of a point moves with the machine's load).
# Each is (name, predicate(r, registry stat at the start)).
def _registry_replaced(r, before):
    try:
        s = os.stat(registry_path(r))
    except OSError:
        return False
    return (s.st_ino, s.st_mtime_ns) != before


POINTS = [
    ("at the start", lambda r, b: True),
    ("registry.dat replaced", _registry_replaced),
    ("elm-stuff made", lambda r, b: bool(stuff_dirs(r))),
    ("first package file", lambda r, b: bool(r.dats("artifacts-firmiana.dat"))),
    ("an .elmi", lambda r, b: any(glob.glob(os.path.join(d, "*.elmi")) for d in stuff_dirs(r))),
    ("an .elmo", lambda r, b: any(glob.glob(os.path.join(d, "*.elmo")) for d in stuff_dirs(r))),
    ("d.dat", lambda r, b: any(os.path.exists(os.path.join(d, "d.dat")) for d in stuff_dirs(r))),
    ("o.dat", lambda r, b: any(os.path.exists(os.path.join(d, "o.dat")) for d in stuff_dirs(r))),
]


def killed(r, point):
    """start a build and kill it the moment `point` (an entry of POINTS) is reached; True when it was killed there"""
    env = dict(os.environ, ELM_HOME=r.home, FIRMIANA_HOME=r.home)
    try:
        st = os.stat(registry_path(r))
        before = (st.st_ino, st.st_mtime_ns)
    except OSError:
        before = None
    p = subprocess.Popen([r.firmiana, "make", "src/A.elm", "--output=out.js"], cwd=r.proj, env=env,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    end = time.monotonic() + TIMEOUT
    while p.poll() is None and time.monotonic() < end:
        if point[1](r, before):
            p.kill()
            break
        time.sleep(0.0005)
    p.kill() if p.poll() is None else None
    p.wait()
    return p.returncode != 0


def stopped(r, first, ours):
    for point in POINTS:
        r.reset()
        killed(r, point)
        rebuilt(r, "stopped: a first build killed at: %s" % point[0], first, compiles=None)
        check("stopped: registry.dat is whole after a build killed at: %s" % point[0], registry_whole(r), "registry.dat is not whole")
    for point in POINTS[2:]:
        r.make(r.firmiana)
        foreign(r, OTHERS[0][1])
        killed(r, point)
        rebuilt(r, "stopped: a build over another build's files killed at: %s" % point[0], first, compiles=None)

    registry_cases(r, first)

    # the states a stop can leave
    stuff = os.path.join(r.proj, "elm-stuff", "0.19.3-firmiana")
    for name in ("o.dat", "i.dat"):
        r.make(r.firmiana)
        os.remove(os.path.join(stuff, name))
        rebuilt(r, "stopped: d.dat without %s" % name, first)
    r.make(r.firmiana)
    os.remove(os.path.join(stuff, "d.dat"))
    for n in ("A.elmi", "A.elmo", "B.elmi", "B.elmo", "i.dat", "o.dat"):
        replace(os.path.join(stuff, n), GARBAGE)
    with open(os.path.join(stuff, "new123-0.firmiana-tmp"), "wb") as f:
        f.write(GARBAGE)
    rebuilt(r, "stopped: files without d.dat", first)
    check("stopped: the temporary file is removed", not glob.glob(os.path.join(stuff, "*.firmiana-tmp")), "left")


def two_builds(r, first):
    """several builds at once in one home, while the package files keep being replaced by another build's"""
    r.reset()
    r.make(r.firmiana)
    projects = []
    for i in range(3):
        d = os.path.join(r.work, "two%d" % i)
        shutil.rmtree(d, ignore_errors=True)
        shutil.copytree(r.proj, d, ignore=shutil.ignore_patterns("elm-stuff", "out.js"))
        projects.append(d)
    packages = r.dats("artifacts-firmiana.dat")
    other = {p: OTHERS[1][1] + GARBAGE for p in packages}
    stop = threading.Event()

    def rewrite():
        while not stop.is_set():
            for p in packages:
                replace(p, other[p])
                if stop.wait(0.02):
                    return

    env = dict(os.environ, ELM_HOME=r.home, FIRMIANA_HOME=r.home)
    writer = threading.Thread(target=rewrite)
    writer.start()
    results = []
    try:
        for _ in range(4):
            for d in projects:
                shutil.rmtree(os.path.join(d, "elm-stuff"), ignore_errors=True)
            running = [subprocess.Popen([r.firmiana, "make", "src/A.elm", "--output=out.js"], cwd=d, env=env,
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT) for d in projects]
            for d, p in zip(projects, running):
                text = p.communicate(timeout=TIMEOUT)[0].decode("utf-8", "replace")
                out = os.path.join(d, "out.js")
                results.append((p.returncode, os.path.exists(out) and read(out) == first, "Corrupt" in text, text))
    finally:
        stop.set()
        writer.join()
    bad = [x for x in results if x[0] != 0 or not x[1] or x[2]]
    check("two builds: 12 builds sharing a home, its files replaced meanwhile", not bad,
          "%d bad, first: exit %s, same output %s\n%s" % ((len(bad),) + (bad[0][0], bad[0][1], bad[0][3]) if bad else (0, 0, 0, "")))


def other_dirs(r):
    """the repl (no project: its own directory in the home) and the -firmiana-core directory of a C build"""
    r.reset()
    env = dict(os.environ, ELM_HOME=r.home, FIRMIANA_HOME=r.home)
    empty = os.path.join(r.work, "empty")
    os.makedirs(empty, exist_ok=True)

    def repl():
        p = timed("repl", [r.firmiana, "repl", "--no-colors"], cwd=empty, env=env, input=b"1 + 1\n:exit\n",
                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        return p.returncode, p.stdout.decode("utf-8", "replace")

    code, text = repl()
    check("repl: 1 + 1", code == 0 and "2 : number" in text, "exit %s\n%s" % (code, text))
    stuff = glob.glob(os.path.join(r.home, "**", "repl", "tmp", "elm-stuff", "*-firmiana*"), recursive=True)
    stamped = [os.path.join(d, "d.dat") for d in stuff] + r.dats("artifacts-firmiana.dat")
    foreign(r, OTHERS[0][1], which=[p for p in stamped if os.path.exists(p)])
    code, again = repl()
    check("repl: another build's files: the same answer, no message", bool(stuff) and code == 0 and again == text
          and {stamp_of(os.path.join(d, "d.dat")) for d in stuff} != {OTHERS[0][1]},
          "directories %d, exit %s\n%s" % (len(stuff), code, again))

    # a C build of a project that names a core package keeps its own directory
    r.reset()
    manifest = os.path.join(r.proj, "elm.json")
    saved = read(manifest)
    try:
        # any mention makes a C build use the directory (CorePackages.mentionsCorePackage); Elm's decoder skips the field
        replace(manifest, saved.replace(b"{", b'{ "note": "elm/file",', 1))
        build = lambda: timed("make x.c", [r.firmiana, "make", "src/A.elm", "--output=x.c"], cwd=r.proj, env=env,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        p = build()
        core = os.path.join(r.proj, "elm-stuff", "0.19.3-firmiana-core")
        d = os.path.join(core, "d.dat")
        ok = p.returncode == 0 and os.path.exists(d)
        check("core directory: a C build", ok, "exit %s\n%s" % (p.returncode, p.stdout.decode("utf-8", "replace")))
        if ok:
            c = read(os.path.join(r.proj, "x.c"))
            replace(d, OTHERS[0][1] + GARBAGE)
            for n in ("A.elmi", "B.elmi", "i.dat", "o.dat"):
                replace(os.path.join(core, n), GARBAGE)
            p = build()
            text = p.stdout.decode("utf-8", "replace")
            check("core directory: another build's files: the same C, no message",
                  p.returncode == 0 and "Corrupt" not in text and read(os.path.join(r.proj, "x.c")) == c, text)
    finally:
        replace(manifest, saved)


def old_and_new(r, first, ours, old):
    """a second Firmiana (of another stamp, or none: it may report our files as corrupt) between two of our builds"""
    r.reset()
    r.clean()
    r.good("old: our build", r.firmiana)
    code, text = r.make(old)
    check("old: the other Firmiana builds over our files", code == 0 and read(os.path.join(r.proj, "out.js")) is not None, text)
    stuff = os.path.join(r.proj, "elm-stuff", "0.19.3-firmiana", "d.dat")
    differs = not os.path.exists(stuff) or stamp_of(stuff) != ours
    rebuilt(r, "old: our build after it", first, compiles=2 if differs else None)
    r.clean()
    code, text = r.make(old)
    check("old: the other Firmiana builds first", code == 0, text)
    rebuilt(r, "old: our build over its files", first, compiles=2 if differs else None)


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
    elm_file, fmn_file = os.path.join(src, "A.elm"), os.path.join(src, "A.fmn")
    for name, body, accepted in PRIMES:
        text = "module A exposing (main)\n\nimport Html\n\n\n" + body

        def report(compiler, path):
            with open(path, "w") as f:
                f.write(text)
            r.clean()
            env = dict(os.environ, ELM_HOME=r.home, FIRMIANA_HOME=r.home)
            try:
                p = timed("make " + os.path.basename(path), [compiler, "make", os.path.relpath(path, r.proj), "--output=out.js",
                          "--report=json"], cwd=r.proj, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            except subprocess.TimeoutExpired:
                return None, "time out after %d s" % TIMEOUT
            finally:
                os.remove(path)
            return p.returncode, p.stderr.decode("utf-8", "replace").replace("A.fmn", "A.elm")

        want = report(r.elm, elm_file)
        check("prime, %s: elm0193 %s" % (name, "accepts" if accepted else "rejects"), want[0] == (0 if accepted else 1), want[1])
        for path in (elm_file, fmn_file):
            got = report(r.firmiana, path)
            ext = os.path.splitext(path)[1]
            same = got[0] == want[0] and (accepted or got[1] == want[1])
            check("prime, %s: %s as elm0193" % (name, ext), same, "exit %s\n%s\nelm: %s" % (got[0], got[1], want[1]))
    with open(elm_file, "w") as f:
        f.write(A)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", required=True)
    ap.add_argument("--old")
    args = ap.parse_args()
    r = Run(args)
    try:
        order(r, "fmn first", ["firmiana", "elm"])
        order(r, "elm first", ["elm", "firmiana"])
        order(r, "alternating", ["firmiana", "elm", "firmiana", "elm", "firmiana"])
        damage(r)
        blocked(r)
        stamps(r, os.path.abspath(args.old) if args.old else None)
        primes(r)
    finally:
        shutil.rmtree(r.work, ignore_errors=True)
    print("cache: %d checks, %d fail" % (checks, fails))
    sys.exit(1 if fails else 0)


main()
