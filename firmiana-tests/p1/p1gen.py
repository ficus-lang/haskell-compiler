#!/usr/bin/env python3
"""p1gen.py -- writes cases/<id>/Main.elm for the P1 cases (plain Elm: each is its own twin).  python3 firmiana-tests/p1/p1gen.py"""
import os
import sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))     # fix/elm-strict: fmnsource
import fmnsource  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))

TAIL = '''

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
'''

CASES = {
# == and /= : extra fields of several kinds (Int, String, a list, a nested record, a custom type)
"p1-eq": '''
type T r
    = T { r | x : Int }
    | E


type C
    = Red
    | Blue String


a =
    T { x = 1, s = "ab", l = [ 1, 2 ], n = { p = 1.5 }, c = Blue "q" }


lines : List String
lines =
    [ Debug.toString ( a == T { x = 1, s = "ab", l = [ 1, 2 ], n = { p = 1.5 }, c = Blue "q" }, a /= a )
    , Debug.toString ( a == T { x = 1, s = "ab", l = [ 1, 2 ], n = { p = 1.5 }, c = Blue "z" }, a == E )
    , Debug.toString ( a == T { x = 1, s = "ab", l = [ 1 ], n = { p = 1.5 }, c = Blue "q" } )
    , Debug.toString ( a == T { x = 1, s = "ab", l = [ 1, 2 ], n = { p = 2.5 }, c = Blue "q" } )
    , Debug.toString ( a == T { x = 1, s = String.fromInt 7, l = [ 1, 2 ], n = { p = 1.5 }, c = Red } )
    , Debug.toString ( T { x = 1 } == T { x = 1 }, T { x = 1 } == T { x = 2 } )
    ]
''',
# Debug.toString: the extra fields in Elm's order (sorted), nested records, strings
"p1-show": '''
type T r
    = T { r | x : Int }


type W a r
    = W a { r | m : a }


lines : List String
lines =
    [ Debug.toString (T { x = 1, zeta = "z", alpha = 'c', mid = ( 1, "t" ) })
    , Debug.toString (T { x = -3 })
    , Debug.toString [ T { x = 1, y = { q = [ "a" ] } } ]
    , Debug.toString (W "a" { m = "b", k = 2 })
    , Debug.toString (W 1.5 { m = 2.5, b = True, z = Nothing })
    ]
''',
# pattern matching: on the record, on its extra fields, and field destructuring
"p1-match": '''
type T r
    = T { r | x : Int }
    | U Int


sumT : T { y : Int, s : String } -> String
sumT t =
    case t of
        T r ->
            String.fromInt (r.x + r.y) ++ r.s

        U n ->
            String.fromInt n


destr : T { y : Int } -> Int
destr t =
    case t of
        T { x, y } ->
            x * 10 + y

        U _ ->
            0


getX : T { w : String } -> Int
getX t =
    case t of
        T r ->
            r.x

        U n ->
            n


lines : List String
lines =
    [ sumT (T { x = 1, y = 2, s = "!" })
    , sumT (U 9)
    , String.fromInt (destr (T { x = 4, y = 5 }))
    , String.fromInt (getX (T { x = 7, w = "w" }) + getX (U 1))
    ]
''',
# update syntax on the record held in T, then == and toString of the result
"p1-update": '''
type T r
    = T { r | x : Int }


bump : T { name : String } -> T { name : String }
bump (T r) =
    T { r | x = r.x + 1 }


bumpF : T { f : Float } -> T { f : Float }
bumpF (T r) =
    T { r | x = r.x + 1, f = r.f * 2 }


rename : T { name : String } -> T { name : String }
rename (T r) =
    T { r | name = r.name ++ "!" }


a =
    T { x = 1, name = "a" }


lines : List String
lines =
    [ Debug.toString (bump a)
    , Debug.toString (rename (bump a))
    , Debug.toString ( bump a == T { x = 2, name = "a" }, rename a == a )
    , Debug.toString (bumpF (bumpF (T { x = 0, f = 1.5 })))
    ]
''',
# two different rows at the same T in one program, through polymorphic functions
"p1-two-rows": '''
type T r
    = T { r | x : Int }


showT : T r -> String
showT t =
    Debug.toString t


same : T r -> T r -> Bool
same a b =
    a == b


lines : List String
lines =
    [ showT (T { x = 1, y = 2 })
    , showT (T { x = 1, name = "n" })
    , showT (T { x = 1 })
    , Debug.toString ( same (T { x = 1, y = 2 }) (T { x = 1, y = 3 }), same (T { x = 1, name = "n" }) (T { x = 1, name = "n" }) )
    , Debug.toString ( same (T { x = 1, name = "n" }) (T { x = 1, name = "m" }), same (T { x = 1 }) (T { x = 1 }) )
    ]
''',
# the record inside List and Maybe within the custom type, and T inside List / Maybe
"p1-containers": '''
type U r
    = U (List { r | x : Int }) (Maybe { r | x : Int })


type T r
    = T { r | x : Int }


u1 =
    U [ { x = 1, s = "a" }, { x = 2, s = "b" } ] (Just { x = 3, s = "c" })


lines : List String
lines =
    [ Debug.toString u1
    , Debug.toString ( u1 == U [ { x = 1, s = "a" }, { x = 2, s = "b" } ] (Just { x = 3, s = "c" }), u1 == U [ { x = 1, s = "a" }, { x = 2, s = "B" } ] (Just { x = 3, s = "c" }) )
    , Debug.toString ( u1 == U [ { x = 1, s = "a" }, { x = 2, s = "b" } ] Nothing, U [] Nothing == U [ { x = 1 } ] Nothing )
    , Debug.toString [ Just (T { x = 1, y = "q" }), Nothing ]
    , Debug.toString ( [ T { x = 1, y = "q" } ] == [ T { x = 1, y = "r" } ], Just (T { x = 1, y = 2 }) == Just (T { x = 1, y = 2 }) )
    , Debug.toString (List.map (\\(T r) -> T { r | x = r.x * 2 }) [ T { x = 1, y = "a" }, T { x = 2, y = "b" } ])
    ]
''',
# nested: T inside the row of T, a recursive type with a row, and a row that holds another row type
"p1-nested": '''
type T r
    = T { r | x : Int }


type N r
    = N { r | v : Int } (Maybe (N r))


inner =
    T { x = 2, z = "a" }


lines : List String
lines =
    [ Debug.toString (T { x = 1, inner = inner })
    , Debug.toString ( T { x = 1, inner = inner } == T { x = 1, inner = T { x = 2, z = "b" } }, T { x = 1, inner = inner } == T { x = 1, inner = inner } )
    , Debug.toString (N { v = 1, s = "a" } (Just (N { v = 2, s = "b" } Nothing)))
    , Debug.toString ( N { v = 1, s = "a" } (Just (N { v = 2, s = "b" } Nothing)) == N { v = 1, s = "a" } (Just (N { v = 2, s = "c" } Nothing)) )
    , Debug.toString (T { x = 0, t = T { x = 1, t = T { x = 2 } } })
    ]
''',
# pre-existing limit (not P1): field access and update on a row-polymorphic record are refused ("slice 5"), before and after
# (RP5) field access and update on a row-polymorphic record inside a custom type: runs since row polymorphism slice 5
"p1-poly-row-limit": '''
type T r
    = T { r | x : Int }


getX : T r -> Int
getX (T r) =
    r.x


bump : T r -> T r
bump (T r) =
    T { r | x = r.x + 1 }


lines : List String
lines =
    [ String.fromInt (getX (T { x = 7, w = "w" }) + getX (T { x = 8 }))
    , Debug.toString (bump (T { x = 0, f = 1.5 }))
    ]
''',

# (RP5) row polymorphism slice 5: field access on an extensible record at several layouts (direct rows, a custom type's row,
# the `.x` accessor, a polymorphic function calling another, a let-polymorphic helper, recursion over a list)
"rp5-access": '''
type T r
    = T { r | x : Int }


getX : { r | x : Int } -> Int
getX r =
    r.x


nameOf : { r | name : String, x : Int } -> String
nameOf r =
    r.name ++ ":" ++ String.fromInt (getX r)


fromT : T r -> Int
fromT (T r) =
    getX r * 10


sumX : List { r | x : Int } -> Int
sumX rs =
    case rs of
        [] ->
            0

        r :: rest ->
            r.x + sumX rest


twoLayouts : Int -> String
twoLayouts n =
    let
        pick rec =
            rec.x + n
    in
    String.fromInt (pick { x = 1, aa = "a" } + pick { x = 2, zzzzzz = 2.5, b = [ 1 ] })


lines : List String
lines =
    [ String.fromInt (getX { x = 3 } + getX { x = 4, a = "a" } + getX { longname = 1.5, x = 5, b = True })
    , nameOf { name = "n", x = 6, extra = [ "e" ] }
    , nameOf { x = 7, name = "m", zz = { q = 1 } }
    , String.fromInt (fromT (T { x = 8, s = "s" }) + fromT (T { x = 9 }))
    , String.fromInt (sumX [ { x = 1, f = 0.5 }, { x = 2, f = 1.5 } ] + sumX [ { x = 10 } ])
    , Debug.toString (List.map .x [ { x = 1, label = "a" }, { x = 2, label = "bb" } ])
    , twoLayouts 100
    ]
''',
# (RP5) record update on an extensible record: one and several fields, a string field, inside a custom type, in a fold,
# the result shown at the caller's closed type
"rp5-update": '''
type T r
    = T { r | x : Int }


bump : { r | x : Int } -> { r | x : Int }
bump r =
    { r | x = r.x + 1 }


move : { r | x : Int, y : Int, tag : String } -> { r | x : Int, y : Int, tag : String }
move r =
    { r | y = r.y * 2, tag = r.tag ++ "!", x = r.x - 1 }


bumpT : T r -> T r
bumpT (T r) =
    T { r | x = r.x + 100 }


bumpN : Int -> { r | x : Int } -> { r | x : Int }
bumpN n r =
    List.foldl (\\_ acc -> bump acc) r (List.range 1 n)


lines : List String
lines =
    [ Debug.toString (bump { x = 1, name = "a" })
    , Debug.toString (bump (bump { x = 1, list = [ 1, 2 ], f = 2.5 }))
    , Debug.toString (move { x = 1, y = 2, tag = "t", other = Just "o" })
    , Debug.toString (bumpT (T { x = 0, w = "w" }))
    , Debug.toString (bumpN 5 { x = 0, z = { inner = "i" } })
    , Debug.toString (bumpN 3 { x = 0 })
    ]
''',
# (RP5) nested extensible records: a row in the row's field, access, update and pattern through both levels, and a type
# alias with a row
"rp5-nested": '''
type alias Named r =
    { r | name : String }


type T r s
    = T { r | inner : { s | y : Int } }


innerY : { r | inner : { s | y : Int } } -> Int
innerY r =
    r.inner.y


bumpY : { s | y : Int } -> { s | y : Int }
bumpY s =
    { s | y = s.y + 1 }


bumpInner : { r | inner : { s | y : Int } } -> { r | inner : { s | y : Int } }
bumpInner r =
    { r | inner = bumpY r.inner }


patInner : { r | inner : { s | y : Int, label : String } } -> String
patInner { inner } =
    inner.label ++ String.fromInt inner.y


greet : Named r -> String
greet n =
    "hi " ++ n.name


rename : Named r -> Named r
rename n =
    { n | name = String.toUpper n.name }


fromT : T r s -> Int
fromT (T r) =
    r.inner.y + innerY r


lines : List String
lines =
    [ String.fromInt (innerY { inner = { y = 1 } } + innerY { a = "a", inner = { y = 2, z = 0.5 } })
    , Debug.toString (bumpInner { inner = { y = 1, q = "q" }, other = [ 1 ] })
    , patInner { inner = { y = 3, label = "L", more = True }, n = 1 }
    , greet { name = "x", age = 3 } ++ greet { name = "y" }
    , Debug.toString (rename { name = "abc", id = 7 })
    , String.fromInt (fromT (T { inner = { y = 4, w = "w" }, k = 1 }))
    ]
''',
# (RP5) record patterns on an extensible record: function heads (unannotated, as elm-ui's renderBox), a let-bound annotated
# helper (as elm-markdown's isAngleBracketOpen), case, lambda, inside a tuple and a constructor, names out of Name order,
# string and list fields, and a closure over the pattern's variables (as elm-visualization's Axis.element)
"rp5-pattern": '''
type Meaning
    = Open
    | Close


type T r
    = T { r | x : Int, label : String }


renderBox { top, right, bottom, left } =
    String.fromInt top ++ "px " ++ String.fromInt right ++ "px " ++ String.fromInt bottom ++ "px " ++ String.fromInt left ++ "px"


countOpen : List { b | meaning : Meaning, name : String } -> Int
countOpen items =
    let
        isOpen : { a | meaning : Meaning } -> Bool
        isOpen { meaning } =
            case meaning of
                Open ->
                    True

                Close ->
                    False
    in
    List.length (List.filter isOpen items)


zetaFirst : { r | zeta : String, a : List Int } -> String
zetaFirst { zeta, a } =
    zeta ++ Debug.toString a


viaCase : { r | x : Int, y : Int } -> Int
viaCase r =
    case r of
        { x, y } ->
            x * y


inTuple : ( { r | x : Int }, Int ) -> Int
inTuple ( { x }, n ) =
    x + n


fromT : T r -> String
fromT (T { x, label }) =
    label ++ String.fromInt x


element { x, label } k =
    \\m -> label ++ String.fromInt (x + k + m)


lines : List String
lines =
    [ renderBox { top = 1, right = 2, bottom = 3, left = 4 }
    , renderBox { top = 5, right = 6, bottom = 7, left = 8, extra = "e" }
    , String.fromInt (countOpen [ { meaning = Open, name = "a" }, { meaning = Close, name = "b" }, { meaning = Open, name = "c" } ])
    , zetaFirst { zeta = "z", a = [ 1, 2 ], mid = 0.5 }
    , String.fromInt (viaCase { x = 6, y = 7, s = "s" } + viaCase { x = 1, y = 1 })
    , String.fromInt (inTuple ( { x = 1, w = [ "w" ] }, 2 ))
    , fromT (T { x = 3, label = "t", more = 1.5 }) ++ fromT (T { x = 4, label = "u" })
    , String.join "," (List.map (\\{ x } -> String.fromInt x) [ { x = 1, q = "a" }, { x = 2, q = "b" } ])
    , (element { x = 1, label = "e", y = 9 } 10) 100
    ]
''',
}


