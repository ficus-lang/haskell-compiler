#!/usr/bin/env python3
"""LONG-NAMES: names over 255 bytes. A name is written to the cache with its length; a length of one byte made the file
unreadable (CORRUPT CACHE on the second build). Also the cache files of a module, which are named after it: a module name of
more than 250 bytes made a file name that the file system refuses.

Every program is generated here, built, built again after an edit of Main.fmn (so the other modules come from the cache) and run,
natively, with node and (with WASI_SDK_PATH) under wasmtime:
  names    values, types, constructors, fields, type variables and attached functions whose names are 254, 255, 256 and 1000
           bytes long, in pairs that differ only in the last byte; the native build also divided into files
  modules  module names of 250, 251, 254, 255, 256 and 1000 bytes, in pairs that differ only in the last byte
  refused  what the JavaScript output refuses: the same report on both builds; the native build runs
  elm      a .elm program with long names: the JavaScript of both builds equals the one of bin/elm0193, byte for byte

  run.py --elm PATH [--elm-home DIR] [--only NAME,..] [--keep DIR]
"""
import argparse, os, shutil, subprocess, sys, tempfile

LENGTHS = [254, 255, 256, 1000]
MODULE_LENGTHS = [250, 251, 254, 255, 256, 1000]
ELM_JSON = ('{"type":"application","source-directories":["src"],"elm-version":"0.19.3","dependencies":{"direct":'
            '{"elm/core":"1.0.5","elm/json":"1.1.3"},"indirect":{}},"test-dependencies":{"direct":{},"indirect":{}}}\n')


def long(first, size, last):
    """a name of `size` bytes"""
    return first + "a" * (size - 2) + last


def long_module(size, last):
    """a module name of `size` bytes: parts of at most 100 bytes, so that every source file and folder can be made"""
    parts, rest = [], size
    while rest > 100:
        parts.append("M" + "m" * 89)
        rest -= 91
    parts.append(long("M", rest, last))
    name = ".".join(parts)
    assert len(name) == size
    return name


# PROGRAMS

MAIN = """module Main exposing (main)

import Cli
import Console
import Task exposing (Task)
%(imports)s

run : Task String Int
run =
    Console.printLine (String.join "\\n" ("TAG" :: %(lines)s))
        |> Task.map (\\_ -> 0)


main : Cli.Program
main =
    Cli.program identity run
"""


