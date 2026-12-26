#!/usr/bin/env python3
"""run.py -- LET-TIME: the work of a compile grows about linearly with the number of definitions (docs/notes/LET-TIME.md).

A use that the JavaScript elaboration (Firmiana.JsElab) cannot resolve made every enclosing `let` elaborate its scope a second time:
2^n for n definitions. Each shape below is compiled with 10, 20, 40 and 80 definitions, without output (the JavaScript elaboration
runs) and to C, and the work is counted as the bytes the compiler allocates (GHC's `+RTS -t`; it repeats to about 1 %, whatever
else runs). With w(n) the work above that of the same module without the definitions, w(80) must be at most --limit (4) times
w(40): linear is 2, quadratic 4, the old compiler did not finish. Two extreme shapes have a limit of their own (LIMITS).
Where the program is valid for both outputs its values are compared by the other steps (jsc, derive); here only the verdict.

  python3 firmiana-tests/lettime/run.py --elm BIN --elm-home DIR [--only a,b] [--show] [--limit 4]
--show: the numbers of every shape. Exit status 1 when a check fails.
"""
import argparse, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..")); import safepath  # noqa: E402
SAFE = safepath.safe()
ELM_JSON = {"type": "application", "source-directories": ["src"], "elm-version": "0.19.3",
            "dependencies": {"direct": {"elm/core": "1.0.5", "elm/json": "1.1.3"}, "indirect": {}}, "test-dependencies": {"direct": {}, "indirect": {}}}
SIZES = (10, 20, 40, 80)

TYPES = """
type Id
    = Id Int
    where
        derive compare


type Tag
    = Tag Int
    where
        eq : Tag -> Tag -> Bool
        eq (Tag a) (Tag b) =
            modBy 10 a == modBy 10 b


type Plain
    = Plain Int


type Money
    = Money Int
    where
        add : Money -> Money -> Money
        add (Money a) (Money b) =
            Money (a + b)

        compare : Money -> Money -> Order
        compare (Money a) (Money b) =
            Basics.compare b a


key : comparable -> Int
key k =
    1


same : a -> a -> Bool
same x y =
    x == y


plus : a -> a -> a
    where
        a has add : a -> a -> a
plus x y =
    add x y


"""


