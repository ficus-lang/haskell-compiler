module Rows exposing (main)

-- COMPAT-FIX2 4: rows keyed by the exact types of their fields; the order of the fields (length, name) against (name) of a closed record


same : { r | zz : Int, a : String } -> { r | zz : Int, a : String } -> Bool
same x y =
    x == y


has : { r | mmm : List Int } -> List { r | mmm : List Int } -> Bool
has x ys =
    List.member x ys


type Box r
    = Box { r | b : Int } (List { r | b : Int })


eqBox : Box r -> Box r -> Bool
eqBox x y =
    x == y


bump : { r | zz : Int, a : String } -> { r | zz : Int, a : String }
bump x =
    { x | zz = x.zz + 1, a = x.a ++ "!" }


show : { r | zz : Int, a : String } -> String
show r =
    r.a ++ String.fromInt r.zz


r1 s n =
    { zz = n, a = s, bbbb = 1.5, c = [ n ], yy = ( n, s ), aaaaa = 'x', eee = n, ab = s }


r2 s n =
    { mmm = [ n ], b = n, aa = s, c = Just s }


log x =
    Debug.log "r" x


main : Program () () ()
main =
    let
        _ =
            log [ same (r1 "a" 1) (r1 "a" 1), same (r1 "a" 1) (r1 "b" 1), same (r1 "a" 2) (r1 "a" 1), same (bump (r1 "a" 1)) (r1 "a!" 2) ]

        _ =
            log [ has (r2 "x" 1) [ r2 "y" 1, r2 "x" 1 ], has (r2 "x" 1) [ r2 "y" 1, r2 "x" 2 ] ]

        _ =
            log [ eqBox (Box (r2 "x" 1) [ r2 "x" 1 ]) (Box (r2 "x" 1) [ r2 "x" 1 ]), eqBox (Box (r2 "x" 1) [ r2 "x" 1 ]) (Box (r2 "x" 1) [ r2 "z" 1 ]) ]

        _ =
            log (bump (r1 "q" 41))

        _ =
            log (show (bump (r1 "q" 41)))

        _ =
            log (let x = bump (r1 "q" 41) in ( x.eee, x.ab, ( x.bbbb, x.aaaaa ) ))
    in
    Platform.worker { init = \_ -> ( (), Cmd.none ), update = \_ m -> ( m, Cmd.none ), subscriptions = \_ -> Sub.none }
