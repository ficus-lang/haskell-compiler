module Main exposing (main)

-- a lambda with a record pattern that no use reaches (in a group of another name's type, or at all): its row is empty

import Html exposing (text)


plain : Int -> List String
plain n =
    let
        ( getV, ident ) =
            ( \{ v } -> v + 2, \x -> x )

        ( unused, k ) =
            ( \{ v, w } -> ( w, v * 2 ), n )

        g a =
            ( getV { v = a, w = 'w' }, ident [ a ] )
    in
    [ Debug.toString (g 1.5), Debug.toString (g n), Debug.toString (ident "s"), Debug.toString (ident k), Debug.toString (getV { v = 3, u = "u", a0 = () }) ]


main =
    let
        _ =
            List.map (Debug.log "out") (plain 4)
    in
    text "done"