def names_program(derived=True):
    out, lines, expect = [], [], []
    for n in LENGTHS:
        v, w = long("v", n, "x"), long("v", n, "y")
        t, u = long("T", n, "x"), long("T", n, "y")
        c, d = long("C", n, "x"), long("C", n, "y")
        f, g = long("f", n, "x"), long("f", n, "y")
        tv = long("t", n, "x")
        alike, has, same = long("g", n, "x"), long("h", n, "x"), long("k", n, "x")
        for ty, ctor, m in ((t, c, 10), (u, d, 7)):
            out.append(f"type {ty}\n    = {ctor} Int\n    where\n        eq : {ty} -> {ty} -> Bool\n"
                       f"        eq ({ctor} a) ({ctor} b) =\n            modBy {m} a == modBy {m} b\n\n\n")
        s = long("S", n, "x")
        if derived:          # the JavaScript output does not support derive lines yet
            out.append(f"type {s}\n    = {s} Int\n    where\n        derive compare, toString\n\n\n")
        out.append(f"{v} : Int\n{v} =\n    1\n\n\n{w} : Int\n{w} =\n    2\n\n\n")
        out.append(f"{alike} : {tv} -> {tv} -> Bool\n    where\n        {tv} has eq : {tv} -> {tv} -> Bool\n"
                   f"{alike} a b =\n    eq a b\n\n\n")
        out.append(f"{same} a b =\n    a == b\n\n\n")
        out.append(f"{has} : a -> List a -> Bool\n{has} x xs =\n    List.member x xs\n\n\n")
        out.append(f"show{n} : List String\nshow{n} =\n    let\n        r =\n            {{ {f} = 3, {g} = 4 }}\n\n"
                   f"        local{long('', n, 'z')} y =\n            y + {v}\n    in\n"
                   f"    [ String.fromInt ({v} + 10 * {w} + 100 * r.{f} + 1000 * r.{g} + 10000 * local{long('', n, 'z')} 1)\n"
                   f"    , tf ({c} 3 == {c} 13) ++ tf ({c} 3 == {c} 10) ++ tf ({d} 3 == {d} 10) ++ tf ({d} 3 == {d} 13)\n"
                   f"    , tf ({alike} ({c} 3) ({c} 13)) ++ tf ({alike} ({d} 3) ({d} 13))\n"
                   # on JavaScript an inferred `==` at a type with its own `eq` is refused (the `refused` program has that)
                   + (f"    , tf ({same} ({c} 3) ({c} 13)) ++ tf ({same} \"a\" \"a\")\n" if derived else
                      f"    , tf ({same} 3 3) ++ tf ({same} \"a\" \"a\")\n") +
                   f"    , tf ({has} 2 [ 1, 2 ]) ++ tf ({has} \"x\" [])\n"
                   + (f"    , tf ({long('S', n, 'x')} 1 < {long('S', n, 'x')} 2) ++ {long('S', n, 'x')}.toString ({long('S', n, 'x')} 5)\n"
                      if derived else "")
                   + "    ]\n\n\n")
        lines.append(f"Lib.show{n}")
        expect += ["24321", "TFTF", "TF", "TT", "TF"] + (["T%s 5" % long("S", n, "x")] if derived else [])
    head = "module Lib exposing (%s)\n\n\n" % ", ".join("show%d" % n for n in LENGTHS)
    helper = 'tf : Bool -> String\ntf x =\n    if x then\n        "T"\n\n    else\n        "F"\n\n\n'
    files = {"Lib.fmn": head + helper + "".join(out),
             "Main.fmn": MAIN % {"imports": "import Lib\n", "lines": "List.concat [ %s ]" % ", ".join(lines)}}
    return files, expect


def modules_program():
    files, imports, lines, expect = {}, [], [], []
    for n in MODULE_LENGTHS:
        for last in "xy":
            name = long_module(n, last)
            alias = "A%d%s" % (n, last)
            files[name.replace(".", "/") + ".fmn"] = (
                f"module {name} exposing (T(..), v)\n\n\ntype T\n    = T Int\n    where\n        eq : T -> T -> Bool\n"
                f"        eq (T a) (T c) =\n            modBy 10 a == modBy 10 c\n\n\nv : String\nv =\n    \"{alias}\"\n")
            imports.append(f"import {name} as {alias}\n")
            lines.append(f"{alias}.v")
            lines.append(f"(if {alias}.T 1 == {alias}.T 11 then \"eq\" else \"ne\")")
            expect += [alias, "eq"]
    files["Main.fmn"] = MAIN % {"imports": "".join(sorted(imports)), "lines": "[ %s ]" % ", ".join(lines)}
    return files, expect


def refused_program():
    t, c = long("T", 1000, "x"), long("C", 1000, "x")
    lib = (f"module Lib exposing (big, found)\n\n\ntype {t}\n    = {c} Int\n    where\n"
           f"        compare : {t} -> {t} -> Order\n        compare ({c} a) ({c} d) =\n            Basics.compare d a\n\n"
           f"        eq : {t} -> {t} -> Bool\n        eq ({c} a) ({c} d) =\n            modBy 10 a == modBy 10 d\n\n\n"
           f"big : Int -> String\nbig n =\n    case List.maximum [ ( {c} n, {c} 2, {c} 3 ) ] of\n        Just _ ->\n"
           f"            \"a\"\n\n        Nothing ->\n            \"b\"\n\n\n"
           f"found : Int -> String\nfound n =\n    if List.member ({c} n) [ {c} 11 ] then\n        \"in\"\n\n"
           f"    else\n        \"out\"\n")
    files = {"Lib.fmn": lib,
             "Main.fmn": MAIN % {"imports": "import Lib\n", "lines": "[ Lib.big 3, Lib.found 1 ]"}}
    return files, ["a", "in"]