# M2 lifted (P1): derive over an extensible-record field. Firmiana programs (a `where` block) with a plain Elm twin that
# compares the same fields as tuples, in Elm's Name order of the fields (shorter names first): the derived order.
TWINNED = {
"p1-derive-compare": ('''
type T r
    = T { r | x : Int }
    where
        derive compare, hash


lines : List String
lines =
    [ Debug.toString ( T { x = 1, y = 2 } < T { x = 1, y = 3 }, compare (T { x = 2, a = 9 }) (T { x = 1, a = 10 }) )
    , Debug.toString (List.sort [ T { x = 2, a = 1 }, T { x = 1, a = 2 }, T { x = 0, a = 2 } ])
    ]
''', '''
type T r
    = T { r | x : Int }


lines : List String
lines =
    [ Debug.toString ( ( 1, 2 ) < ( 1, 3 ), compare ( 9, 2 ) ( 10, 1 ) )
    , Debug.toString (List.map (\\( a, x ) -> T { x = x, a = a }) (List.sort [ ( 1, 2 ), ( 2, 1 ), ( 2, 0 ) ]))
    ]
'''),
"p1-derive-string": ('''
type T r
    = T { r | name : String }
    where
        derive compare, hash


lines : List String
lines =
    [ Debug.toString ( compare (T { name = "a", age = 5 }) (T { name = "a", age = 7 }), T.hash (T { name = "a", age = 5 }) == T.hash (T { name = "a", age = 7 }) ) ]
''', '''
lines : List String
lines =
    [ Debug.toString ( compare ( 5, "a" ) ( 7, "a" ), ( 5, "a" ) == ( 7, "a" ) ) ]
'''),
"p1-derive-string-rev": ('''
type T r
    = T { r | age : Int }
    where
        derive compare, hash


lines : List String
lines =
    [ Debug.toString ( compare (T { age = 5, name = "zz" }) (T { age = 5, name = "a" }), T.hash (T { age = 5, name = "zz" }) == T.hash (T { age = 5, name = "a" }) ) ]
''', '''
lines : List String
lines =
    [ Debug.toString ( compare ( 5, "zz" ) ( 5, "a" ), ( 5, "zz" ) == ( 5, "a" ) ) ]
'''),
}


