"""jsc/jsd3.py -- JS-d3 cases (rule 5, members inside containers, let copies, types with their own `eq`;
docs/JS-FEATURES-DESIGN.md sections 2 and 8) for jsc/run.py.

Each case is a program (a dict of files under src/) built to JavaScript and to C; the C output is the oracle.
  jsd3-sel-*    rule 5: bare attached function names (selectors, A5b) at known types and at a variable of a `where`
  jsd3-inf-*    rule 5: definitions without a type annotation whose requirements were inferred (A5a) get hidden
                parameters: calls, selectors, chains decided by the subject's member, operators, recursion, other modules
  jsd3-let-*    scope 4: a let definition used at several types is elaborated once per instance
  jsd3-eq-*     scope 5: `==` and `/=` at a type with its own `eq`, inside lists, tuples, records, Maybe, Array and Dict
                values, through a `where` dictionary, and polymorphic `==` in a program that has such a type
  jsd3-cmp-*    scope 2: `compare`, `<` on lists and tuples of a type with `compare`; List.sort and List.sortBy
Programs keep to Int below 2^53, no division of Int by zero, ASCII strings (section 5 of the design note).
"""

from jsd1 import main_module, MONEY

VEC = """
type Vec
    = Vec Int Int
    where
        zero : Vec
        zero =
            Vec 0 0

        add : Vec -> Vec -> Vec
        add (Vec a b) (Vec c d) =
            Vec (a + c) (b + d)
"""

NAME = """
type Name
    = Name String
    where
        eq : Name -> Name -> Bool
        eq (Name a) (Name b) =
            String.toLower a == String.toLower b
"""

RATIO = """
type Ratio
    = Ratio Int Int
    where
        div : Ratio -> Ratio -> Ratio
        div (Ratio a b) (Ratio c d) =
            Ratio (a * d) (b * c)
"""

CHAIN = """
type T
    = T Int
    where
        f : T -> Int
        f (T n) =
            n * 10


type W
    = W T
    where
        f : W -> T
        f (W t) =
            t


get : a -> b
    where
        a has f : a -> b
get x =
    f x
"""


def sel_top():
    defs = MONEY + VEC + """
both =
    ( add (Money 1) (Money 2), add (Vec 1 2) (Vec 3 4) )


none : ( Money, Vec )
none =
    ( zero, zero )
"""
    return {"Main.elm": main_module([], defs, ["Debug.toString both", "Debug.toString none", "Debug.toString (add zero (Money 7))"])}


def sel_where():
    defs = MONEY + VEC + """
total : List a -> a
    where
        a has zero : a
        a has add : a -> a -> a
total xs =
    List.foldl add zero xs
"""
    return {"Main.elm": main_module([], defs, ["Debug.toString (total [ Money 1, Money 2 ])", "Debug.toString (total [ Vec 1 2, Vec 3 4 ])",
                                               "Debug.toString (total [ 1, 2, 3 ])"])}


def inf_call():
    defs = MONEY + """
sum : List a -> a
    where
        a has zero : a
        a has add : a -> a -> a
sum xs =
    List.foldl add zero xs


total xs =
    sum xs


twice xs =
    add (total xs) (total xs)
"""
    return {"Main.elm": main_module([], defs, ["Debug.toString (total [ Money 1, Money 2 ])", "Debug.toString (total [ 4, 5 ])",
                                               "Debug.toString (twice [ Money 3 ])"])}


def inf_sel():
    defs = MONEY + VEC + """
total xs =
    List.foldl add zero xs


out =
    ( total [ Money 1, Money 2 ], total [ Vec 1 2, Vec 3 4 ] )
"""
    return {"Main.elm": main_module([], defs, ["Debug.toString out", "Debug.toString (List.map total [ [ Money 5 ], [] ])"])}


def inf_chain():
    defs = CHAIN + """
get1 t =
    get t


get2 w =
    get (get w)
"""
    return {"Main.elm": main_module([], defs, ["Debug.toString ( get2 (W (T 41)) + 1, get1 (W (T 5)), get1 (T 3) )"])}


def inf_op():
    defs = RATIO + """
half x y =
    x / y


apply x =
    half x x
"""
    return {"Main.elm": main_module([], defs, ["Debug.toString ( half (Ratio 1 2) (Ratio 3 4), apply (Ratio 2 3), half 3.0 2.0 )"])}


def inf_rec():
    defs = MONEY + """
times n x =
    if n <= 0 then
        zero

    else
        add x (times (n - 1) x)
"""
    return {"Main.elm": main_module([], defs, ["Debug.toString (times 3 (Money 4))", "Debug.toString (times 4 2)"])}


