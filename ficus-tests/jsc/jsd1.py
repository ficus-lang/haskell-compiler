"""jsc/jsd1.py -- JS-d1 cases (elaboration rules 1 and 4, docs/JS-FEATURES-DESIGN.md section 2) for jsc/run.py.

Each case is a program (a dict of files under src/) built to JavaScript and to C; the C output is the oracle.
  jsd1-r1-*   rule 1: a constrained function used at a known type gets its hidden arguments (custom, built-in, sized types)
  jsd1-r4-*   rule 4: operators and Basics functions at a custom type are its members; `+`, `-`, `*`, `^`, `//`, `/`, `modBy`,
              `remainderBy`, `negate`, `abs` and the comparisons at Int8 .. Word32 and Float32 (overflow wraps)
Programs keep to Int below 2^53, no division of Int by zero, ASCII strings (section 5 of the design note).
"""

LOG = """

logAll : List String -> ()
logAll items =
    List.foldl (\\s acc -> let _ = Debug.log "r" s in acc) () items


main : Program () () ()
main =
    Platform.worker
        { init = \\_ -> let _ = logAll lines in ( (), Cmd.none )
        , update = \\_ m -> ( m, Cmd.none )
        , subscriptions = \\_ -> Sub.none
        }
"""


def main_module(imports, defs, items):
    return ("module Main exposing (main)\n\n" + "\n".join(imports) + "\n\n\n" + defs.strip("\n") + "\n\n\nlines : List String\nlines =\n"
            + "\n".join("    %s %s" % ("[" if i == 0 else ",", e) for i, e in enumerate(items)) + "\n    ]\n" + LOG)


# a type whose `compare` is the reverse of the structural order, so that a structural comparison would show
MONEY = """
type Money
    = Money Int
    where
        zero : Money
        zero =
            Money 0

        add : Money -> Money -> Money
        add (Money a) (Money b) =
            Money (a + b)

        sub : Money -> Money -> Money
        sub (Money a) (Money b) =
            Money (a - b)

        mul : Money -> Money -> Money
        mul (Money a) (Money b) =
            Money (a * b)

        pow : Money -> Money -> Money
        pow (Money a) (Money b) =
            Money (a ^ b)

        neg : Money -> Money
        neg (Money a) =
            Money (100 - a)

        abs : Money -> Money
        abs (Money a) =
            Money (Basics.abs a + 1000)

        fromInt : Int -> Money
        fromInt n =
            Money n

        compare : Money -> Money -> Order
        compare (Money a) (Money b) =
            Basics.compare b a

        toInt : Money -> Int
        toInt (Money a) =
            a
"""

SUM = """
sum : List a -> a
    where
        a has zero : a
        a has add : a -> a -> a
sum xs =
    List.foldl add zero xs


largest : a -> List a -> a
    where
        a has compare : a -> a -> Order
largest first xs =
    List.foldl (\\x best -> if compare x best == GT then x else best) first xs
"""


def r1_local():
    defs = MONEY + SUM + """
double : a -> a
    where
        a has add : a -> a -> a
double x =
    add x x
"""
    items = ["Debug.toString (sum [ Money 1, Money 2, Money 39 ])",
             "Debug.toString (largest (Money 5) [ Money 3, Money 9, Money 1 ])",
             "Debug.toString (double (Money 21))", "Debug.toString (Money.toInt (double (Money 4)))"]
    return {"Main.elm": main_module([], defs, items)}


def r1_foreign():
    m = "module M exposing (Money(..))\n\n" + MONEY
    c = "module C exposing (sum, largest, twice)\n\n" + SUM + """
twice : a -> a
    where
        a has add : a -> a -> a
twice x =
    add x x
"""
    items = ["Debug.toString (C.sum [ Money 1, Money 2, Money 39 ])", "Debug.toString (C.largest (Money 5) [ Money 3, Money 9, Money 1 ])",
             "Debug.toString (C.twice (Money 7))", "Debug.toString (Money.add (Money 1) (Money 2))",
             "Debug.toString (M.Money.compare (Money 1) (Money 2))", "Debug.toString (Money.sub (Money 1) (Money 2))"]
    return {"M.elm": m, "C.elm": c, "Main.elm": main_module(["import C", "import M exposing (Money(..))"], "", items)}


