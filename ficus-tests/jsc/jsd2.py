"""jsc/jsd2.py -- JS-d2 cases (elaboration rules 2 and 3, JS-d1's leftovers; docs/JS-FEATURES-DESIGN.md sections 2 and 8) for jsc/run.py.

Each case is a program (a dict of files under src/) built to JavaScript and to C; the C output is the oracle.
  jsd2-r2-*     rule 2: inside a constrained function a use at its own type variable passes its hidden parameter (nested calls,
                values, lambdas, other modules, sized types)
  jsd2-r3-*     rule 3: a member with requirements of its own is the member applied to the members it requires (hoisted when
                constant, a closure over the hidden parameter inside a constrained function), also as a value
  jsd2-max-*    max, min, clamp at custom and sized types (through compare)
  jsd2-lit-*    Int and Float literals at sized and custom types
  jsd2-letpoly-* a let definition generalized over comparable / number used at one custom or sized type
Programs keep to Int below 2^53, no division of Int by zero, ASCII strings (section 5 of the design note).
"""

from jsd1 import main_module, MONEY, SUM

SHOW_MONEY = MONEY.replace("""        toInt : Money -> Int""", """        show : Money -> String
        show (Money a) =
            "$" ++ String.fromInt a

        toInt : Money -> Int""")

TREE = """
type Tree a
    = Leaf
    | Node (Tree a) a (Tree a)
    where
        show : Tree a -> String
            where
                a has show as showA : a -> String
        show t =
            case t of
                Leaf ->
                    "."

                Node l x r ->
                    "(" ++ show l ++ showA x ++ show r ++ ")"


type Pair a b
    = Pair a b
    where
        show : Pair a b -> String
            where
                a has show as showA : a -> String
                b has show as showB : b -> String
        show (Pair x y) =
            "<" ++ showA x ++ "|" ++ showB y ++ ">"


type Label
    = Label String
    where
        show : Label -> String
        show (Label s) =
            s
"""

DESCRIBE = """
describe : t -> String
    where
        t has show : t -> String
describe x =
    "[" ++ show x ++ "]"


describeAll : List t -> String
    where
        t has show : t -> String
describeAll xs =
    String.join "," (List.map describe xs)
"""

INNER_OUTER = """
inner : a -> a -> Bool
    where
        a has compare : a -> a -> Order
inner x y =
    compare x y == LT


middle : a -> a -> ( Bool, Bool )
    where
        a has compare : a -> a -> Order
middle x y =
    ( inner x y, inner y x )


outer : a -> a -> a -> ( ( Bool, Bool ), Bool )
    where
        a has compare : a -> a -> Order
outer x y z =
    ( middle x y, inner z x )
"""


def r2_nested():
    defs = MONEY + INNER_OUTER
    items = ["Debug.toString (outer (Money 1) (Money 2) (Money 3))", "Debug.toString (outer 1 2 3)",
             "Debug.toString (outer \"b\" \"a\" \"c\")", "Debug.toString (middle 2.5 1.5)", "Debug.toString (inner (Money 5) (Money 4))"]
    return {"Main.elm": main_module([], defs, items)}


def r2_deep():
    defs = MONEY + SUM + """
total : List (List a) -> a
    where
        a has zero : a
        a has add : a -> a -> a
total xss =
    sum (List.map sum xss)


grand : List (List (List a)) -> a
    where
        a has zero : a
        a has add : a -> a -> a
grand xsss =
    total (List.map (\\xss -> [ total xss ]) xsss)


bestSum : List (List a) -> a -> a
    where
        a has zero : a
        a has add : a -> a -> a
        a has compare : a -> a -> Order
bestSum xss low =
    largest low (List.map sum xss)
"""
    items = ["Debug.toString (grand [ [ [ Money 1, Money 2 ] ], [ [ Money 3 ], [ Money 4 ] ] ])", "Debug.toString (grand [ [ [ 1, 2 ], [ 3 ] ] ])",
             "Debug.toString (total [ [ 0.5 ], [ 0.25, 1 ] ])", "Debug.toString (bestSum [ [ Money 1, Money 2 ], [ Money 9 ], [] ] (Money 50))",
             "Debug.toString (bestSum [ [ 1, 2 ], [ 9 ] ] 0)"]
    return {"Main.elm": main_module([], defs, items)}