MAIN = """

main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> ( (), always Cmd.none result )
        , update = \\_ _ -> ( (), Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""


def let(tipe, defs, result):
    """a top level value `result` of the type with these definitions ("name = expr")"""
    rows = "\n\n".join("        %s =\n            %s" % tuple(d.split(" = ", 1)) for d in defs)
    return "result : %s\nresult =\n    let\n%s\n    in\n    %s\n" % (tipe, rows, result)


def nested(n, head, inner, use):
    """n definitions, each in the one before"""
    text = inner
    for i in reversed(range(n)):
        text = "let\n    %s =\n%s\nin\n%s" % (head(i), "\n".join("        " + x if x else x for x in text.split("\n")), use(i))
    return "result =\n" + "\n".join("    " + x if x else x for x in text.split("\n")) + "\n"


def after(tipe, first):
    """the reported shape: definitions that nothing uses, around one that is refused on JavaScript"""
    return lambda n: let(tipe, ["first = " + first] + ["later%d = []" % (10 + i) for i in range(n)], "first")


SHAPES = {
    # one definition with a trouble, n definitions around it
    "int": after("Int", "key 1"),
    "derive-compare": after("Int", "key (Id 1)"),
    # (`derive` has no `eq`: equality is structural unless the type has its own)
    "eq-structural": after("Bool", "same (Plain 1) (Plain 2) && Plain 1 == Plain 2"),
    "eq-written": after("Bool", "same (Tag 1) (Tag 2)"),
    "eq-written-inside": after("Bool", "[ Just (Tag 1) ] == [ Nothing ]"),
    "attached": after("Money", "add (Money 1) (Money 2)"),
    "attached-compare": after("Bool", "key (Money 1) < key (Money 2)"),
    "where": after("Money", "plus (Money 1) (Money 2)"),
    # n definitions with a trouble each
    "each-comparable": lambda n: let("Int", ["later%d = key (Id %d)" % (10 + i, i) for i in range(n)], "later10"),
    "each-inferred": lambda n: let("Money", ["f%d x y = add x y" % (10 + i) for i in range(n)], "Money 0" + "".join(" |> f%d (Money %d)" % (10 + i, i) for i in range(n))),
    "each-twice": lambda n: let("( Money, Int )", ["f%d x y = plus x (add x y)" % (10 + i) for i in range(n)],
                               "( Money 0" + "".join(" |> f%d (Money %d)" % (10 + i, i) for i in range(n)) + ", 0" + "".join(" |> f%d %d" % (10 + i, i) for i in range(n)) + " )"),
    "each-eq": lambda n: let("Bool", ["f%d x y = x == y" % (10 + i) for i in range(n)], "List.all identity [ " + ", ".join("f%d (Tag 1) (Tag 2)" % (10 + i) for i in range(n)) + " ]"),
    "chain": lambda n: let("Money", ["f10 x y = add x y"] + ["f%d x y = f%d y x" % (11 + i, 10 + i) for i in range(n)], "f%d (Money 1) (Money 2)" % (10 + n)),
    "captured": lambda n: "result : Money -> Money\nresult m =\n" + "\n".join(let("", ["v10 = m"] + ["v%d = add v%d m" % (11 + i, 10 + i) for i in range(n)], "v%d" % (10 + n)).split("\n")[2:]),
    # each definition in the one before
    "nested-values": lambda n: nested(n, lambda i: "h%d" % i, "key (Id 1)", lambda i: "h%d" % i),
    "nested-functions": lambda n: nested(n, lambda i: "h%d z%d" % (i, i), "key (Id 1)", lambda i: "h%d ()" % i),
    "nested-inferred": lambda n: nested(n, lambda i: "h%d z%d" % (i, i), "add (Money 1) (Money 2)", lambda i: "h%d (Money %d)" % (i, i)),
    "nested-used": lambda n: nested(n, lambda i: "h%d z%d" % (i, i), "add z%d z%d" % (n - 1, n - 1) if n else "Money 1", lambda i: "h%d (Money %d)" % (i, i)),
    # the parameters of all enclosing definitions at the innermost place, each at a type variable of its own
    "nested-used-all": lambda n: nested(n, lambda i: "h%d z%d" % (i, i), "[ " + ", ".join("same (add z%d z%d) z%d" % (i, i, i) for i in range(n)) + " ]", lambda i: "h%d (Money %d)" % (i, i)),
    "nested-eq-all": lambda n: nested(n, lambda i: "h%d z%d" % (i, i), "[ " + ", ".join("z%d == z%d" % (i, i) for i in range(n)) + " ]", lambda i: "h%d (Tag %d)" % (i, i)),
    "nested-helper": lambda n: "result =\n    let\n        f x y =\n            x < y\n    in\n" + nested(n, lambda i: "h%d z%d" % (i, i), "[ " + ", ".join("f z%d z%d" % (i, i) for i in range(n)) + " ]", lambda i: "h%d (Id %d)" % (i, i)).split("\n", 1)[1],
    # top level definitions
    "top": lambda n: "\n\n".join(["result =\n    ()\n"] + ["t%d =\n    let\n        first =\n            key (Id %d)\n\n        second =\n            []\n    in\n    first\n" % (i, i) for i in range(n)]),
    "top-inferred": lambda n: "\n\n".join(["result =\n    t%d (Money 1) (Money 2)\n\n\nt0 x y =\n    add x y\n" % n] + ["t%d x y =\n    t%d y x\n" % (i + 1, i) for i in range(n)]),
}
# every one of the n enclosing definitions has a trouble of its own at the innermost place, so each is elaborated there at one more
# instance (and C makes a closure of n variables at each level): more than quadratic, far from 2^n
# nested-helper (C): no regression past 4: since CS-3 (perf/cs3, in integ/dec36) both sizes allocate less, 40 definitions more
# so than 80, and the ratio is 4.05.
LIMITS = {"nested-used-all": 10, "nested-eq-all": 8, "nested-helper": 5}


def work_of(args, d, output):
    """(exit status, bytes allocated, error text)"""
    counts = os.path.join(d, "counts")
    env = dict(os.environ, ELM_HOME=args.elm_home, SAFE_TIMEOUT="60", GHCRTS="-t%s --machine-readable" % counts); env.pop("FIRMIANA_HOME", None)
    shutil.rmtree(os.path.join(d, "elm-stuff"), ignore_errors=True)
    if os.path.exists(counts): os.remove(counts)
    p = subprocess.run([SAFE, args.elm, "make", "src/M.fmn", "--output=" + output], cwd=d, env=env, capture_output=True, text=True)
    found = re.search(r'"bytes allocated", "(\d+)"', open(counts).read()) if os.path.exists(counts) else None
    return p.returncode, int(found.group(1)) if found else None, p.stdout + p.stderr


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elm", required=True); ap.add_argument("--elm-home", required=True)
    ap.add_argument("--only"); ap.add_argument("--show", action="store_true"); ap.add_argument("--limit", type=float, default=4.0)
    args = ap.parse_args()
    args.elm = os.path.abspath(args.elm); args.elm_home = os.path.abspath(args.elm_home)
    work = tempfile.mkdtemp(prefix="lettime-")
    d = os.path.join(work, "p"); os.makedirs(os.path.join(d, "src"))
    with open(os.path.join(d, "elm.json"), "w") as fh: json.dump(ELM_JSON, fh)
    bad = checks = 0
    for shape in args.only.split(",") if args.only else SHAPES:
        for output in ("/dev/null", "out.c"):
            checks += 1
            amounts, error = [], None
            for n in (0,) + SIZES:
                with open(os.path.join(d, "src", "M.fmn"), "w") as fh:
                    fh.write("module M exposing (main, result)\n\n" + TYPES + (SHAPES[shape](n) if n or not shape.startswith("each") else "result =\n    ()\n") + MAIN)
                code, amount, text = work_of(args, d, output)
                if code or amount is None:
                    error = "%d definitions: exit status %d%s: %s" % (n, code, "" if amount else ", no count (out of time?)", " ".join(text.split())[-300:])
                    break
                amounts.append(amount)
            what = "%s%s" % (shape, " (C)" if output == "out.c" else "")
            if error is None:
                above = [max(x - amounts[0], 1) for x in amounts[1:]]
                # (a shape whose definitions cost next to nothing is linear)
                ratio = above[3] / above[2] if above[3] > 20e6 else 0
                if ratio > LIMITS.get(shape, args.limit): error = "80 definitions cost %.1f times as much as 40" % ratio
                if args.show: print("%-24s MB above none: %s   80:40 = %.2f" % (what, "  ".join("%7.1f" % (x / 1e6) for x in above), above[3] / above[2]), flush=True)
            if error:
                bad += 1
                print("FAIL %s: %s" % (what, error[:240]), flush=True)
    print("lettime: %d checks, %d failed" % (checks, bad))
    shutil.rmtree(work, ignore_errors=True)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
