module Main exposing (main)
import Html exposing (text)

f : Int -> ( String, Float, String )
f n =
    let
        ( h, sh ) =
            case \x -> x - 3 of
                m ->
                    let
                        twice x =
                            m (m x)
                        show i =
                            if i <= 0 then "end" else show (i - 1)
                    in
                    ( twice, show n )
        g x = h x
        r = { v = h }
    in
    ( Debug.toString (h n, r.v 1), g 2.5 + r.v 2.5, sh )
main = let _ = Debug.log "e3" (f 3) in text "done"