def inf_foreign():
    # the types and the inferred definitions in another module
    lib = "module Lib exposing (Money(..), Vec(..), total, double)\n\n" + MONEY + VEC + "\n\ntotal xs =\n    List.foldl add zero xs\n\n\ndouble x =\n    add x x\n"
    main = main_module(["import Lib exposing (Money(..), Vec(..))"], "", ["Debug.toString ( Lib.total [ Money 2, Money 3 ], Lib.total [ Vec 1 1 ] )",
                                                                           "Debug.toString ( Lib.double (Money 21), Lib.double (Vec 2 3) )"])
    return {"Main.elm": main, "Lib.elm": lib}


def let_two():
    defs = MONEY + VEC + """
both : ( Money, Vec )
both =
    let
        sum2 a b =
            add a b
    in
    ( sum2 (Money 1) (Money 2), sum2 (Vec 1 2) (Vec 3 4) )


cmp : ( Bool, Bool )
cmp =
    let
        lt a b =
            a < b
    in
    ( lt (Money 4) (Money 5), lt 4 5 )
"""
    return {"Main.elm": main_module([], defs, ["Debug.toString both", "Debug.toString cmp"])}


def let_sel():
    defs = MONEY + VEC + """
out : ( Money, Vec, Int )
out =
    let
        total xs =
            List.foldl add zero xs
    in
    ( total [ Money 1, Money 2 ], total [ Vec 5 6 ], total [ 1, 2, 3 ] )
"""
    return {"Main.elm": main_module([], defs, ["Debug.toString out"])}


def eq_direct():
    defs = NAME
    items = ["Debug.toString ( Name \"Ann\" == Name \"ANN\", Name \"Ann\" /= Name \"ANN\", Name \"a\" == Name \"b\" )",
             "Debug.toString (List.map2 (==) [ Name \"x\", Name \"y\" ] [ Name \"X\", Name \"z\" ])",
             "Debug.toString (List.map2 (/=) [ Name \"x\" ] [ Name \"X\" ])",
             "Debug.toString (List.filter (\\n -> n == Name \"BOB\") [ Name \"bob\", Name \"al\", Name \"Bob\" ])"]
    return {"Main.elm": main_module([], defs, items)}


def eq_containers():
    defs = NAME
    items = ["Debug.toString ( [ Name \"a\", Name \"B\" ] == [ Name \"A\", Name \"b\" ], [ Name \"a\" ] == [ Name \"a\", Name \"b\" ] )",
             "Debug.toString ( ( Name \"x\", 1 ) == ( Name \"X\", 1 ), ( Name \"x\", 1 ) == ( Name \"X\", 2 ) )",
             "Debug.toString (( Name \"x\", Name \"y\", \"z\" ) == ( Name \"X\", Name \"Y\", \"z\" ))",
             "Debug.toString ( { n = Name \"r\", k = 1 } == { n = Name \"R\", k = 1 }, { n = Name \"r\", k = 1 } /= { n = Name \"R\", k = 2 } )",
             "Debug.toString ( Just (Name \"m\") == Just (Name \"M\"), Just (Name \"m\") == Nothing, Maybe.map Name Nothing == Nothing )",
             "Debug.toString ( [ [ Name \"a\" ], [] ] == [ [ Name \"A\" ], [] ], [ Just ( Name \"q\", 2 ) ] == [ Just ( Name \"Q\", 2 ) ] )"]
    return {"Main.elm": main_module([], defs, items)}


def eq_collections():
    defs = NAME
    items = ["Debug.toString (Array.fromList [ Name \"a\", Name \"b\" ] == Array.fromList [ Name \"A\", Name \"B\" ])",
             "Debug.toString (Array.fromList [ Name \"a\" ] == Array.fromList [ Name \"a\", Name \"b\" ])",
             "Debug.toString (Dict.fromList [ ( 1, Name \"a\" ) ] == Dict.fromList [ ( 1, Name \"A\" ) ])",
             "Debug.toString (Dict.fromList [ ( 1, Name \"a\" ) ] == Dict.fromList [ ( 2, Name \"A\" ) ])",
             "Debug.toString (Array.fromList (List.map (\\i -> Name (String.fromInt i)) (List.range 1 40)) == Array.fromList (List.map (\\i -> Name (String.fromInt i)) (List.range 1 40)))"]
    return {"Main.elm": main_module(["import Array", "import Dict"], defs, items)}


