"""jsc/jsc2.py -- JS-c2 cases (typed element kinds of `Vector` on JavaScript, docs/JS-VECTOR-DESIGN.md sections 1, 3 and 4) for jsc/run.py.

Each case is a program built to JavaScript and to C; the C output is the oracle.
  jsc2-elem-<T>   every kernel of Vector at the element type T (Int, Float, Int64, Float64, Float32, Int8 .. Word64, Bool, Char, String):
                  building functions, updates of old versions, push past the capacity, append of one family, slice, map from and to
                  T, folds, filter, sorts, ==, Debug.toString; the elements printed with T's own toString
  jsc2-poly       polymorphic helpers (the `any` kernels) feeding typed uses and the reverse: a typed kernel given an `any` vector,
                  an `any` kernel given a typed one (push past its capacity), == and Debug.toString across the two
  jsc2-eq         `==` and `/=` of vectors of a type with its own `eq`, inside lists, tuples, Maybe and records
  jsc2-cmp        `compare`, `<`, `max` on vectors (C's vectorCmp: lexicographic, the shorter first), vectors inside lists and tuples,
                  List.sort of vectors, Vector.sort / sortBy at sized types and Word64 (through `compare`), at a type with `compare`
  jsc2-show       Debug.toString of nested vectors and of vectors inside records, tuples and custom types (Float32 and Word64
                  elements as C prints them)
  vfuzz-<seed>    the sized fuzz (sized/fuzz.py JS64 for Int64/Word64, MEMBERS for the rest) with every value stored in typed
                  vectors and read back (get, foldl, toList, map, sort): the model's lines, then Debug.toString of each vector
Programs keep Int below 2^53 (section 5 of docs/JS-FEATURES-DESIGN.md).
"""

from jsd1 import main_module


# element types: (name, imports, Int -> T as an Elm function body of `i`, T -> String, comparable or has compare)
ELEMS = [
    ("Int", [], "i * 7 - 20", "String.fromInt", True),
    ("Float", [], "toFloat i / 4 - 3", "String.fromFloat", True),
    ("Int64", ["import Int64 exposing (Int64)"], "i * 1000003 - 99", "String.fromInt", True),
    ("Float64", ["import Float64 exposing (Float64)"], "toFloat i / 3", "String.fromFloat", True),
    ("Float32", ["import Float32 exposing (Float32)"], "Float32.fromFloat (toFloat i / 3)", "Float32.toString", True),
    ("Int8", ["import Int8 exposing (Int8)"], "Int8.fromInt (i * 37)", "Int8.toString", True),
    ("Int16", ["import Int16 exposing (Int16)"], "Int16.fromInt (i * 9001)", "Int16.toString", True),
    ("Int32", ["import Int32 exposing (Int32)"], "Int32.fromInt (i * 300000007)", "Int32.toString", True),
    ("Word8", ["import Word8 exposing (Word8)"], "Word8.fromInt (i * 37)", "Word8.toString", True),
    ("Word16", ["import Word16 exposing (Word16)"], "Word16.fromInt (i * 9001)", "Word16.toString", True),
    ("Word32", ["import Word32 exposing (Word32)"], "Word32.fromInt (i * 300000007)", "Word32.toString", True),
    ("Word64", ["import Word64 exposing (Word64)"], "Word64.fromInt (i * 1000003 - 99)", "Word64.toString", True),
    ("Bool", [], "modBy 3 i == 0", "(\\b -> if b then \"T\" else \"F\")", False),
    ("Char", [], "Char.fromCode (65 + modBy 26 (i * 7))", "String.fromChar", True),
    ("String", [], "String.fromInt (i * 13)", "identity", True),
]


