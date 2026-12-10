#!/usr/bin/env python3
"""FIX-tyext tests.  python3 ficus-tests/tyext/run.py --elm FICUS --ref ELM0193 --elm-home DIR

(1) An unannotated recursive group is generalized as a whole only in a .fic module; a .elm module gets Elm 0.19.3's
    verdict (and error title).
(2) elm/compiler#2368: an interface newer than d.dat (a build stopped between the two writes) must not be trusted.
Standard library only."""
import argparse, glob, json, os, re, shutil, subprocess, tempfile, time

TITLE = re.compile(r"-- ([A-Z][A-Z0-9 '\-/]+?) -{10,}")


def pair(a, b):
    return """%s list =
    case list of
        [] ->
            []

        x :: rest ->
            x :: %s rest
""" % (a, b)


GROUP = pair("evens", "odds") + "\n\n" + pair("odds", "evens")
MODULE = "module Main exposing (..)\n\n\n"


def use(name, fn, ty, lit):
    return "\n\n%s : List %s\n%s =\n    %s [ %s ]\n" % (name, ty, name, fn, lit)


LET = """

both : ( List Int, List String )
both =
    let
%s
    in
    ( evens [ 1 ], odds [ "a" ] )
""" % "\n".join("        " + l if l else "" for l in GROUP.splitlines())

SELF = MODULE + """keep list =
    case list of
        [] ->
            []

        x :: rest ->
            x :: keep rest
""" + use("ints", "keep", "Int", "1") + use("strings", "keep", "String", '"a"')

# name -> (source, Elm 0.19.3 accepts, a .fic module accepts)
TYPES = {
    "two-types": (MODULE + GROUP + use("ints", "evens", "Int", "1") + use("strings", "odds", "String", '"a"'), False, True),
    "two-types-one-name": (MODULE + GROUP + use("ints", "evens", "Int", "1") + use("strings", "evens", "String", '"a"'), False, True),
    "two-types-let": (MODULE + LET.lstrip("\n"), False, True),
    "one-type": (MODULE + GROUP + use("ints", "evens", "Int", "1") + use("more", "odds", "Int", "2"), True, True),
    "one-use": (MODULE + GROUP + use("strings", "odds", "String", '"a"'), True, True),
    "self-recursion": (SELF, True, True),
}

failed = []
count = 0


def check(name, ok, detail=""):
    global count
    count += 1
    if not ok:
        failed.append(name)
        print("FAIL %s %s" % (name, detail))


def project(elm, files):
    d = tempfile.mkdtemp(prefix="tyext-")
    for f, text in files.items():
        write(d, f, text)
    version = re.findall(r"\d+\.\d+\.\d+", subprocess.run([elm, "--version"], capture_output=True, text=True).stdout)
    write(d, "elm.json", json.dumps({
        "type": "application", "source-directories": ["."], "elm-version": version[-1] if version else "0.19.3",
        "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}},
        "test-dependencies": {"direct": {}, "indirect": {}}}))
    return d


def write(d, name, text):
    with open(os.path.join(d, name), "w") as f:
        f.write(text)


def make(elm, d, target, home, output="/dev/null"):
    p = subprocess.run([elm, "make", target, "--output=" + output], cwd=d, env=dict(os.environ, ELM_HOME=home),
                       capture_output=True, text=True, timeout=300)
    return p.returncode == 0, sorted(set(TITLE.findall(p.stderr))), p.stderr


def types(a):
    for name, (source, elm_ok, fic_ok) in TYPES.items():
        d = project(a.ref, {"Main.elm": source})
        ref_ok, ref_titles, err = make(a.ref, d, "Main.elm", a.elm_home)
        shutil.rmtree(d)
        check(name + " 0.19.3", ref_ok == elm_ok, err[:600])
        for ext, want, titles in (("elm", ref_ok, ref_titles), ("fic", fic_ok, [])):
            for out in ("/dev/null", "x.types"):      # the plain and the typed type check
                d = project(a.elm, {"Main." + ext: source})
                ok, got, err = make(a.elm, d, "Main." + ext, a.elm_home, out)
                shutil.rmtree(d)
                check("%s .%s %s" % (name, ext, out), ok == want and (ok or got == titles), "%s %s" % (got, err[:600]))


