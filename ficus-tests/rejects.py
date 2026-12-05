#!/usr/bin/env python3
"""rejects.py -- the compile time checks of the C back end (decisions L2 and L9): an Int literal beyond 2^63-1 (decimal, hex, in a
pattern) and a surrogate in a string literal are errors with these titles; the smallest Int written as -9223372036854775807 - 1 and
the largest literal are accepted; the JavaScript build still accepts all of them (Elm's behaviour, the corpus comparisons stay equal).
usage: rejects.py --elm BIN --safe tools/safe --elm-home DIR"""
import argparse, json, os, shutil, subprocess, sys, tempfile

HEAD = '''module Main exposing (main)


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> ( (), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }

'''
CASES = [   # (name, body, expected: None = accepted, else a text of the error)
    ("big-decimal", "x : Int\nx =\n    9223372036854775808\n", "This integer is too large for an `Int`"),
    ("big-1e26", "x : Int\nx =\n    123300000000000000000000000\n", "This integer is too large for an `Int`"),
    ("big-hex", "x : Int\nx =\n    0xFFFFFFFFFFFFFFFF\n", "This integer is too large for an `Int`"),
    ("big-pattern", "f : Int -> Int\nf n =\n    case n of\n        9223372036854775808 ->\n            1\n\n        _ ->\n            2\n", "This integer is too large for an `Int`"),
    ("max-ok", "x : Int\nx =\n    9223372036854775807\n", None),
    ("min-ok", "x : Int\nx =\n    -9223372036854775807 - 1\n", None),
    ("surrogate-low", 'x : String\nx =\n    "a\\u{DD56}"\n', "This is a surrogate, not a character"),
    ("surrogate-high", 'x : String\nx =\n    "\\u{D800}"\n', "This is a surrogate, not a character"),
    # syntax track E5 (underscores in numbers) and E2 (list type): the errors
    ("us-end", "x : Int\nx =\n    1_\n", "needs a digit on both sides"),
    ("us-before-dot", "x : Float\nx =\n    1_.5\n", "needs a digit on both sides"),
    ("us-after-dot", "x : Float\nx =\n    1._5\n", "Numbers cannot end with a dot"),
    ("us-hex-prefix", "x : Int\nx =\n    0x_FF\n", "WEIRD HEXIDECIMAL"),
    ("us-leading-zero", "x : Int\nx =\n    0_1\n", "leading zeros"),
    ("us-name", "x : Int\nx =\n    1_x\n", "needs a digit on both sides"),
    ("list-type-open", "x : [Int\nx =\n    []\n", "closing square bracket"),
    ("near-ok", 'x : String\nx =\n    "\\u{D7FF}\\u{E000}"\n', None),
]