def elem_case(name, imports, mk, show, comparable):
    defs = """
mk : Int -> %(T)s
mk i =
    %(mk)s


sh : %(T)s -> String
sh =
    %(show)s


shv : Vector %(T)s -> String
shv v =
    String.join "," (List.map sh (Vector.toList v))


base : Vector %(T)s
base =
    Vector.fromList (List.map mk (List.range 1 6))


pushed : Vector %(T)s
pushed =
    List.foldl (\\i v -> Vector.push (mk i) v) (Vector.withCapacity 2) (List.range 1 40)


versions : List (Vector %(T)s)
versions =
    let
        v1 = Vector.set 2 (mk 100) base
        v2 = Vector.push (mk 101) v1
        v3 = Vector.swap 0 5 v2
        v4 = Vector.update 1 (\\x -> mk 7) v3
        v5 = Vector.append v4 v1
    in
    [ base, v1, v2, v3, v4, v5, Vector.set 0 (mk 102) v1, Vector.push (mk 103) base ]
""" % {"T": name, "mk": mk, "show": show}
    items = [
        "shv base", "shv pushed", "String.fromInt (Vector.length pushed)",
        "String.join \" | \" (List.map shv versions)",
        "shv (Vector.append pushed pushed)", "shv (Vector.append (Vector.slice 1 3 base) (Vector.slice -2 99 pushed))",
        "shv (Vector.slice 3 1 base) ++ \"/\" ++ shv (Vector.slice -100 2 base)",
        "Debug.toString (List.map (\\k -> Maybe.map sh (Vector.get k base)) [ 3, 6, -1 ])",
        "shv (Vector.map (\\x -> x) pushed)", "shv (Vector.initialize 5 (\\i -> mk (i * i)))", "shv (Vector.repeat 3 (mk 9))",
        "shv (Vector.indexedMap (\\i x -> mk (i + 2)) base)",
        "String.join \",\" (Vector.toList (Vector.map sh base))",
        "Debug.toString (Vector.map (\\x -> sh x) (Vector.fromList [ mk 1, mk 2 ]))",
        "Vector.foldl (\\x acc -> acc ++ sh x) \"\" base", "Vector.foldr (\\x acc -> acc ++ sh x) \"\" base",
        "Debug.toString (List.map (\\( i, x ) -> ( i, sh x )) (Vector.toIndexedList base))",
        "shv (Vector.filter (\\x -> String.length (sh x) > 2) pushed)",
        "Debug.toString (Vector.isEmpty Vector.empty, Vector.isEmpty base, Vector.length (Vector.singleton (mk 1)))",
        "Debug.toString base", "Debug.toString pushed", "Debug.toString (Vector.filter (\\x -> False) base)",
        "Debug.toString (base == Vector.fromList (Vector.toList base), base == pushed, Vector.push (mk 1) base /= base)",
        "Debug.toString (List.map (\\v -> v == base) versions)",
        "shv (Vector.sortWith (\\a b -> compare (sh b) (sh a)) pushed)",
    ]
    if comparable:
        items += ["shv (Vector.sort pushed)", "shv (Vector.sortBy (\\x -> x) (Vector.append base pushed))",
                  "shv (Vector.sortWith (\\a b -> compare b a) pushed)", "Debug.toString (Vector.sort (Vector.append pushed base))"]
    return main_module(["import Vector exposing (Vector)"] + imports, defs, items)


POLY = """
grow : a -> Int -> Vector a -> Vector a
grow x n v =
    if n <= 0 then
        v

    else
        grow x (n - 1) (Vector.push x v)


build : List a -> Vector a
build xs =
    Vector.fromList xs


swapEnds : Vector a -> Vector a
swapEnds v =
    Vector.swap 0 (Vector.length v - 1) v


total : Vector Word8 -> Int
total v =
    Vector.foldl (\\x acc -> acc + Word8.toInt x) 0 v


typed : Vector Word8
typed =
    Vector.fromList (List.map Word8.fromInt [ 1, 2, 3, 250 ])


plain : Vector Word8
plain =
    build (List.map Word8.fromInt [ 1, 2, 3, 250 ])


f32s : Vector Float32
f32s =
    grow (Float32.fromFloat 0.1) 5 (build [ Float32.fromFloat 1.5 ])


w64s : Vector Word64
w64s =
    grow (Word64.fromInt -1) 3 (Vector.fromList [ Word64.fromInt 7 ])
"""