def r1_builtin():
    defs = SUM + """
smallest : a -> List a -> a
    where
        a has compare : a -> a -> Order
smallest first xs =
    List.foldl (\\x best -> if compare x best == LT then x else best) first xs


fromInts : List Int -> List a
    where
        a has fromInt : Int -> a
fromInts ns =
    List.map fromInt ns


scale : Int -> a -> a
    where
        a has mul : a -> a -> a
        a has fromInt : Int -> a
scale k x =
    mul (fromInt k) x


same : a -> a -> Bool
    where
        a has eq : a -> a -> Bool
same x y =
    eq x y


glue : a -> a -> a
    where
        a has append : a -> a -> a
glue x y =
    append y x


floats : List Float
floats =
    fromInts [ 1, 2 ]


ints : List Int
ints =
    fromInts [ 1, 2 ]


difference : a -> a -> a
    where
        a has sub : a -> a -> a
        a has neg : a -> a
        a has abs : a -> a
difference x y =
    abs (neg (sub x y))
"""
    items = ["String.fromInt (sum [ 1, 2, 3, 40 ])", "String.fromFloat (sum [ 0.5, 0.25, 2 ])",
             "String.fromInt (largest 0 [ 3, 9, -1 ])", "String.fromFloat (smallest 0.5 [ 3, 9, -1.5 ])",
             "largest \"b\" [ \"abc\", \"zz\", \"c\" ]", "String.fromList [ largest 'a' [ 'q', 'z', 'c' ] ]",
             "Debug.toString floats", "Debug.toString ints",
             "String.fromInt (scale 3 14)", "String.fromFloat (scale 3 0.5)",
             "Debug.toString (same \"a\" \"a\", same 1 2, same [ 1 ] [ 1 ])", "glue \"tail\" \"head-\"", "Debug.toString (glue [ 3 ] [ 1, 2 ])",
             "String.fromInt (difference 3 10)", "String.fromFloat (difference 0.5 2)"]
    return {"Main.elm": main_module([], defs, items)}


def r1_sized():
    defs = SUM + """
double : a -> a
    where
        a has add : a -> a -> a
double x =
    add x x
"""
    items = []
    for t in ["Int8", "Word8", "Int16", "Word16", "Int32", "Word32"]:
        f = lambda n, t=t: "(%s.fromInt (%d))" % (t, n)
        items += ["%s.toString (sum [ %s, %s, %s ])" % (t, f(100), f(100), f(100)),
                  "%s.toString (double %s)" % (t, f(2 ** 31 - 3)), "%s.toString (largest %s [ %s, %s ])" % (t, f(0), f(-1), f(5))]
    g = lambda x: "(Float32.fromFloat %s)" % x
    items += ["Float32.toString (sum [ %s, %s ])" % (g("0.1"), g("0.2")), "Float32.toString (double %s)" % g("3.0e38"),
              "Float32.toString (largest %s [ %s, %s ])" % (g("0"), g("(-1)"), g("2.5"))]
    imports = ["import %s exposing (%s)" % (t, t) for t in ["Int8", "Word8", "Int16", "Word16", "Int32", "Word32", "Float32"]]
    return {"Main.elm": main_module(imports, defs, items)}


def r1_partial():
    defs = MONEY + SUM + """
scaleBy : Int -> a -> a
    where
        a has zero : a
        a has add : a -> a -> a
scaleBy k x =
    List.foldl add zero (List.repeat k x)


origin : a
    where
        a has zero : a
origin =
    zero


originMoney : Money
originMoney =
    origin


originInt : Int
originInt =
    origin
"""
    items = ["Debug.toString (List.map (scaleBy 3) [ Money 1, Money 2 ])", "Debug.toString (List.map sum [ [ Money 1 ], [ Money 2, Money 3 ] ])",
             "Debug.toString (List.map (scaleBy 2) [ 5, 6 ])", "Debug.toString originMoney", "Debug.toString originInt",
             "Debug.toString (let f = scaleBy 4 in f (Money 5))",
             "Debug.toString ((\\m -> case m of Money n -> sum [ m, Money n ]) (Money 8))"]
    return {"Main.elm": main_module([], defs, items)}


