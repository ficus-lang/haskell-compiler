module Main exposing (main)

import Dict
import Html exposing (text)


zeta =
    Debug.log "zeta" (String.length "z")


ab =
    Debug.log "ab" (String.length "ab")


a =
    Debug.log "a" (String.length "a")


aB =
    Debug.log "aB" (String.length "aB")


inFunction x =
    let
        local y =
            y + deep
    in
    List.map (\v -> local v + inLambda) [ x ]


deep =
    Debug.log "deep" (String.length "deep" + zeta)


inLambda =
    Debug.log "inLambda" [ 1 ] |> List.length


poly =
    Debug.log "poly" ( [], inPoly )


inPoly =
    Debug.log "inPoly" 4


table =
    Dict.fromList [ ( 1, ab ), ( 2, aB ) ]


main =
    let
        _ =
            Debug.log "main" ( table, inFunction a, ( 1 :: Tuple.first poly, "s" :: Tuple.first poly, Tuple.second poly + 0.5 ) )
    in
    text "done"
