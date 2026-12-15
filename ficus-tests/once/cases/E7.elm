module Main exposing (main)

import Dict
import Html exposing (text)
import Json.Decode as D

e7 : Int -> Bool
e7 n =
    let
        ( p, _ ) =
            ( ( \x -> x + n, [] ), n )

        a : ( Int -> Int, List Int )
        a =
            p

        b : ( Int -> Int, List String )
        b =
            p
    in
    Tuple.first a == Tuple.first b

main =
    let
        _ =
            Debug.log "r0" (e7 3)

    in
    text "done"
