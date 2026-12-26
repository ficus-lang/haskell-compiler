module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float, List Int )
f n =
    let
        ( h, z ) =
            case ( 3, [] ) of
                ( c, e ) ->
                    let
                        k i y =
                            if i <= 0 then
                                y - c
                            else
                                k (i - 1) (y + c)
                    in
                    ( k n, e )
    in
    ( h n, h 2.5, n :: z )
main = let _ = Debug.log "d1" (f 3) in text "done"
