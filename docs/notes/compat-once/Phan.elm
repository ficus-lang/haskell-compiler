module Main exposing (main)

import Html exposing (text)


type Tag a
    = Tag Int


tagI : Tag Int -> Int
tagI (Tag n) =
    n


tagS : Tag String -> Int
tagS (Tag n) =
    n


tagR : Tag Float -> Int
tagR (Tag n) =
    n


main =
    let
        t =
            Debug.log "tag" (Tag 1)

        e =
            Debug.log "empty" []

        r =
            Debug.log "emptyRefs" []

        _ =
            Debug.log "tags" ( tagI t, tagS t, tagR t )

        _ =
            Debug.log "e" ( 1 :: e, "s" :: e )

        _ =
            Debug.log "r" ( [ 1 ] :: r, "s" :: r )
    in
    text "done"