def r2_value():
    defs = SHOW_MONEY + DESCRIBE + """
describeBoth : ( t, t ) -> String
    where
        t has show : t -> String
describeBoth ( x, y ) =
    let
        f =
            describe
    in
    f x ++ "&" ++ (describe >> String.toUpper) y


apply : (t -> String) -> t -> String
apply f x =
    f x


describeVia : t -> String
    where
        t has show : t -> String
describeVia x =
    apply describe x ++ apply show x
"""
    items = ["describeAll [ Money 1, Money 22 ]", "describeBoth ( Money 3, Money 4 )", "describeVia (Money 5)", "describeAll (List.drop 3 [ Money 1 ])"]
    return {"Main.elm": main_module([], defs, items)}


def r2_lambda():
    defs = MONEY + SUM + """
sums : List (List a) -> List a
    where
        a has zero : a
        a has add : a -> a -> a
sums xss =
    List.map (\\xs -> sum xs) xss


partials : List a -> List a
    where
        a has zero : a
        a has add : a -> a -> a
partials xs =
    let
        step x acc =
            case acc of
                [] ->
                    [ add x zero ]

                y :: _ ->
                    add x y :: acc
    in
    List.reverse (List.foldl step [] xs) ++ [ sum xs ]


pairUp : a -> List a -> List ( a, a )
    where
        a has compare : a -> a -> Order
pairUp first xs =
    List.map (\\x -> ( largest first [ x ], x )) xs
"""
    items = ["Debug.toString (sums [ [ Money 1, Money 2 ], [], [ Money 5 ] ])", "Debug.toString (partials [ Money 1, Money 2, Money 3 ])",
             "Debug.toString (partials [ 1, 2, 3 ])", "Debug.toString (pairUp (Money 4) [ Money 1, Money 9 ])", "Debug.toString (pairUp 4 [ 1, 9 ])"]
    return {"Main.elm": main_module([], defs, items)}


def r2_zero_arg():
    defs = MONEY + """
origin : a
    where
        a has zero : a
origin =
    zero


twoOrigins : a -> ( a, a )
    where
        a has zero : a
        a has add : a -> a -> a
twoOrigins x =
    ( origin, add x origin )
"""
    items = ["Debug.toString (twoOrigins (Money 7))", "Debug.toString (twoOrigins 7)", "Debug.toString (twoOrigins 0.5)"]
    return {"Main.elm": main_module([], defs, items)}


def r2_sized():
    defs = SUM + """
mean : List a -> Int -> a
    where
        a has zero : a
        a has add : a -> a -> a
        a has idiv : a -> a -> a
        a has fromInt : Int -> a
mean xs n =
    idiv (sum xs) (fromInt n)


span : a -> List a -> ( a, a )
    where
        a has compare : a -> a -> Order
        a has sub : a -> a -> a
span first xs =
    ( largest first xs, sub (largest first xs) first )
"""
    items = []
    for t in ["Int8", "Word8", "Int16", "Word16", "Int32", "Word32"]:
        f = lambda n, t=t: "(%s.fromInt (%d))" % (t, n)
        items += ["%s.toString (mean [ %s, %s, %s ] 3)" % (t, f(100), f(90), f(80)),
                  "Debug.toString (Tuple.mapBoth %s.toString %s.toString (span %s [ %s, %s ]))" % (t, t, f(3), f(-1), f(120))]
    g = lambda x: "(Float32.fromFloat %s)" % x
    items += ["Debug.toString (Tuple.mapBoth Float32.toString Float32.toString (span %s [ %s, %s ]))" % (g("0.1"), g("0.7"), g("(-2)"))]
    imports = ["import %s exposing (%s)" % (t, t) for t in ["Int8", "Word8", "Int16", "Word16", "Int32", "Word32", "Float32"]]
    return {"Main.elm": main_module(imports, defs, items)}


def r2_foreign():
    m = "module M exposing (Money(..))\n\n" + SHOW_MONEY
    b = "module B exposing (describe, describeAll)\n\n" + DESCRIBE
    c = """module C exposing (report, report2)

import B


report : String -> List t -> String
    where
        t has show : t -> String
report title xs =
    title ++ ": " ++ B.describeAll xs


report2 : t -> t -> String
    where
        t has show : t -> String
report2 x y =
    report "two" [ x, y ] ++ B.describe y
"""
    items = ["C.report \"m\" [ Money 1, Money 2 ]", "C.report2 (Money 8) (Money 9)", "C.report \"none\" (List.drop 1 [ Money 1 ])"]
    return {"M.elm": m, "B.elm": b, "C.elm": c, "Main.elm": main_module(["import C", "import M exposing (Money(..))"], "", items)}