MAIN = """module Main exposing (main)

import Mid


main : Program () Int ()
main =
    Platform.worker
        { init = \\_ -> ( Mid.y + 1, Cmd.none )
        , update = \\_ model -> ( model, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""
MID = "module Mid exposing (y)\n\nimport Foo\n\n\ny : Int\ny =\n    Foo.x + 1\n"
FOO = "module Foo exposing (x)\n\n\nx : Int\nx =\n    1\n"
FOO_STRING = 'module Foo exposing (x)\n\n\nx : String\nx =\n    "1"\n'


def stuff(d, name):
    found = glob.glob(os.path.join(d, "elm-stuff", "*", name))
    return found[0] if len(found) == 1 else None


def built(a):
    d = project(a.elm, {"Main.elm": MAIN, "Mid.elm": MID, "Foo.elm": FOO})
    ok, _, err = make(a.elm, d, "Main.elm", a.elm_home, "x.js")
    assert ok, err
    return d


def edit(d, name, text):
    time.sleep(1.1)
    write(d, name, text)


def cache(a):
    # a plain edit of a dependency's type
    d = built(a)
    edit(d, "Foo.elm", FOO_STRING)
    ok, got, err = make(a.elm, d, "Main.elm", a.elm_home, "x.js")
    check("edit", not ok and got == ["TYPE MISMATCH"], err[:600])
    shutil.rmtree(d)

    # new Foo.elmi beside the old d.dat; twice, to see that a failed rebuild does not make the cache trusted
    d = built(a)
    shutil.copy(stuff(d, "d.dat"), os.path.join(d, "d.backup"))
    edit(d, "Foo.elm", FOO_STRING)
    ok, _, err = make(a.elm, d, "Foo.elm", a.elm_home)
    assert ok, err
    shutil.copy(os.path.join(d, "d.backup"), stuff(d, "d.dat"))
    for turn in ("first", "second"):
        ok, got, err = make(a.elm, d, "Main.elm", a.elm_home, "x.js")
        check("stale d.dat, %s build" % turn, not ok and got == ["TYPE MISMATCH"], err[:600])
    edit(d, "Foo.elm", FOO)
    ok, _, err = make(a.elm, d, "Main.elm", a.elm_home, "x.js")
    check("stale d.dat, repaired", ok, err[:600])
    shutil.rmtree(d)

    # the mark of a build that was stopped while writing it
    d = built(a)
    write(d, os.path.join(os.path.dirname(stuff(d, "d.dat")), "ficus-iface"), "")
    ok, _, err = make(a.elm, d, "Main.elm", a.elm_home, "x.js")
    check("empty mark", ok, err[:600])
    shutil.rmtree(d)

    # a build that was not stopped still reuses its modules
    d = built(a)
    for _ in range(2):
        edit(d, "Foo.elm", FOO.replace("    1", "    2"))
        make(a.elm, d, "Main.elm", a.elm_home, "x.js")
    before = os.stat(stuff(d, "Mid.elmo")).st_mtime_ns
    time.sleep(1.1)
    ok, _, err = make(a.elm, d, "Main.elm", a.elm_home, "x.js")
    check("reuse", ok and os.stat(stuff(d, "Mid.elmo")).st_mtime_ns == before, err[:600])
    shutil.rmtree(d)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--elm", required=True)
    p.add_argument("--ref", required=True)
    p.add_argument("--elm-home", required=True)
    a = p.parse_args()
    a.elm, a.ref, a.elm_home = map(os.path.abspath, (a.elm, a.ref, a.elm_home))
    types(a)
    cache(a)
    print("tyext: %d checks, %d failed" % (count, len(failed)))
    raise SystemExit(1 if failed else 0)


main()
