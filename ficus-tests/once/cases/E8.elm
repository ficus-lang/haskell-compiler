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

e8 : Int -> Bool
e8 k =
    let
        p =
            ( [], [ toFloat k / toFloat k ] )

        a : ( List Int, List Float )
        a =
            p

        b : ( List String, List Float )
        b =
            p
    in
    Tuple.second a == Tuple.second b


main =
    let
        _ =
            Debug.log "r0" ( e8 0, "nan" )

    in
    text "done"
