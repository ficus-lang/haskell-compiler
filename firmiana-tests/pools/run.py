#!/usr/bin/env python3
"""run.py -- POOLS: the solver's pools of variables grow in place (compiler/src/Type/Solve.hs, docs/notes/T5-A4.md section 6).

The solver starts with 8 pools, one per nested definition, and doubles them. Elm 0.19.3 goes on with a longer copy, so at the one
depth of nesting where the pools grow, what is registered for the outer definitions is lost: valid programs are rejected there, and
invalid ones accepted. Each shape below is generated at every depth from 1 to --depth (40: the pools grow three times), as .elm and
as .fmn; the depth counts the definitions around `f`.
  valid     no error; the program (native, and JavaScript under node) finds every value equal to the expected one
  invalid   the error given for the shape (title, place, words), and at every depth the same errors as at depth 1 (titles, places and
            texts, white space and line numbers apart)
and firmiana-tools/t5a4/pools/Main.elm is accepted.

  python3 firmiana-tests/pools/run.py --elm BIN --elm-home DIR [--depth 40] [--show]
--show: only print, per shape, the depths with a wrong verdict (for another compiler: bin/elm0193). Exit status 1 when a check fails.
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..")); import safepath  # noqa: E402
SAFE = safepath.safe()
CAPPED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "capped")
CAP = [CAPPED, "--user", "--scope", "-q", "-p", "MemoryMax=4G", "-p", "MemorySwapMax=0", "timeout", "-k", "5", "60"]
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}},
            "test-dependencies": {"direct": {}, "indirect": {}}}

# name: (type of v's result, its value, the innermost expression)
VALID = {
    "Pair": ("( ( Int, Int ), ( String, String ) )", '( ( 1, 1 ), ( "a", "a" ) )', """
let
    f x =
        let
            g y =
                y
        in
        ( g x, g x )
in
( f 1, f "a" )"""),
    # the second inner `let` runs after the pools have grown in the first
    "Twice": ("( Int, String )", '( 1, "a" )', """
let
    f x =
        let
            a =
                let
                    g y =
                        y
                in
                g x
        in
        let
            h y =
                y
        in
        h a
in
( f 1, f "a" )"""),
    # an earlier definition of the same `let` grows the pools
    "After": ("( Int, ( Int, String ) )", '( 3, ( 1, "a" ) )', """
let
    e =
        let
            g y =
                let
                    k z =
                        z
                in
                k y
        in
        g 3

    f x =
        let
            g y =
                y
        in
        g x
in
( e, ( f 1, f "a" ) )"""),
    "Annotated": ("( ( Int, List Int ), ( String, List String ) )", '( ( 1, [ 1 ] ), ( "a", [ "a" ] ) )', """
let
    f : a -> ( a, List a )
    f x =
        let
            g y =
                [ y ]
        in
        ( x, g x )
in
( f 1, f "a" )"""),
    "Number": ("( Int, Float )", "( 2, 2.5 )", """
let
    f x =
        let
            g y =
                y
        in
        g x + 1
in
( f 1, f 1.5 )"""),
    "Record": ("( Int, String )", '( 1, "b" )', """
let
    f r =
        let
            g y =
                y.a
        in
        g r
in
( f { a = 1 }, f { a = "b", b = 2 } )"""),
    "Recursive": ("( Int, String )", '( 1, "a" )', """
let
    f n x =
        let
            g y =
                if n == 0 then
                    y

                else
                    f (n - 1) y
        in
        g x
in
( f 2 1, f 3 "a" )"""),
    # the captured variable is fixed, the other one generic
    "Captured": ("( ( Int, Int ), ( Int, String ) )", '( ( 7, 1 ), ( 7, "a" ) )', """
(\\p ->
    let
        f x =
            let
                g y =
                    ( p, y )
            in
            g x
    in
    ( f 1, f "a" )
)
    7"""),
}

# name: (title, the source text at the error's place, words its message must hold, the innermost expression)
MISMATCH = "TYPE MISMATCH"
INVALID = {
    "UsedAtInt": (MISMATCH, '"a"', "The 1st argument to `f`", """
let
    f x =
        let
            g y =
                y
        in
        g x + 1
in
( f 1, f "a" )"""),
    "ValueNotFunction": (MISMATCH, '"a"', "The 1st argument to `f`", """
(\\f -> ( f 1, f "a" ))
    (\\x ->
        let
            g y =
                y
        in
        g x
    )"""),
    # x has the type of p, a variable of the outer function: f must not be generic in it
    "CapturedVariable": (MISMATCH, '"a"', "The 1st argument to `f`", """
\\p ->
    let
        f x =
            let
                g y =
                    y
            in
            if True then
                g x

            else
                p
    in
    ( f 1, f "a" )"""),
    # p's type is made of structures registered while f's inner definition is in scope; only they lead from p to x
    "CapturedFunction": (MISMATCH, '"a"', "The 1st argument to `f`", """