def r4_compare():
    defs = MONEY
    a, b = "(Money 1)", "(Money 2)"
    items = []
    for x, y in [(a, b), (b, a), (a, a)]:
        items += ["Debug.toString ( %s < %s, %s > %s )" % (x, y, x, y), "Debug.toString ( %s <= %s, %s >= %s )" % (x, y, x, y),
                  "Debug.toString (compare %s %s)" % (x, y), "Debug.toString ( %s == %s, %s /= %s )" % (x, y, x, y)]
    items += ["Debug.toString (List.sortWith compare [ Money 3, Money 1, Money 2 ])",
              "Debug.toString (List.map2 (<) [ Money 1, Money 5 ] [ Money 2, Money 4 ])",
              "Debug.toString (List.filter ((>) (Money 3)) [ Money 1, Money 5, Money 3 ])",
              "Debug.toString (List.map2 compare [ Money 1, Money 5 ] [ Money 2, Money 4 ])",
              "Debug.toString (let lt a b = a <= b in lt 4 5)"]
    return {"Main.elm": main_module([], defs, items)}


def r4_eq():
    defs = MONEY + """
type Shape
    = Circle Money
    | Box { w : Int, h : Int }
"""
    items = ["Debug.toString (Money 1 == Money 1, Money 1 /= Money 2)", "Debug.toString (Circle (Money 2) == Circle (Money 2))",
             "Debug.toString (Box { w = 1, h = 2 } == Box { w = 1, h = 3 })", "Debug.toString ([ Money 1 ] == [ Money 1 ], ( Money 1, 2 ) == ( Money 1, 2 ))",
             "Debug.toString (Money 3 < Money 2 && Money 3 /= Money 2)"]
    return {"Main.elm": main_module([], defs, items)}


def r4_arith():
    defs = MONEY
    items = ["Debug.toString (Money 1 + Money 2)", "Debug.toString (Money 1 - Money 2)", "Debug.toString (Money 6 * Money 7)",
             "Debug.toString (Money 2 ^ Money 10)", "Debug.toString (negate (Money 30))", "Debug.toString (abs (Money -5))",
             "Debug.toString (-(Money 4))",
             "Debug.toString (List.foldl (+) (Money 0) [ Money 1, Money 2 ])", "Debug.toString (List.map2 (*) [ Money 2 ] [ Money 5 ])",
             "Debug.toString (List.map ((+) (Money 10)) [ Money 1 ])", "Debug.toString (List.map negate [ Money 1 ])",
             "Debug.toString ((Money 1 + Money 2) * Money 3 - Money 4)"]
    return {"Main.elm": main_module([], defs, items)}


def r4_foreign_type():
    m = "module M exposing (Money(..))\n\n" + MONEY
    items = ["Debug.toString (Money 1 + Money 2)", "Debug.toString (Money 1 < Money 2)", "Debug.toString (compare (Money 1) (Money 2))",
             "Debug.toString (Money 9 >= Money 2)", "Debug.toString (negate (Money 1))"]
    return {"M.elm": m, "Main.elm": main_module(["import M exposing (Money(..))"], "", items)}


INT_RANGE = {"Int8": (-128, 127), "Int16": (-32768, 32767), "Int32": (-2 ** 31, 2 ** 31 - 1),
             "Word8": (0, 255), "Word16": (0, 65535), "Word32": (0, 2 ** 32 - 1)}