def elm_program():
    out, items = [], []
    for n in LENGTHS:
        for last in "xy":
            v, t, c, f = long("v", n, last), long("T", n, last), long("C", n, last), long("f", n, last)
            out.append(f"type {t}\n    = {c} {{ {f} : Int }}\n\n\n{v} : {t} -> Int\n{v} ({c} r) =\n    r.{f}\n\n\n")
            items.append(f"Lib.{v} (Lib.{c} {{ {f} = 1 }})")
    lib = "module Lib exposing (..)\n\n\n" + "".join(out)
    main = ("module Main exposing (main)\n\nimport Lib\n\n\nmain =\n    let\n        _ =\n            Debug.log \"r\"\n"
            "                [ %s ]\n\n        _ =\n            \"TAG\"\n    in\n    Platform.worker\n"
            "        { init = \\() -> ( (), Cmd.none )\n        , update = \\_ m -> ( m, Cmd.none )\n"
            "        , subscriptions = \\_ -> Sub.none\n        }\n" % "\n                , ".join(items))
    return {"Lib.elm": lib, "Main.elm": main}, []


# RUN

def write(d, files, tag):
    for name, text in files.items():
        path = os.path.join(d, "src", name)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as h:
            h.write(text.replace('"TAG"', '"%s"' % tag))
    with open(os.path.join(d, "elm.json"), "w") as h:
        h.write(ELM_JSON)


def run(cmd, cwd, env, limit=600):
    try:
        p = subprocess.run(cmd, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=limit)
    except subprocess.TimeoutExpired:
        return 124, "", "time limit"
    return p.returncode, p.stdout.decode("utf-8", "replace"), p.stderr.decode("utf-8", "replace")


def readable(text):
    """no cache file was found damaged (a damaged .elmi or .elmo is compiled again, with a message)"""
    return "Corrupt File" not in text and "CORRUPT" not in text


def short(text):
    """a report without the long runs of one letter"""
    import re
    return re.sub(r"(.)\1{20,}", lambda m: m.group(1) * 3 + "..", text)[-1500:]


class Check:
    def __init__(self):
        self.cases = self.failed = 0

    def __call__(self, name, ok, said=""):
        self.cases += 1
        if not ok:
            self.failed += 1
            print("FAIL %s\n%s" % (name, short(said)), flush=True)


LEGS = {"c": (["--output=app"], ["./app"]), "div": (["--optimize", "--output=app"], ["./app"]),
        "node": (["--output=out.js"], ["node", "out.js"]),
        "wasm": (["--target=wasm", "--output=out.wasm"], ["wasmtime", "out.wasm"])}


def built_and_run(check, elm, env, work, name, files, expect, legs):
    for leg in legs:
        if leg == "wasm" and not env.get("WASI_SDK_PATH"):
            continue
        d = os.path.join(work, "%s-%s" % (name, leg))
        flags, command = LEGS[leg]
        lenv = dict(env, FIRMIANA_SPLIT_LIMIT="1", FIRMIANA_CC_JOBS="2") if leg == "div" else env
        for tag in ("first", "second"):
            write(d, files, tag)
            rc, out, err = run([elm, "make", "src/Main.fmn"] + flags, d, lenv)
            label = "%s %s %s build" % (name, leg, tag)
            check(label, rc == 0 and readable(out + err), out + err)
            if rc != 0:
                break
            if leg == "div":
                check(label + " divided", os.path.isdir(os.path.join(d, "elm-stuff/firmiana-native/app.parts")),
                      "no app.parts")
            rc, out, err = run(command, d, lenv, limit=60)
            want = "".join(l + "\n" for l in [tag] + expect)
            got = [l for l in out.split("\n")]
            wrong = [(i, g, w) for i, (g, w) in enumerate(zip(got, want.split("\n"))) if g != w]
            check(label + " run", rc == 0 and out == want, "rc %d, first differences (line, got, expected) %s\n%s" % (rc, wrong[:5], err))