def main():
    ap = argparse.ArgumentParser(); ap.add_argument("--elm", required=True); ap.add_argument("--safe", required=True); ap.add_argument("--elm-home", required=True)
    a = ap.parse_args(); bad = 0
    elm_json = open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "order", "elm.json")).read()
    for name, body, want in CASES:
        d = tempfile.mkdtemp(); os.makedirs(os.path.join(d, "src")); open(os.path.join(d, "elm.json"), "w").write(elm_json)
        src = os.path.join(d, "src", "Main.fic"); open(src, "w").write(HEAD + body)
        env = dict(os.environ, ELM_HOME=a.elm_home)
        c = subprocess.run([a.safe, a.elm, "make", "src/Main.fic", "--output=x.c"], cwd=d, env=env, capture_output=True, text=True)
        text = c.stdout + c.stderr
        ok = (c.returncode == 0) if want is None else (c.returncode != 0 and want in text)
        # the JavaScript build accepts the same program (Elm 0.19.3's own behaviour)
        shutil.copy(src, os.path.join(d, "src", "Main.elm")); os.remove(src); shutil.rmtree(os.path.join(d, "elm-stuff"), ignore_errors=True)
        j = subprocess.run([a.safe, a.elm, "make", "src/Main.elm", "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
        if name.startswith(("big", "surrogate")) and j.returncode != 0: ok = False; text += "\n(the JS build rejected it)"
        print(("ok   " if ok else "FAIL ") + "rejects " + name); bad += 0 if ok else 1
        if not ok: print(text[-300:])
        shutil.rmtree(d, ignore_errors=True)
    # L42: elm/json, elm/bytes, elm/regex are only indirect dependencies (reached through a package, the projects of the examples
    # indirectjson, indirectbytes, indirectregex): the overlay may import them, the program may not (Elm's rule and Elm's message)
    for proj, direct, module, pkg in [("indirectjson", "Codec", "Json.Decode", "elm/json"), ("indirectbytes", "Base64", "Bytes", "elm/bytes"),
                                      ("indirectbytes", "Base64", "Bytes.Encode", "elm/bytes"), ("indirectregex", "String.Format", "Regex", "elm/regex")]:
        d = tempfile.mkdtemp(); os.makedirs(os.path.join(d, "src"))
        shutil.copy(os.path.join(os.path.dirname(os.path.abspath(__file__)), proj, "elm.json"), d)
        open(os.path.join(d, "src", "Main.fic"), "w").write(HEAD.replace("\n\n\nmain :", "\n\nimport %s\nimport %s\n\n\nmain :" % (direct, module), 1))
        c = subprocess.run([a.safe, a.elm, "make", "src/Main.fic", "--output=x.c"], cwd=d, env=dict(os.environ, ELM_HOME=a.elm_home), capture_output=True, text=True)
        text = c.stdout + c.stderr       # Elm 0.19.3's text: only elm/json has the install hint there, the others get the general "cannot find it"
        ok = c.returncode != 0 and "MODULE NOT FOUND" in text and (("Running elm install %s should make it available" % pkg) if pkg == "elm/json" else "but I cannot find it!") in text
        print(("ok   " if ok else "FAIL ") + "rejects import-of-indirect-package " + module); bad += 0 if ok else 1
        if not ok: print((c.stdout + c.stderr)[-300:])
        shutil.rmtree(d, ignore_errors=True)
    # ERR-1: a surrogate literal in a dependency (L9): the report names the package and the module; elm-explorations/markdown is
    # JavaScript only: a build to C is refused with a pointer to dillonkearns/elm-markdown. JavaScript builds accept both.
    for name, deps, indirect, source, wants in [
        ("surrogate-in-dependency", {"elm/core": "1.0.5", "hecrj/html-parser": "2.4.0"},
         {"elm/html": "1.0.0", "elm/json": "1.1.3", "elm/parser": "1.1.0", "elm/virtual-dom": "1.0.2", "rtfeldman/elm-hex": "1.0.0"},
         HEAD.replace("\n\n\nmain :", "\n\nimport Html.Parser\n\n\nmain :", 1),
         ["This is a surrogate, not a character", "package hecrj/html-parser 2.4.0", "module Html.Parser.NamedCharacterReferences, line "]),
        ("markdown-refused", {"elm/browser": "1.0.2", "elm/core": "1.0.5", "elm/html": "1.0.0", "elm-explorations/markdown": "1.0.0"},
         {"elm/json": "1.1.3", "elm/time": "1.0.0", "elm/url": "1.0.0", "elm/virtual-dom": "1.0.2"},
         'module Main exposing (main)\n\nimport Markdown\n\n\nmain =\n    Markdown.toHtml [] "# Hi"\n',
         ["MARKDOWN WITHOUT JAVASCRIPT", "dillonkearns/elm-markdown"])]:
        d = tempfile.mkdtemp(); os.makedirs(os.path.join(d, "src"))
        outline = json.loads(elm_json); outline["dependencies"] = {"direct": deps, "indirect": indirect}
        open(os.path.join(d, "elm.json"), "w").write(json.dumps(outline))
        src = os.path.join(d, "src", "Main.fic"); open(src, "w").write(source)
        env = dict(os.environ, ELM_HOME=a.elm_home)
        c = subprocess.run([a.safe, a.elm, "make", "src/Main.fic", "--output=x.c"], cwd=d, env=env, capture_output=True, text=True)
        text = c.stdout + c.stderr
        ok = c.returncode != 0 and all(w in text for w in wants)
        shutil.move(src, os.path.join(d, "src", "Main.elm")); shutil.rmtree(os.path.join(d, "elm-stuff"), ignore_errors=True)
        j = subprocess.run([a.safe, a.elm, "make", "src/Main.elm", "--output=x.js"], cwd=d, env=env, capture_output=True, text=True)
        if j.returncode != 0: ok = False; text += "\n(the JS build rejected it)\n" + j.stdout + j.stderr
        print(("ok   " if ok else "FAIL ") + "rejects " + name); bad += 0 if ok else 1
        if not ok: print(text[-1500:])
        shutil.rmtree(d, ignore_errors=True)
    return 1 if bad else 0

if __name__ == "__main__": sys.exit(main())
