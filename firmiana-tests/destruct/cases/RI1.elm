module Main exposing (main)
import Html exposing (text)

-- two pattern names whose uses fix different parts of one variable
f : Int -> ( Float, Float )
f n =
    let
        ( add, zero ) = ( \a b -> a + b, 0 )
        total = List.foldl add zero
    in
    ( total [ 1.5, 2 ], zero / 2 )
main = let _ = Debug.log "i1" (f 3) in text "done"