def r2_two_vars():
    defs = SHOW_MONEY + """
swapShow : ( a, b ) -> String
    where
        a has show : a -> String
        b has show as showB : b -> String
swapShow ( x, y ) =
    showPair ( y, x ) ++ showPair ( x, y ) ++ showB y


showPair : ( p, q ) -> String
    where
        p has show : p -> String
        q has show as showQ : q -> String
showPair ( x, y ) =
    show x ++ "/" ++ showQ y


type Tag
    = Tag Int
    where
        show : Tag -> String
        show (Tag n) =
            "#" ++ String.fromInt n
"""
    items = ["swapShow ( Money 1, Tag 2 )", "swapShow ( Tag 3, Tag 4 )", "swapShow ( Money 5, Money 6 )"]
    return {"Main.elm": main_module([], defs, items)}


def r3_show():
    defs = SHOW_MONEY + TREE + DESCRIBE
    tm = "(Node (Node Leaf (Money 1) Leaf) (Money 2) Leaf)"
    items = ["describe %s" % tm, "describeAll [ %s, Leaf ]" % tm,
             "describe (Node Leaf (Node Leaf (Money 7) Leaf) Leaf)",
             "describe (Pair (Money 1) (Label \"x\"))", "describeAll [ Pair (Label \"a\") (Node Leaf (Money 3) Leaf) ]",
             "describe (Node Leaf (Pair (Node Leaf (Label \"deep\") Leaf) (Money 4)) Leaf)",
             "describe %s ++ describe %s" % (tm, tm)]
    return {"Main.elm": main_module([], defs, items)}


def r3_dict():
    defs = SHOW_MONEY + TREE + DESCRIBE + """
showForest : List (Tree a) -> String
    where
        a has show : a -> String
showForest ts =
    describeAll ts ++ "/" ++ describe (Pair (List.length ts |> String.fromInt |> Label) (List.head ts |> Maybe.withDefault Leaf))


nested : a -> String
    where
        a has show : a -> String
nested x =
    describe (Node Leaf (Node Leaf x Leaf) Leaf)
"""
    items = ["showForest [ Node Leaf (Money 1) Leaf, Leaf ]", "showForest [ Node Leaf (Label \"q\") Leaf ]", "nested (Money 9)",
             "nested (Pair (Label \"l\") (Money 2))", "showForest (List.drop 1 [ Node Leaf (Money 1) Leaf ])"]
    return {"Main.elm": main_module([], defs, items)}


def r3_foreign():
    t = "module T exposing (Tree(..), Pair(..), Label(..))\n\n" + TREE
    m = "module M exposing (Money(..))\n\n" + SHOW_MONEY
    b = "module B exposing (describe, describeAll)\n\n" + DESCRIBE
    items = ["B.describe (Node Leaf (Money 1) (Node Leaf (Money 2) Leaf))", "B.describeAll [ Pair (Label \"k\") (Money 3) ]",
             "B.describe (Pair (Node Leaf (Label \"z\") Leaf) (Pair (Money 1) (Money 2)))"]
    return {"T.elm": t, "M.elm": m, "B.elm": b,
            "Main.elm": main_module(["import B", "import M exposing (Money(..))", "import T exposing (Tree(..), Pair(..), Label(..))"], "", items)}


def max_custom():
    defs = MONEY
    a, b, c = "(Money 1)", "(Money 2)", "(Money 3)"
    items = ["Debug.toString ( max %s %s, min %s %s )" % (a, b, a, b), "Debug.toString ( max %s %s, min %s %s )" % (b, a, b, a),
             "Debug.toString (clamp %s %s %s)" % (c, a, b), "Debug.toString (clamp %s %s (Money 5))" % (c, a),
             "Debug.toString (clamp %s %s (Money -4))" % (c, a), "Debug.toString (List.map2 max [ %s, %s ] [ %s, %s ])" % (a, c, b, b),
             "Debug.toString (List.foldl min (Money 50) [ %s, %s, %s ])" % (b, c, a), "Debug.toString (List.map (max %s) [ %s, %s ])" % (b, a, c),
             "Debug.toString (List.map (clamp %s %s) [ Money 0, %s, Money 9 ])" % (c, a, b)]
    return {"Main.elm": main_module([], defs, items)}