\\p ->
    let
        f x =
            let
                g y =
                    y
            in
            p (g x)
    in
    ( f 1, f "a" )"""),
    "CapturedTuple": (MISMATCH, '"a"', "The 1st argument to `f`", """
\\p ->
    let
        f x =
            let
                g y =
                    y
            in
            [ p, ( g x, 1 ) ] == []
    in
    ( f 1, f "a" )"""),
    "CapturedList": (MISMATCH, '"a"', "The 1st argument to `f`", """
\\p ->
    let
        f x =
            let
                g y =
                    y
            in
            List.length [ p, [ g x ] ]
    in
    ( f 1, f "a" )"""),
    "CapturedRecord": (MISMATCH, '"a"', "The 1st argument to `f`", """
\\p ->
    let
        f x =
            let
                g y =
                    y
            in
            List.length [ p, { a = g x } ]
    in
    ( f 1, f "a" )"""),
    # as above, but `x` itself goes into the structure, not a copy of it: with the structure lost, x looks local to f
    "OnlyFunction": (MISMATCH, '"a"', "The 1st argument to `f`", """
\\p ->
    let
        f x =
            let
                g y =
                    y
            in
            ( g 1, p x )
    in
    ( f 1, f "a" )"""),
    "OnlyTuple": (MISMATCH, '"a"', "The 1st argument to `f`", """
\\p ->
    let
        f x =
            let
                g y =
                    y
            in
            ( g 1, [ p, ( x, 1 ) ] == [] )
    in
    ( f 1, f "a" )"""),
    "OnlyList": (MISMATCH, '"a"', "The 1st argument to `f`", """
\\p ->
    let
        f x =
            let
                g y =
                    y
            in
            ( g 1, List.length [ p, [ x ] ] )
    in
    ( f 1, f "a" )"""),
    "OnlyRecord": (MISMATCH, '"a"', "The 1st argument to `f`", """
\\p ->
    let
        f x =
            let
                g y =
                    y
            in
            ( g 1, List.length [ p, { a = x } ] )
    in
    ( f 1, f "a" )"""),
    "Annotated": (MISMATCH, "f", "the definition ties it to something outside", """
\\p ->
    let
        f : a -> List a
        f x =
            let
                g y =
                    [ y ]
            in
            if True then
                g x

            else
                p
    in
    ( p == [ 1 ], f "a" )"""),
    "Infinite": ("INFINITE TYPE", "x", "self-referential type for x", """
let
    f x =
        let
            g y =
                y
        in
        g x x
in
f"""),
}


def indented(text, n):
    return "\n".join(" " * n + line if line else line for line in text.strip("\n").split("\n"))


def nested(depth, inner):
    """inner, as the body of `depth` definitions, each in the one before"""
    for i in reversed(range(depth)):
        inner = "let\n    h%d z%d =\n%s\nin\nh%d ()" % (i, i, indented(inner, 8), i)
    return inner


def module(name, exposed, body):
    return "module %s exposing (%s)\n\n\n%s" % (name, exposed, body)


def valid_module(shape, depth):
    tipe, value, expr = VALID[shape]
    name = "V%s%d" % (shape, depth)
    return name, module(name, "ok", "v () =\n%s\n\n\ntyped : %s\ntyped =\n    v ()\n\n\nok : Bool\nok =\n    typed == %s\n" % (indented(nested(depth, expr), 4), tipe, value))


def invalid_module(shape, depth):
    name = "X%s%d" % (shape, depth)
    return name, module(name, "v", "v () =\n%s\n" % indented(nested(depth, INVALID[shape][3]), 4))


def main_module(names):
    rows = "\n        , ".join('( "%s", %s.ok )' % (n, n) for n in names)
    return module("Main", "main", "\n".join("import " + n for n in names) + """


results : List ( String, Bool )
results =
        [ %s
        ]


