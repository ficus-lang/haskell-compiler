module Main exposing (main)

import Html exposing (text)


twice f x =
    f (f x)


pair tag a b =
    Debug.log tag ( a, b )


main =
    let
        n =
            String.length "ab"

        { go, keep } =
            { go = \x -> Debug.log "go" x, keep = Debug.log "keep" [] }

        part =
            Debug.log "part" (pair "called")

        _ =
            Debug.log "r1" ( go 1, 1 :: keep, part 1 "a" )

        _ =
            Debug.log "r2" ( go "s", "s" :: keep, part "a" (twice ((+) n) 1) )
    in
    text "done"
