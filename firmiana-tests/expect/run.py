#!/usr/bin/env python3
"""EXPECT-1 (docs/notes/EXPECT-1.md): the EXPECT pragmas of `fmn test`.

project/: a project without elm-explorations/test whose modules (.elm and .fmn, one a port module, one Main) have pragmas that
pass, fail and crash, both spellings, private names, and texts that only look like pragmas. Then, written here: a project with a
suite beside its pragmas, a package project, ill-typed pragmas, and `make` with and without pragmas (C and JavaScript byte for
byte). Native, and with WASI_SDK_PATH --target=wasm.

usage: run.py --elm BIN --safe SAFE --elm-home DIR [--no-wasm]
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5", "600"]
SUITE_JSON = os.path.join(HERE, "..", "test1", "project", "elm.json")
PACKAGE_JSON = {"type": "package", "name": "author/project", "summary": "s", "license": "BSD-3-Clause", "version": "1.0.0",
                "exposed-modules": ["Lib"], "elm-version": "0.19.0 <= v < 0.20.0",
                "dependencies": {"elm/core": "1.0.0 <= v < 2.0.0"}, "test-dependencies": {}}

# (file, the pragma's line as found by this text, status, left, right)
WANT = [
    ("src/Math.elm", "EXPECT double 2 == 4", "pass"),
    ("src/Math.elm", "EXPECT double 3 == 6", "pass"),
    ("src/Math.elm", "EXPECT factor == 2", "pass"),
    ("src/Math.elm", "EXPECT Debug.toString", "pass"),       # make --optimize of Main compiles this module
    ("src/Math.elm", "EXPECT double 5 == 11", "fail", "10", "11"),
    ("src/Math.elm", "{-# EXPECT\n    List.map", "fail", "[2,4]", "[2,5]"),
    ("src/Math.elm", "{- # EXPECT\n      double 1", "fail", "2", "2"),
    ("src/Math.elm", "EXPECT List.isEmpty", "fail"),
    ("src/Math.elm", "EXPECT double 1 == 2 &&", "fail"),
    ("src/Math.elm", "EXPECT [] == []", "pass"),
    ("src/Math.elm", "EXPECT Dict.empty", "fail", "Dict.fromList []", "Dict.fromList []"),
    ("src/Math.elm", "EXPECT Just", "fail", 'Just "\u00e9\\n\\t"', "Nothing"),
    ("src/Math.elm", "EXPECT quote", "pass"),
    ("src/Crash.fmn", "EXPECT half 4", "pass"),
    ("src/Crash.fmn", "EXPECT half 0 ==", "crash"),
    ("src/Crash.fmn", "EXPECT half 6", "pass"),
    ("src/Crash.fmn", "EXPECT half 8", "fail", "4", "5"),
    ("src/Crash.fmn", "EXPECT Debug.log", "pass"),
    ("src/Crash.fmn", "EXPECT half -1", "crash"),
    ("src/Crash.fmn", "EXPECT_CRASH", "skipped"),
    ("src/Crash.fmn", "EXPECT_OUTPUT", "skipped"),
    ("src/Deep/Names.elm", "EXPECT fmnExpect1", "fail", "1", "2"),
    ("src/Eff.elm", "EXPECT True", "skipped"),
    ("src/Main.elm", "EXPECT Math.double", "pass"),
    ("src/Ports.elm", "EXPECT name", "pass"),
    ("src/Ranges.fmn", "EXPECT Iter.sum", "pass"),
]

# ill-typed, unknown names, syntax: each is reported once, at the pragma's line
BAD = [
    ("not a Bool", "1 + 1", "TYPE MISMATCH"),
    ("inside a side", "String.length 1 == 2", "TYPE MISMATCH"),
    ("sides of two types", 'value == "x"', "TYPE MISMATCH"),
    ("unknown name", "nope 1 == 2", "NAMING ERROR"),
    ("syntax", "value ==", "-- "),
    ("trailing text", "value == 1 )", "-- "),
]

# EXPECT-FIX: comments on the left margin that begin like a pragma and are none. Module: (file, source after the header).
# Every module but Unfinished and Hidden still parses for `fmn test`, so its other pragmas run
HEAD = "module %s exposing (value)\n\n\nvalue =\n    \"v\"\n\n\n"
GOOD = "{-# EXPECT value == \"v\" #-}\n"
WRONG = [
    ("Open.elm", '{-# EXPECT value == "{-" #-}\n{-# EXPECT value /= "{" ++ "-" #-}\n' + GOOD),
    ("Early.fmn", '{-# EXPECT value == "-}" #-}\n{-# EXPECT value /= "-" ++ "}" #-}\n' + GOOD),
    ("Words.elm", '{-# EXPECTS value == "v" #-}\n{- # Expect value == "v" # -}\n{-# EXPECT(value == "v") #-}\n'
                  '{-# EXPECT #-}\n{-# EXPECT value == "v" -}\n{-# EXPECT -- nothing #-}\n'
                  + '  {-# EXPECTS indented #-}\n{- {-# EXPECTS in a comment #-} -}\n'
                  + 'other =\n    "{-# EXPECTS in a string #-}"\n' + GOOD),
    ("Unfinished.elm", GOOD + '{-# EXPECT value == "v"\n'),
    ("Hidden.elm", "{- to do\n\n" + GOOD),
]
OPEN = 'a `{-` in a string opens a second comment: write the text in two parts, "{" ++ "-"'
EARLY = 'a `-}` in a string ends the comment early: write the text in two parts, "-" ++ "}"'
NOPARSE = "this module does not parse, so its tests are not run; `fmn make src/%s` shows why"
UNFINISHED = "this pragma is not finished: it needs `#-}` at its end"
WORD = "`%s` is not a pragma: write EXPECT, EXPECT_CRASH or EXPECT_OUTPUT"
# kind: (module, [(line, message)])
KINDS = [
    ("{- in a string", "Open.elm", [(8, OPEN)]),
    ("-} in a string", "Early.fmn", [(8, EARLY)]),
    ("misspelt, no space, empty, no #", "Words.elm",
     [(8, WORD % "EXPECTS"), (9, WORD % "Expect"), (10, "a space is needed after EXPECT"), (11, "this pragma has no expression"),
      (12, "this comment ends at a `-}` with no `#` before it: a pragma ends with `#-}`"), (13, "this pragma has no expression")]),
    ("unfinished", "Unfinished.elm", [(9, UNFINISHED), (9, NOPARSE % "Unfinished.elm")]),
    ("does not parse", "Hidden.elm", [(10, NOPARSE % "Hidden.elm")]),
]


def line_of(path, text):
    source = open(path, encoding="utf-8").read()
    at = source.index(text if text.startswith("{") else "# " + text)
    return source.count("\n", 0, at) + 1


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w", encoding="utf-8").write(text)


def listing(root):
    return sorted(os.path.relpath(os.path.join(d, f), root) for sub in ("src", "tests")
                  for d, _, fs in os.walk(os.path.join(root, sub)) for f in fs)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--no-wasm", action="store_true")
    a = ap.parse_args()
    path = ":".join(p for p in os.environ.get("PATH", "").split(":") if "wasi-sdk" not in p)
    env = dict(os.environ, PATH=path, ELM_HOME=os.path.abspath(a.elm_home))
    tmp = tempfile.mkdtemp(prefix="expect-", dir=os.environ.get("CLAUDE_CODE_TMPDIR") or os.environ.get("TMPDIR"))
    ok = bad = 0

    def check(tag, cond, detail=""):
        nonlocal ok, bad
        if cond: print("ok   " + tag); ok += 1
        else: print("FAIL %s %s" % (tag, str(detail)[-900:])); bad += 1

    def fmn(cwd, *args):
        return subprocess.run(CAP + [a.safe, a.elm, *args], cwd=cwd, env=env, capture_output=True, text=True)

    def report(r):
        try:
            return json.loads(r.stdout)
        except ValueError:
            return {"results": [], "bad": (r.returncode, r.stdout[-400:], r.stderr[-600:])}

    def rows(rep):
        return sorted((e["path"], e["line"], e["status"]) + ((e["left"], e["right"]) if "left" in e else ()) for e in rep["results"])

    proj = os.path.join(tmp, "project")
    shutil.copytree(os.path.join(HERE, "project"), proj)
    want = sorted((w[0], line_of(os.path.join(proj, w[0]), w[1])) + w[2:] for w in WANT)
    before = listing(proj)
    for target in [[]] + ([] if a.no_wasm else [["--target=wasm"]]):
        name = "wasm" if target else "native"
        r = fmn(proj, "test", "--report=json", *target)
        rep = report(r)
        check(name + " exit 2", r.returncode == 2, (r.returncode, r.stderr))
        got = rows(rep)
        check(name + " results", got == want,
              rep.get("bad") or ("missing %s extra %s" % ([w for w in want if w not in got], [g for g in got if g not in want])))
        check(name + " counts", [rep.get(k) for k in ("passed", "failed", "crashed", "skipped")] == [12, 9, 2, 3], rep)
        crash = [e.get("message", "") for e in rep["results"] if e["status"] == "crash"]
        check(name + " crash message", len(crash) == 2 and all("no half" in m for m in crash), crash)
        check(name + " Debug.log", "seen: 1" in r.stderr, r.stderr)
        r = fmn(proj, "test", *target)
        math = line_of(os.path.join(proj, "src/Math.elm"), "EXPECT double 5")
        check(name + " text report", r.returncode == 2 and "seen: 1" in r.stdout
              and "FAIL src/Math.elm:%d\n    double 5 == 11\n    left:  10\n    right: 11" % math in r.stdout
              and "CRASH src/Crash.fmn:" in r.stdout and "EXPECT_CRASH is not run yet" in r.stdout
              and "expect: 12 passed, 9 failed, 2 crashed" in r.stdout, (r.returncode, r.stdout, r.stderr))
    check("no files in src", listing(proj) == before, listing(proj))

    r = fmn(proj, "test", "src/Ports.elm")
    check("one file, all hold", r.returncode == 0 and "expect: 1 passed, 0 failed, 0 crashed" in r.stdout, (r.returncode, r.stdout, r.stderr))
    ports = os.path.join(proj, "src", "Ports.elm")
    write(ports, open(ports).read().replace('name == "p"', 'name == "q"'))
    r = fmn(proj, "test", "src/Ports.elm")
    check("a changed pragma is rebuilt", r.returncode == 2 and '"q"' in r.stdout, (r.returncode, r.stdout, r.stderr))

    # make ignores the pragmas: the same output as of the project whose pragmas are plain comments of as many lines
    plain = os.path.join(tmp, "plain")
    shutil.copytree(os.path.join(HERE, "project"), plain)
    for d, _, fs in os.walk(os.path.join(plain, "src")):
        for f in fs:
            p = os.path.join(d, f)
            text = open(p, encoding="utf-8").read()
            write(p, re.sub(r"(?m)^\{-(#| #) EXPECT.*?(#-\}|# -\})", lambda m: "{-" + "\n" * m.group(0).count("\n") + "-}", text, flags=re.S))
    with_pragmas = os.path.join(tmp, "with")
    shutil.copytree(os.path.join(HERE, "project"), with_pragmas)
    check("stripped", "EXPECT double 5" not in open(os.path.join(plain, "src", "Math.elm"), encoding="utf-8").read())
    for out, extra in (("m.js", []), ("o.js", ["--optimize"]), ("m.c", []), ("d.c", ["--dev"])):
        texts = []
        for p in (with_pragmas, plain):
            r = fmn(p, "make", "src/Main.elm", "--output=" + out, *extra)
            f = os.path.join(p, out)
            texts.append(open(f, "rb").read() if r.returncode == 0 and os.path.exists(f) else r.stderr)
        check("make %s: the same bytes" % out, isinstance(texts[0], bytes) and texts[0] == texts[1], texts)

    # beside a suite
    suite = os.path.join(tmp, "suite")
    write(os.path.join(suite, "elm.json"), open(SUITE_JSON).read())
    write(os.path.join(suite, "src", "Lib.elm"), "module Lib exposing (two)\n\n\ntwo =\n    2\n\n\n{-# EXPECT two == 2 #-}\n")
    write(os.path.join(suite, "tests", "T.elm"),
          'module T exposing (suite)\n\nimport Expect\nimport Lib\nimport Test\n\n\nanswer =\n    42\n\n\n{-# EXPECT answer == 42 #-}\n\n\n'
          'suite =\n    Test.test "two" <| \\_ -> Expect.equal 2 Lib.two\n')
    r = fmn(suite, "test")
    check("suite and pragmas", r.returncode == 0 and "TEST RUN PASSED" in r.stdout and "expect: 2 passed, 0 failed" in r.stdout,
          (r.returncode, r.stdout, r.stderr))
    r = fmn(suite, "test", "--report=json")
    check("suite with --report=json", r.returncode == 0 and report(r).get("passed") == 2 and "TEST RUN PASSED" in r.stderr,
          (r.returncode, r.stdout, r.stderr))
    faulty = 'module %s exposing (suite)\n\nimport Expect\nimport Test\n\n\n%s\n\n\nsuite =\n    Test.test "%s" <| \\_ -> Expect.equal 1 1\n'
    write(os.path.join(suite, "tests", "B.elm"), faulty % ("B", '{-# EXPECT "{-" == "" #-}', "b"))
    write(os.path.join(suite, "tests", "C.elm"), faulty % ("C", "{-# EXPECT 1 == 1", "c"))
    r = fmn(suite, "test")
    check("errors in suite files", r.returncode == 2 and "Passed:   2" in r.stdout and "ERROR tests/B.elm:7: " + OPEN in r.stdout
          and "ERROR tests/C.elm:7: this module does not parse" in r.stdout and "expect: 2 passed, 0 failed, 0 crashed, 3 errors" in r.stdout,
          (r.returncode, r.stdout, r.stderr))
    os.remove(os.path.join(suite, "tests", "B.elm"))
    os.remove(os.path.join(suite, "tests", "C.elm"))
    t = os.path.join(suite, "tests", "T.elm")
    write(t, open(t).read().replace("Expect.equal 2", "Expect.equal 3"))
    r = fmn(suite, "test")
    check("failing suite, pragmas hold", r.returncode == 2 and "expect: 2 passed" in r.stdout, (r.returncode, r.stdout, r.stderr))
    write(t, open(t).read().replace('Expect.equal 3 Lib.two', 'Debug.todo "boom"'))
    r = fmn(suite, "test")
    check("crashing suite, pragmas still run", r.returncode == 1 and "expect: 2 passed" in r.stdout, (r.returncode, r.stdout, r.stderr))

    # without elm-explorations/test: a tests/ file that imports Test still asks for it; no pragmas at all too
    nodep = os.path.join(tmp, "nodep")
    write(os.path.join(nodep, "elm.json"), open(os.path.join(HERE, "project", "elm.json")).read())
    write(os.path.join(nodep, "src", "Lib.elm"), "module Lib exposing (two)\n\n\ntwo =\n    2\n")
    r = fmn(nodep, "test")
    check("nothing to test", r.returncode == 1 and r.stderr.strip() != "", (r.returncode, r.stdout, r.stderr))
    write(os.path.join(nodep, "src", "Lib.elm"), "module Lib exposing (two)\n\n\ntwo =\n    2\n\n\n{-# EXPECT two == 2 #-}\n")
    write(os.path.join(nodep, "tests", "T.elm"), "module T exposing (suite)\n\nimport Test\n\n\nsuite =\n    Test.concat []\n")
    r = fmn(nodep, "test")
    check("a suite without the package", r.returncode == 1 and "elm-explorations/test" in r.stderr, (r.returncode, r.stdout, r.stderr))

    # a package project
    pkg = os.path.join(tmp, "package")
    write(os.path.join(pkg, "elm.json"), json.dumps(PACKAGE_JSON, indent=4) + "\n")
    write(os.path.join(pkg, "src", "Lib.elm"),
          "module Lib exposing (two)\n\n\n{-| two -}\ntwo =\n    2\n\n\n{-# EXPECT two == 3 #-}\n")
    r = fmn(pkg, "test")
    check("package project", r.returncode == 2 and "left:  2" in r.stdout, (r.returncode, r.stdout, r.stderr))

    ill = os.path.join(tmp, "ill")
    write(os.path.join(ill, "elm.json"), open(os.path.join(HERE, "project", "elm.json")).read())
    for tag, expression, title in BAD:
        for ext in ("elm", "fmn") if tag == "not a Bool" else ("elm",):
            module = os.path.join(ill, "src", "Bad.%s" % ext)
            write(module, "module Bad exposing (value)\n\n\nvalue =\n    1\n\n\n{-# EXPECT %s #-}\n" % expression)
            r = fmn(ill, "test")
            heads = re.findall(r"^-- .*$", r.stderr, re.M)
            check("ill %s .%s" % (tag, ext), r.returncode == 1 and len(heads) == 1 and title in heads[0] and "Bad." + ext in heads[0]
                  and re.search(r"^8\|", r.stderr, re.M) is not None, (r.returncode, r.stdout, r.stderr))
            os.remove(module)
    write(os.path.join(ill, "src", "Bad.elm"), "module Bad exposing (value)\n\n\nvalue =\n    1\n\n\n{-# EXPECT value #-}\n")
    r = fmn(ill, "test", "--report=json")
    check("compile errors as JSON", r.returncode == 1 and '"compile-errors"' in r.stderr and r.stdout == "", (r.returncode, r.stdout, r.stderr))
    r = fmn(ill, "make", "src/Bad.elm", "--output=/dev/null")
    check("make ignores an ill-typed pragma", r.returncode == 0, (r.returncode, r.stderr))

    wrong = os.path.join(tmp, "wrong")
    write(os.path.join(wrong, "elm.json"), open(os.path.join(HERE, "project", "elm.json")).read())
    for name, body in WRONG:
        write(os.path.join(wrong, "src", name), HEAD % name.split(".")[0] + body)
    r = fmn(wrong, "test", "--report=json")
    rep = report(r)
    got = rep.get("results", [])
    for kind, name, expected in KINDS:
        have = sorted((e["line"], e["message"]) for e in got if e["status"] == "error" and e["path"] == "src/" + name)
        check("error: " + kind, have == sorted(expected), rep.get("bad") or (have, r.stderr))
    passed = sorted(e["path"] for e in got if e["status"] == "pass")
    check("errors: the other expectations run", passed == sorted(["src/Early.fmn"] * 2 + ["src/Open.elm"] * 2 + ["src/Words.elm"])
          and [rep.get(k) for k in ("passed", "failed", "crashed", "errors")] == [5, 0, 0, 11], (passed, rep))
    r = fmn(wrong, "test")
    check("errors: exit code and text", r.returncode == 2 and "ERROR src/Open.elm:8: " + OPEN in r.stdout
          and "expect: 5 passed, 0 failed, 0 crashed, 11 errors" in r.stdout, (r.returncode, r.stdout, r.stderr))
    for name, _ in WRONG:
        if name != "Hidden.elm":
            os.remove(os.path.join(wrong, "src", name))
    r = fmn(wrong, "test")
    check("errors: nothing but one that does not parse", r.returncode == 2 and "ERROR src/Hidden.elm:10: " in r.stdout
          and "expect: 0 passed, 0 failed, 0 crashed, 1 error" in r.stdout, (r.returncode, r.stdout, r.stderr))

    shutil.rmtree(tmp, ignore_errors=True)
    print("expect: %d ok, %d failures" % (ok, bad))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