# still refused: a function in the row has no compare / hash (expected.err: texts the compiler output must contain)
REJECTS = {
"p1-derive-fn-reject": ('''
type T r
    = T { r | x : Int }
    where
        derive compare, hash


lines : List String
lines =
    [ Debug.toString (T { x = 1, f = \\n -> n } < T { x = 1, f = \\n -> n + 1 }) ]
''', ["TYPE MISMATCH", "I cannot do a comparison with this value"]),
"p1-derive-hash-fn-reject": ('''
type T r
    = T { r | x : Int }
    where
        derive hash


lines : List String
lines =
    [ Debug.toString (T.hash (T { x = 1, f = \\n -> n }) == T.hash (T { x = 1, f = \\n -> n + 1 })) ]
''', ["NO ATTACHED FUNCTION", "to have an attached `hash` function"]),
}


def write(d, body):
    os.makedirs(d, exist_ok=True)
    text = "module Main exposing (main)\n\n" + body.strip("\n") + "\n" + TAIL
    open(os.path.join(d, fmnsource.file_name("Main.elm", text)), "w").write(text)


def main():
    for cid, body in CASES.items():
        write(os.path.join(HERE, "cases", cid), body)
    for cid, (body, twin) in TWINNED.items():
        write(os.path.join(HERE, "cases", cid), body)
        write(os.path.join(HERE, "cases", cid, "twin"), twin)
    for cid, (body, texts) in REJECTS.items():
        write(os.path.join(HERE, "cases", cid), body)
        open(os.path.join(HERE, "cases", cid, "expected.err"), "w").write("\n".join(texts) + "\n")


if __name__ == "__main__":
    main()