def poly_case():
    items = [
        "Debug.toString (typed == plain, plain == typed, Vector.push (Word8.fromInt 9) plain == Vector.push (Word8.fromInt 9) typed)",
        "Debug.toString typed ++ Debug.toString plain",
        "Debug.toString (grow (Word8.fromInt 7) 10 typed)",
        "Debug.toString (Vector.push (Word8.fromInt 5) (grow (Word8.fromInt 7) 3 plain))",
        "Debug.toString (Vector.map (\\x -> Word8.add x x) plain, Vector.map (\\x -> Word8.add x x) (swapEnds typed))",
        "Debug.toString (Vector.sort (swapEnds plain), Vector.sort plain == Vector.sort typed)",
        "Debug.toString (total plain, total (swapEnds typed), [ Vector.get 3 plain, Vector.get 0 (swapEnds typed) ])",
        "Debug.toString (Vector.append typed plain, Vector.append plain typed, Vector.append (grow (Word8.fromInt 1) 2 Vector.empty) typed)",
        "Debug.toString (Vector.set 1 (Word8.fromInt 99) plain, Vector.filter (\\x -> Word8.toInt x > 2) plain)",
        "Debug.toString (Vector.slice 1 3 (grow (Word8.fromInt 4) 6 typed))",
        "Debug.toString (Vector.map identity f32s) ++ \" \" ++ Debug.toString (Vector.map identity (Vector.sort f32s))",
        "String.join \",\" (List.map Float32.toString (Vector.toList f32s))",
        "Debug.toString w64s ++ \" \" ++ Debug.toString (Vector.sort w64s)",
        "Debug.toString (Vector.foldl (\\x acc -> Word64.add x acc) (Word64.fromInt 0) w64s)",
        "Debug.toString (build [ 1.5, -0.0 ] == Vector.fromList [ 1.5, 0 ], build [ 0 / 0 ] == Vector.fromList [ 0 / 0 ])",
    ]
    return main_module(["import Vector exposing (Vector)", "import Word8 exposing (Word8)", "import Word64 exposing (Word64)",
                        "import Float32 exposing (Float32)"], POLY, items)


NAME = """
type Name
    = Name String
    where
        eq : Name -> Name -> Bool
        eq (Name a) (Name b) =
            String.toLower a == String.toLower b


name : String -> Name
name s =
    Name s


names : List String -> Vector Name
names xs =
    Vector.fromList (List.map name xs)
"""


def eq_case():
    items = [
        "Debug.toString (names [ \"a\", \"b\" ] == names [ \"A\", \"B\" ], names [ \"a\" ] == names [ \"A\", \"b\" ], names [ \"a\" ] /= names [ \"b\" ])",
        "Debug.toString ([ names [ \"x\" ] ] == [ names [ \"X\" ] ], ( names [ \"x\" ], 1 ) == ( names [ \"X\" ], 1 ))",
        "Debug.toString (Just (names [ \"q\" ]) == Just (names [ \"Q\" ]), { v = names [ \"r\" ] } == { v = names [ \"R\" ] })",
        "Debug.toString (Vector.fromList [ Just (name \"v\") ] == Vector.fromList [ Just (name \"V\") ])",
        "Debug.toString (Vector.fromList [ names [ \"a\" ], names [] ] == Vector.fromList [ names [ \"A\" ], names [] ])",
        "Debug.toString (Vector.push (name \"z\") (names [ \"a\" ]) == names [ \"A\", \"Z\" ])",
    ]
    return main_module(["import Vector exposing (Vector)"], NAME, items)


CMP = """
type Money
    = Money Int
    where
        compare : Money -> Money -> Order
        compare (Money a) (Money b) =
            Basics.compare b a


w8 : List Int -> Vector Word8
w8 xs =
    Vector.fromList (List.map Word8.fromInt xs)


vs : List (Vector Int)
vs =
    [ Vector.fromList [ 1, 2 ], Vector.fromList [], Vector.fromList [ 1 ], Vector.fromList [ 1, 2, 0 ], Vector.fromList [ 1, 2 ], Vector.fromList [ 0, 9, 9 ] ]
"""