def max_sized():
    items = []
    for t, (lo, hi) in [("Int8", (-128, 127)), ("Word8", (0, 255)), ("Int16", (-32768, 32767)), ("Word32", (0, 2 ** 32 - 1)), ("Int32", (-2 ** 31, 2 ** 31 - 1))]:
        f = lambda n, t=t: "(%s.fromInt (%d))" % (t, n)
        s = lambda e, t=t: "%s.toString (%s)" % (t, e)
        items += [s("max %s %s" % (f(lo), f(hi))), s("min %s %s" % (f(lo), f(hi))), s("clamp %s %s %s" % (f(-5), f(5), f(hi))),
                  s("clamp %s %s %s" % (f(0), f(100), f(lo))), "Debug.toString (List.map %s.toString (List.map2 max [ %s, %s ] [ %s, %s ]))" % (t, f(1), f(hi), f(2), f(lo))]
    g = lambda x: "(Float32.fromFloat %s)" % x
    nan = "(Float32.div %s %s)" % (g("0"), g("0"))
    for x, y in [(g("0.1"), g("0.2")), (nan, g("1")), (g("1"), nan), (g("(-0)"), g("0"))]:
        items += ["Float32.toString (max %s %s)" % (x, y), "Float32.toString (min %s %s)" % (x, y),
                  "Float32.toString (clamp %s %s %s)" % (g("0"), g("1"), x)]
    imports = ["import %s exposing (%s)" % (t, t) for t in ["Int8", "Word8", "Int16", "Word32", "Int32", "Float32"]]
    return {"Main.elm": main_module(imports, "", items)}


def lit_sized():
    items = ["Word8.toString (Word8.fromInt 3 + 1)", "Word8.toString (Word8.fromInt 3 * 255)", "Int8.toString (Int8.fromInt 5 - 127)",
             "Int8.toString (-128 + Int8.fromInt 0)", "Int8.toString (Int8.fromInt 1 + -1)", "Word32.toString (Word32.fromInt 1 + 4294967294)",
             "Int32.toString (Int32.fromInt 1 + 2147483646)", "Int16.toString (List.foldl (+) 0 [ Int16.fromInt 30000, Int16.fromInt 30000 ])",
             "Word16.toString (65535 + Word16.fromInt 2)", "Float32.toString (Float32.fromFloat 0 + 16777217)", "Float32.toString (Float32.fromFloat 0 + 0.1)",
             "Float32.toString (Float32.fromFloat 1 + 3.0e38 * 2)", "Float32.toString (Float32.fromFloat 0 + 123456789)", "Float32.toString (-0.5 + Float32.fromFloat 0)",
             "Debug.toString (List.map Word8.toString [ 0, 1, 255 ])", "Debug.toString (List.map Int8.toString [ -1, 127 ])",
             "Debug.toString (List.map Float32.toString [ 0.1, 2, -7.25 ])"]
    imports = ["import %s exposing (%s)" % (t, t) for t in ["Int8", "Word8", "Int16", "Word16", "Int32", "Word32", "Float32"]]
    return {"Main.elm": main_module(imports, "", items)}


def lit_custom():
    defs = MONEY + """
type Cents
    = Cents Float
    where
        fromFloat : Float -> Cents
        fromFloat x =
            Cents (x * 100)

        add : Cents -> Cents -> Cents
        add (Cents a) (Cents b) =
            Cents (a + b)


inc : Money -> Money
inc m =
    m + 1


costs : List Money
costs =
    [ 1, 2, Money 3, 40 ]


price : Cents
price =
    0.25


withTax : Cents
withTax =
    Cents.add price 0.5
"""
    items = ["Debug.toString (inc (Money 4))", "Debug.toString costs", "Debug.toString (Money 3 * 2 - 1)", "Debug.toString (-(Money 4) + 2)",
             "Debug.toString price", "Debug.toString withTax", "Debug.toString (List.foldl (+) 0 costs)"]
    return {"Main.elm": main_module([], defs, items)}