main : Program () () ()
main =
    Platform.worker
        { init =
            \\_ ->
                let
                    _ =
                        Debug.log "wrong" (List.map Tuple.first (List.filter (\\( _, ok ) -> not ok) results))

                    _ =
                        Debug.log "right" (List.length (List.filter Tuple.second results))
                in
                ( (), Cmd.none )
        , update = \\_ _ -> ( (), Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
""" % rows)


def project(work, name, ext, modules):
    d = os.path.join(work, name)
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(os.path.join(d, "src"))
    for n, text in modules:
        with open(os.path.join(d, "src", n + ext), "w") as fh: fh.write(text)
    with open(os.path.join(d, "elm.json"), "w") as fh: json.dump(ELM_JSON, fh)
    return d


def make(args, d, files, output, *more):
    env = dict(os.environ, ELM_HOME=args.elm_home, SAFE_TIMEOUT="600"); env.pop("FIRMIANA_HOME", None)
    return subprocess.run([SAFE, args.elm, "make", *files, "--output=" + output, *more], cwd=d, env=env, capture_output=True, text=True)


def flat(message):
    """the text of a report without layout: white space and line numbers depend on the depth"""
    text = "".join(part if isinstance(part, str) else part["string"] for part in message)
    return " ".join(re.sub(r"(?m)^\s*\d+\|>?", " ", text).split())


def errors_of(args, d, ext, names):
    """name -> [(title, source text at the place, message)] for every module that is rejected"""
    p = make(args, d, ["src/%s%s" % (n, ext) for n in names], "/dev/null", "--report=json")
    if p.returncode == 0:
        return {}
    start = p.stderr.find('{"type"')
    try:
        report = json.loads(p.stderr[start:])
        found = {}
        for e in report["errors"]:
            lines = open(os.path.join(d, e["path"])).read().split("\n")
            out = found.setdefault(os.path.basename(e["path"])[:-len(ext)], [])
            for q in e["problems"]:
                a, b = q["region"]["start"], q["region"]["end"]
                place = lines[a["line"] - 1][a["column"] - 1:b["column"] - 1] if a["line"] == b["line"] else "(lines)"
                out.append((q["title"], place, flat(q["message"])))
        return found
    except (ValueError, KeyError) as e:
        sys.exit("pools: %s: no report (%s): %s" % (d, e, (p.stdout + p.stderr)[-1500:]))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--depth", type=int, default=40); ap.add_argument("--show", action="store_true")
    ap.add_argument("--work")
    args = ap.parse_args()
    args.elm = os.path.abspath(args.elm); args.elm_home = os.path.abspath(args.elm_home)
    work = args.work or tempfile.mkdtemp(prefix="pools-")
    depths = range(1, args.depth + 1)
    bad, cases = [], 0

    for ext in (".elm", ".fmn"):
        if args.show and ext == ".fmn" and "elm01" in os.path.basename(args.elm):
            continue
        valid = [(s, k) + valid_module(s, k) for s in VALID for k in depths]
        invalid = [(s, k) + invalid_module(s, k) for s in INVALID for k in depths]
        cases += len(valid) + len(invalid)
        names = [v[2] for v in valid]
        dv = project(work, "valid" + ext[1:], ext, [v[2:] for v in valid] + [("Main", main_module(names))])
        dx = project(work, "invalid" + ext[1:], ext, [x[2:] for x in invalid])
        rejected, found = errors_of(args, dv, ext, names), errors_of(args, dx, ext, [x[2] for x in invalid])
        if args.show:
            for what, rows, wrong in (("valid, rejected", valid, lambda n: n in rejected), ("invalid, accepted", invalid, lambda n: n not in found)):
                for s in dict.fromkeys(r[0] for r in rows):
                    print("%s %-17s %-17s at %s" % (ext, what, s, [r[1] for r in rows if r[0] == s and wrong(r[2])] or "no depth"))
            continue
        bad += ["%s: valid, but %s" % (n + ext, rejected[n][0]) for n in names if n in rejected]
        first = {s: found.get(n, []) for s, k, n, _ in invalid if k == 1}
        for s, _, n, _ in invalid:
            title, place, words, _ = INVALID[s]
            got = found.get(n, [])
            if not got: bad.append("%s: invalid, but accepted" % (n + ext))
            elif not any(t == title and place == at and words in text for t, at, text in got): bad.append("%s: another report: %s" % (n + ext, got))
            elif got != first[s]: bad.append("%s: not the errors of depth 1: %s" % (n + ext, got))
        if not rejected:
            with open(os.path.join(dv, "runner.js"), "w") as fh: fh.write("require('./main.js').Elm.Main.init();\n")
            for output, command in (("main.js", ["node", "runner.js"]), ("prog", ["./prog"])):
                cases += 1
                p = make(args, dv, ["src/Main" + ext], output)
                q = subprocess.run(CAP + command, cwd=dv, capture_output=True, text=True) if p.returncode == 0 else p
                if p.returncode or q.returncode or "wrong: []" not in q.stdout or "right: %d" % len(names) not in q.stdout:
                    bad.append("%s %s: %s" % (ext, output, (q.stdout + q.stderr)[-800:]))

    case = os.path.join(HERE, "..", "..", "firmiana-tools", "t5a4", "pools", "Main.elm")
    cases += 1
    d = project(work, "t5a4", ".elm", [("Main", open(case).read())])
    if errors_of(args, d, ".elm", ["Main"]): bad.append("firmiana-tools/t5a4/pools/Main.elm: rejected")
    for b in bad[:20]: print("FAIL " + b[:400])
    print("pools: %d cases, %d failed" % (cases, len(bad)))
    if not args.work: shutil.rmtree(work, ignore_errors=True)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