def refused(check, elm, env, work):
    files, expect = refused_program()
    built_and_run(check, elm, env, work, "refused", files, expect, ["c"])
    d = os.path.join(work, "refused-node")
    reports = []
    for tag in ("first", "second"):
        write(d, files, tag)
        rc, out, err = run([elm, "make", "src/Main.fmn", "--output=out.js"], d, env)
        check("refused node %s build" % tag, rc == 1 and "NOT AVAILABLE IN JAVASCRIPT YET" in err and readable(out + err),
              "rc %d\n%s%s" % (rc, out, err))
        reports.append(err[err.find("-- NOT AVAILABLE"):])
    check("refused node same report", reports[0] == reports[1], reports[0] + "\n=== second ===\n" + reports[1])


def elm_js(check, elm, env, work, reference):
    files, _ = elm_program()
    outputs = []
    for who, compiler, tags in (("elm0193", reference, ["first"]), ("fmn", elm, ["first", "second", "first"])):
        d = os.path.join(work, "elm-" + who)
        for i, tag in enumerate(tags):
            write(d, files, tag)
            rc, out, err = run([compiler, "make", "src/Main.elm", "--output=out.js"], d, env)
            check("elm %s build %d" % (who, i + 1), rc == 0 and readable(out + err), out + err)
            if rc != 0:
                return
            if tag == "first":
                with open(os.path.join(d, "out.js"), "rb") as h:
                    outputs.append(h.read())
    check("elm JavaScript of the first build = elm0193", outputs[1] == outputs[0])
    check("elm JavaScript from the cache = elm0193", outputs[2] == outputs[0])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True)
    ap.add_argument("--elm-home", help="a package home with elm/core and elm/json (default: ELM_HOME)")
    ap.add_argument("--only", default="names,modules,refused,elm")
    ap.add_argument("--keep", help="build in this directory and leave it")
    args = ap.parse_args()
    elm = os.path.abspath(args.elm)
    here = os.path.dirname(os.path.abspath(__file__))
    env = dict(os.environ)
    env.pop("FIRMIANA_HOME", None)
    if args.elm_home:
        env["ELM_HOME"] = os.path.abspath(args.elm_home)
    # the workspace's bin/elm0193: found beside the repository (a worktree or the main checkout)
    reference = os.environ.get("ELM0193") or os.path.join(here, "..", "..", "..", "bin", "elm0193")
    work = args.keep or tempfile.mkdtemp(prefix="longnames.", dir=os.environ.get("TMPDIR"))
    os.makedirs(work, exist_ok=True)
    check = Check()
    try:
        for name in args.only.split(","):
            if name == "names":
                files, expect = names_program()
                built_and_run(check, elm, env, work, name, files, expect, ["c", "div", "wasm"])
                files, expect = names_program(derived=False)
                built_and_run(check, elm, env, work, name, files, expect, ["node"])
            elif name == "modules":
                files, expect = modules_program()
                built_and_run(check, elm, env, work, name, files, expect, ["c", "node", "wasm"])
            elif name == "refused":
                refused(check, elm, env, work)
            elif name == "elm":
                elm_js(check, elm, env, work, os.path.abspath(reference))
    finally:
        if not args.keep:
            shutil.rmtree(work, ignore_errors=True)
    print("longnames: %d checks, %d failed%s" % (check.cases, check.failed,
                                                "" if env.get("WASI_SDK_PATH") else " (no WASM: WASI_SDK_PATH is not set)"))
    sys.exit(1 if check.failed else 0)


if __name__ == "__main__":
    main()