def letpoly():
    defs = MONEY
    items = ["Debug.toString (let lt = (<=) in lt (Money 4) (Money 5))",
             "Debug.toString (let lt a b = a < b in ( lt (Money 4) (Money 5), lt (Money 6) (Money 5) ))",
             "Debug.toString (let pick = max in List.foldl pick (Money 3) [ Money 1, Money 9 ])",
             "Debug.toString (let ord = compare in List.sortWith ord [ Money 2, Money 7, Money 1 ])",
             "Debug.toString (let twice x = x + x in twice (Money 21))",
             "Debug.toString (let bump x = x + 1 in List.map bump [ Money 1, Money 2 ])"]
    return {"Main.elm": main_module([], defs, items)}


def letpoly_sized():
    items = ["Word8.toString (let bump x = x + 1 in bump (Word8.fromInt 255))", "Int8.toString (let lo a b = min a b in lo (Int8.fromInt 3) (Int8.fromInt -100))",
             "Debug.toString (let lt = (<) in List.map Word32.toString (List.filter (\\x -> lt x (Word32.fromInt 10)) [ Word32.fromInt 3, Word32.fromInt 4000000000 ]))",
             "Float32.toString (let half x = x / 2 in half (Float32.fromFloat 1))"]
    imports = ["import %s exposing (%s)" % (t, t) for t in ["Int8", "Word8", "Word32", "Float32"]]
    return {"Main.elm": main_module(imports, "", items)}


def mixed():
    defs = SHOW_MONEY + TREE + DESCRIBE + SUM + """
summary : List a -> String
    where
        a has zero : a
        a has add : a -> a -> a
        a has compare : a -> a -> Order
        a has show : a -> String
summary xs =
    describe (Pair (sum xs) (Node Leaf (largest (sum xs) xs) Leaf)) ++ describeAll [ Node Leaf (sum xs) Leaf ]
"""
    items = ["summary [ Money 1, Money 2, Money 3 ]", "summary [ Money 5 ]", "Debug.toString (max (Money 1) (Money 2) + 3)"]
    return {"Main.elm": main_module([], defs, items)}


def r2_letrec():
    defs = MONEY + SUM + """
runningSums : List a -> List a
    where
        a has zero : a
        a has add : a -> a -> a
runningSums xs =
    let
        go acc rest =
            case rest of
                [] ->
                    []

                x :: more ->
                    add acc x :: go (add acc x) more
    in
    go zero xs ++ [ sum (go zero xs) ]
"""
    items = ["Debug.toString (runningSums [ Money 1, Money 2, Money 3 ])", "Debug.toString (runningSums [ 1, 2, 3 ])",
             "Debug.toString (runningSums [ 0.5 ])"]
    return {"Main.elm": main_module([], defs, items)}


def r3_values():
    defs = SHOW_MONEY + TREE + DESCRIBE + """
trees : List (Tree Money)
trees =
    [ Leaf, Node Leaf (Money 1) Leaf ]


shown : List String
shown =
    List.map describe trees


pipeline : String
pipeline =
    trees |> List.map describe |> String.concat


forests : List String
forests =
    List.map describeAll [ trees, List.reverse trees ]
"""
    items = ["Debug.toString shown", "pipeline", "Debug.toString forests", "Debug.toString (List.map describe [ Pair (Label \"a\") (Node Leaf (Money 2) Leaf) ])"]
    return {"Main.elm": main_module([], defs, items)}


def cases():
    out = [("jsd2-r2-nested", r2_nested), ("jsd2-r2-deep", r2_deep), ("jsd2-r2-value", r2_value), ("jsd2-r2-lambda", r2_lambda),
           ("jsd2-r2-zero-arg", r2_zero_arg), ("jsd2-r2-sized", r2_sized), ("jsd2-r2-foreign", r2_foreign), ("jsd2-r2-two-vars", r2_two_vars), ("jsd2-r2-letrec", r2_letrec),
           ("jsd2-r3-show", r3_show), ("jsd2-r3-dict", r3_dict), ("jsd2-r3-foreign", r3_foreign), ("jsd2-r3-values", r3_values),
           ("jsd2-max-custom", max_custom), ("jsd2-max-sized", max_sized), ("jsd2-lit-sized", lit_sized), ("jsd2-lit-custom", lit_custom),
           ("jsd2-letpoly", letpoly), ("jsd2-letpoly-sized", letpoly_sized), ("jsd2-mixed", mixed)]
    return [(n, (lambda mk=mk: (mk(), None))) for n, mk in out]