def cmp_case():
    items = [
        "Debug.toString (List.map (\\a -> List.map (\\b -> compare a b) vs) vs)",
        "Debug.toString (Vector.fromList [ 1, 2 ] < Vector.fromList [ 1, 3 ], Vector.fromList [ 2 ] >= Vector.fromList [ 1, 9 ], max (Vector.fromList [ 1 ]) (Vector.fromList [ 0, 5 ]))",
        "Debug.toString (List.sort vs)",
        "Debug.toString (compare (w8 [ 1, 255 ]) (w8 [ 1, 2 ]), w8 [ 3 ] < w8 [ 3, 0 ], compare ( w8 [ 1 ], 2 ) ( w8 [ 1 ], 1 ))",
        "Debug.toString (List.sort [ [ w8 [ 2 ] ], [ w8 [ 1, 9 ] ], [] ])",
        "Debug.toString (Vector.sort (w8 [ 5, 255, 0, 7 ]), Vector.sortBy (\\x -> Word8.complement x) (w8 [ 5, 255, 0, 7 ]))",
        "Debug.toString (Vector.sort (Vector.fromList (List.map Word64.fromInt [ 5, -1, 0, 7 ])))",
        "Debug.toString (Vector.sort (Vector.fromList (List.map Int8.fromInt [ 5, -1, 127, -128 ])))",
        "Debug.toString (Vector.sort (Vector.fromList (List.map Float32.fromFloat [ 0.5, -2, 0.1 ])))",
        "Debug.toString (Vector.sort (Vector.fromList [ Money 1, Money 3, Money 2 ]), Vector.sortBy (\\m -> m) (Vector.fromList [ Money 4, Money 9 ]))",
        "Debug.toString (compare (Vector.fromList [ Money 1 ]) (Vector.fromList [ Money 2 ]), Vector.fromList [ Money 5 ] < Vector.fromList [ Money 4 ])",
        "Debug.toString (Vector.sort (Vector.fromList [ 0 / 0, 1, -0.0, 0, -1 ]))",
    ]
    return main_module(["import Vector exposing (Vector)", "import Word8 exposing (Word8)", "import Word64 exposing (Word64)",
                        "import Int8 exposing (Int8)", "import Float32 exposing (Float32)"], CMP, items)


SHOW = """
type Box
    = Box (Vector Float32) { w : Vector Word64, i : Vector Int16 }
    | Empty
"""


def show_case():
    items = [
        "Debug.toString (Vector.fromList [ Vector.fromList [ Float32.fromFloat 0.1 ], Vector.empty ])",
        "Debug.toString (Box (Vector.fromList [ Float32.fromFloat 1.0e-7, Float32.fromFloat 3.4e38 ]) { w = Vector.fromList [ Word64.fromInt -1 ], i = Vector.fromList [ Int16.fromInt -5 ] })",
        "Debug.toString ( Vector.fromList [ Float32.fromFloat (0 / 0), Float32.fromFloat (1 / 0), Float32.fromFloat (-1 / 0), Float32.fromFloat -0.0 ], [ Empty ] )",
        "Debug.toString (Vector.map (\\x -> Float32.fromFloat (toFloat x / 7)) (Vector.fromList (List.range -3 3)))",
        "Debug.toString (Vector.fromList [ Just (Vector.fromList [ Word64.fromInt 1 ]), Nothing ])",
        "Debug.toString (Vector.fromList [ 'a', 'b' ], Vector.fromList [ True ], Vector.fromList [ \"s\" ]) ++ Debug.toString (Vector.fromList [ -1.5, 1.0e21, 1.0e-7 ])",
    ]
    return main_module(["import Vector exposing (Vector)", "import Word64 exposing (Word64)", "import Int16 exposing (Int16)",
                        "import Float32 exposing (Float32)"], SHOW, items)


# KNOWN (invariant 6 of the note): a Vector Float32 built by polymorphic code is of kind `any`, and its elements print as doubles,
# as a scalar Float32 does (known-debug-float32); a typed use (`Vector.map identity`, a sort) gives kind f32, which prints as C
def known_any_float32():
    return main_module(["import Vector exposing (Vector)", "import Float32 exposing (Float32)"], POLY_F32,
                       ["Debug.toString (build [ Float32.fromFloat 0.1 ])", "Debug.toString (Vector.map identity (build [ Float32.fromFloat 0.1 ]))"])


POLY_F32 = """
build : List a -> Vector a
build xs =
    Vector.fromList xs
"""


KNOWN = {"known-jsc2-any-float32": "Debug.toString of a Vector Float32 built by polymorphic code (kind `any`) prints the doubles on "
                                    "JavaScript, as a scalar Float32 does (JS-VECTOR-DESIGN.md invariant 6); a typed one prints as C"}


def cases():
    out = [("jsc2-elem-" + e[0], (lambda e=e: elem_case(*e))) for e in ELEMS]
    out += [("known-jsc2-any-float32", known_any_float32)]
    out += [("jsc2-poly", poly_case), ("jsc2-eq", eq_case), ("jsc2-cmp", cmp_case), ("jsc2-show", show_case)]
    return [(n, (lambda mk=mk: (mk(), None))) for n, mk in out]