def r4_sized(t):
    lo, hi = INT_RANGE[t]
    f = lambda n: "(%s.fromInt (%d))" % (t, n)
    s = lambda e: "%s.toString (%s)" % (t, e)
    items = []
    for x, y in [(hi, 1), (lo, 1), (hi, hi), (lo, -1), (7, 2), (-7, 2), (hi // 2 + 3, 3), (12345, 678)]:
        a, b = f(x), f(y)
        items += [s("%s + %s" % (a, b)), s("%s - %s" % (a, b)), s("%s * %s" % (a, b)), s("%s // %s" % (a, b)),
                  s("modBy %s %s" % (b, a)), s("remainderBy %s %s" % (b, a)),
                  "Debug.toString ( %s < %s, %s > %s )" % (a, b, a, b), "Debug.toString ( %s <= %s, %s >= %s )" % (a, b, a, b),
                  "Debug.toString ( compare %s %s, %s == %s )" % (a, b, a, b)]
    items += [s("negate %s" % f(lo)), s("abs %s" % f(lo)), s("-%s" % f(5)), s("%s ^ %s" % (f(3), f(25))), s("%s ^ %s" % (f(2), f(7))),
              s("%s // %s" % (f(5), f(0))),
              "Debug.toString (List.map %s.toString (List.map2 (+) [ %s, %s ] [ %s, %s ]))" % (t, f(hi), f(lo), f(1), f(-1)),
              s("List.foldl (*) %s [ %s, %s, %s ]" % (f(1), f(77), f(91), f(203))),
              "Debug.toString (List.map %s.toString (List.sortWith compare [ %s, %s, %s ]))" % (t, f(3), f(hi), f(lo))]
    return {"Main.elm": main_module(["import %s exposing (%s)" % (t, t)], "", items)}


def r4_float32():
    g = lambda x: "(Float32.fromFloat %s)" % x
    s = lambda e: "Float32.toString (%s)" % e
    nan = "(Float32.div %s %s)" % (g("0"), g("0"))
    inf = "(Float32.div %s %s)" % (g("1"), g("0"))
    items = []
    for x, y in [(g("0.1"), g("0.2")), (g("3.0e38"), g("3.0e38")), (g("1"), g("3")), (g("(-2.5)"), g("1.0e-40")), (nan, g("1")), (inf, g("(-1)"))]:
        items += [s("%s + %s" % (x, y)), s("%s - %s" % (x, y)), s("%s * %s" % (x, y)), s("%s / %s" % (x, y)),
                  "Debug.toString ( %s < %s, %s > %s )" % (x, y, x, y), "Debug.toString ( %s <= %s, %s >= %s )" % (x, y, x, y),
                  "Debug.toString ( compare %s %s, %s == %s )" % (x, y, x, y),
                  "Debug.toString ( %s < %s, %s >= %s )" % (y, x, y, x)]
    items += [s("negate %s" % g("0.5")), s("abs %s" % g("(-7.25)")), s("%s ^ %s" % (g("2"), g("0.5"))), s("-%s" % g("1.5")),
              s("List.foldl (+) %s [ %s, %s, %s ]" % (g("0"), g("0.1"), g("0.2"), g("0.3")))]
    return {"Main.elm": main_module(["import Float32 exposing (Float32)"], "", items)}


def r1_contexts():
    defs = MONEY + SUM + """
type alias Account =
    { name : String, balance : Money }


deposit : Money -> Account -> Account
deposit m acc =
    { acc | balance = sum [ acc.balance, m ] }


classify : Money -> String
classify m =
    if m < Money 10 then
        "big"
    else
        case compare m (Money 100) of
            LT ->
                "huge"

            _ ->
                "small"
"""
    items = ["Debug.toString (deposit (Money 5) { name = \"a\", balance = Money 7 })",
             "Debug.toString (List.map classify [ Money 1, Money 50, Money 500 ])",
             "Debug.toString ([ Money 3, Money 4 ] |> List.map (\\m -> m + Money 1) |> sum)",
             "Debug.toString (let total = sum [ Money 2, Money 2 ] in ( total, total * Money 3 ))",
             "Debug.toString (case [ Money 1, Money 2 ] of\n            x :: rest ->\n                largest x rest\n\n            [] ->\n                Money 0\n        )"]
    return {"Main.elm": main_module([], defs, items)}


def r1_two_vars():
    defs = MONEY + """
weigh : b -> List ( a, b ) -> ( a, b )
    where
        a has zero : a
        a has add : a -> a -> a
        b has compare : b -> b -> Order
weigh low pairs =
    List.foldl (\\( x, y ) ( sx, my ) -> ( add x sx, if compare y my == GT then y else my )) ( zero, low ) pairs
"""
    w = lambda n: "(Word8.fromInt %d)" % n
    items = ["Debug.toString (Tuple.mapSecond Word8.toString (weigh %s [ ( Money 1, %s ), ( Money 2, %s ), ( Money 3, %s ) ]))" % (w(0), w(7), w(200), w(9)),
             "Debug.toString (weigh \"\" [ ( 1.5, \"b\" ), ( 2, \"z\" ), ( 3, \"a\" ) ])",
             "Debug.toString (Tuple.mapFirst Word8.toString (weigh (Money 50) [ ( %s, Money 4 ), ( %s, Money 1 ) ]))" % (w(250), w(10))]
    return {"Main.elm": main_module(["import Word8 exposing (Word8)"], defs, items)}


def r4_sized_chain():
    items = []
    for t, seed in [("Int32", 7), ("Word32", 11), ("Int16", 13), ("Word16", 17), ("Int8", 19), ("Word8", 23)]:
        f = lambda n, t=t: "(%s.fromInt (%d))" % (t, n)
        items.append("%s.toString (List.foldl (\\i acc -> acc * %s + %s.fromInt i - %s) %s (List.range 1 60))" % (t, f(seed * 1000003), t, f(seed), f(1)))
        items.append("Debug.toString (List.map %s.toString (List.sortWith compare (List.map (\\i -> %s.fromInt (i * 2654435761)) (List.range 1 9))))" % (t, t))
        items.append("Debug.toString (List.length (List.filter (\\i -> %s.fromInt (i * 40503) < %s.fromInt (i * 2246822519)) (List.range 1 200)))" % (t, t))
    imports = ["import %s exposing (%s)" % (t, t) for t in ["Int8", "Word8", "Int16", "Word16", "Int32", "Word32"]]
    return {"Main.elm": main_module(imports, "", items)}


def r1_builtin_containers():
    defs = SUM + """
glue : a -> a -> a
    where
        a has append : a -> a -> a
glue x y =
    append y x
"""
    items = ["Debug.toString (largest [ 1, 2 ] [ [ 3 ], [ 1, 5 ], [ 3, 0 ] ])", "Debug.toString (largest ( 1, \"a\" ) [ ( 1, \"b\" ), ( 0, \"z\" ) ])",
             "Debug.toString (largest ( 'a', 2, 3.5 ) [ ( 'a', 2, 4 ) ])", "Debug.toString (glue [ [ 1 ] ] [ [ 2, 3 ] ])",
             "Debug.toString (largest \"m\" (String.split \" \" \"the quick brown fox\"))"]
    return {"Main.elm": main_module([], defs, items)}


def cases():
    out = [("jsd1-r1-local", r1_local), ("jsd1-r1-foreign", r1_foreign), ("jsd1-r1-builtin", r1_builtin), ("jsd1-r1-sized", r1_sized),
           ("jsd1-r1-partial", r1_partial), ("jsd1-r4-compare", r4_compare), ("jsd1-r4-eq", r4_eq), ("jsd1-r4-arith", r4_arith),
           ("jsd1-r4-foreign-type", r4_foreign_type), ("jsd1-r1-contexts", r1_contexts), ("jsd1-r1-two-vars", r1_two_vars),
           ("jsd1-r4-sized-chain", r4_sized_chain), ("jsd1-r1-builtin-containers", r1_builtin_containers)]
    out += [("jsd1-r4-%s" % t.lower(), (lambda t=t: r4_sized(t))) for t in INT_RANGE]
    out += [("jsd1-r4-float32", r4_float32)]
    return [(n, (lambda mk=mk: (mk(), None))) for n, mk in out]