def eq_where():
    defs = NAME + """
allSame : List a -> List a -> Bool
    where
        a has eq : a -> a -> Bool
allSame xs ys =
    xs == ys


count : a -> List a -> Int
    where
        a has eq : a -> a -> Bool
count x xs =
    List.length (List.filter (\\y -> y == x) xs)
"""
    items = ["Debug.toString (allSame [ Name \"a\" ] [ Name \"A\" ])", "Debug.toString (allSame [ 1, 2 ] [ 1, 3 ])",
             "Debug.toString (count (Name \"x\") [ Name \"X\", Name \"y\", Name \"x\" ])", "Debug.toString (count 2 [ 1, 2, 2 ])"]
    return {"Main.elm": main_module([], defs, items)}


def eq_poly_plain():
    # a polymorphic `==` and List.member at types without `eq`, in a program that has one: not refused
    defs = NAME + """
same : a -> a -> Bool
same x y =
    x == y
"""
    items = ["Debug.toString ( same 1 1, same \"a\" \"b\", same [ 1 ] [ 1 ] )", "Debug.toString (List.member 3 [ 1, 2, 3 ])",
             "Debug.toString (Name \"q\" == Name \"Q\")"]
    return {"Main.elm": main_module([], defs, items)}


def eq_param():
    defs = """
type Pair a
    = Pair a a
    where
        eq : Pair a -> Pair a -> Bool
        eq (Pair a b) (Pair c d) =
            (a == c && b == d) || (a == d && b == c)
"""
    items = ["Debug.toString ( Pair 1 2 == Pair 2 1, Pair 1 2 == Pair 1 3, [ Pair \"a\" \"b\" ] == [ Pair \"b\" \"a\" ] )"]
    return {"Main.elm": main_module([], defs, items)}


def cmp_list():
    defs = MONEY
    items = ["Debug.toString ( compare [ Money 1, Money 2 ] [ Money 1, Money 3 ], compare [ Money 1 ] [ Money 1, Money 0 ], compare [] [ Money 5 ] )",
             "Debug.toString ( compare ( Money 1, 2 ) ( Money 2, 1 ), compare ( Money 1, 2 ) ( Money 1, 1 ), ( Money 3, \"a\", 1 ) < ( Money 3, \"a\", 2 ) )",
             "Debug.toString ( [ Money 4 ] < [ Money 5 ], ( Money 1, 1 ) >= ( Money 2, 1 ), max [ Money 1 ] [ Money 2 ] )"]
    return {"Main.elm": main_module([], defs, items)}


def cmp_sort():
    defs = MONEY
    items = ["Debug.toString (List.sort [ Money 2, Money 9, Money 4 ])",
             "Debug.toString (List.sortBy Tuple.first [ ( Money 1, \"a\" ), ( Money 3, \"b\" ), ( Money 2, \"c\" ) ])",
             "Debug.toString (List.sort [ ( Money 1, 2 ), ( Money 1, 1 ), ( Money 5, 0 ) ])",
             "Debug.toString (List.sortBy .k [ { k = Money 1, n = 1 }, { k = Money 3, n = 3 }, { k = Money 2, n = 2 } ])",
             "Debug.toString (List.sort [ [ Money 1, Money 2 ], [ Money 1 ], [ Money 3 ] ])"]
    return {"Main.elm": main_module([], defs, items)}


def mixed():
    defs = MONEY + NAME + """
pick xs =
    List.foldl (\\x acc -> if x < acc then x else acc) (Money 1000) xs


names : List Name
names =
    [ Name "a", Name "B" ]
"""
    items = ["Debug.toString (pick [ Money 3, Money 7 ])", "Debug.toString (names == [ Name \"A\", Name \"b\" ])",
             "Debug.toString (List.map (\\n -> n == Name \"a\") names)"]
    return {"Main.elm": main_module([], defs, items)}


def cases():
    out = [("jsd3-sel-top", sel_top), ("jsd3-sel-where", sel_where), ("jsd3-inf-call", inf_call), ("jsd3-inf-sel", inf_sel),
           ("jsd3-inf-chain", inf_chain), ("jsd3-inf-op", inf_op), ("jsd3-inf-rec", inf_rec), ("jsd3-inf-foreign", inf_foreign),
           ("jsd3-let-two", let_two), ("jsd3-let-sel", let_sel), ("jsd3-eq-direct", eq_direct), ("jsd3-eq-containers", eq_containers),
           ("jsd3-eq-collections", eq_collections), ("jsd3-eq-where", eq_where), ("jsd3-eq-poly-plain", eq_poly_plain),
           ("jsd3-eq-param", eq_param), ("jsd3-cmp-list", cmp_list), ("jsd3-cmp-sort", cmp_sort), ("jsd3-mixed", mixed)]
    return [(n, (lambda mk=mk: (mk(), None))) for n, mk in out]
