module Main exposing (main)

import Dict
import Html exposing (text)


-- the enclosing function is polymorphic too: the types of the names mix its variables with their own


wrap : a -> b -> ( List a, List b, ( a, Int ) )
wrap x y =
    let
        ( one, pair, xs ) =
            ( \v -> [ v ], \v k -> ( v, k ), [ x ] )

        both v =
            one (pair v 1)
    in
    ( xs ++ one x, one y, List.foldl (\p _ -> p) ( x, 0 ) (both x) )


build : comparable -> List comparable -> ( List ( comparable, Int ), Int )
build k ks =
    let
        ( empty, ins ) =
            ( Dict.empty, \i d -> Dict.insert i 1 d )

        all =
            List.foldl ins empty (k :: ks)

        other =
            ins "z" (ins "a" empty)
    in
    ( Dict.toList all, Dict.size other )


scale : number -> List number -> ( List number, number )
scale k xs =
    let
        ( mul, { zero, add } ) =
            ( \a b -> a * b, { zero = 0, add = \a b -> a + b } )

        total ys =
            List.foldl add zero ys
    in
    ( List.map (mul k) xs, total xs + total [ k ] )


main =
    let
        _ =
            Debug.log "wrap" ( wrap 1 "a", wrap { p = 1.5, q = "s" } 'c', wrap ( 1, 2.5 ) [ 3.5 ] )

        _ =
            Debug.log "build" ( build 3 [ 1, 2 ], build "q" [ "b" ], build ( 1.5, "x" ) [ ( 0.5, "y" ) ] )

        _ =
            Debug.log "scale" (scale 2 [ 1, 2 ])
    in
    text "done"
