module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float, List Bool )
f n =
    let
        { h, s } =
            (\c ->
                let
                    tests =
                        List.map (\i z -> i > 0 && z == () && c > 2) [ n, 0 ]
                    big i =
                        if i <= 0 then List.all (\t -> t ()) (List.take 1 tests) else big (i - 1)
                in
                { h = \y -> if big n then y + c else y - c, s = List.map (\t -> t ()) tests }
            )
                3
    in
    ( h n, h 2.5, s )
main = let _ = Debug.log "e2" (f 3) in text "done"
