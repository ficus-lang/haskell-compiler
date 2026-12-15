module Main exposing (main)
import Html exposing (text)

-- everything at one type, only monomorphic helper
f : Int -> Float
f n =
    let
        ( w, h ) = ( 3, 4 )
        ( half, _ ) = ( \x -> x / 2, n )
        ( sq, _ ) = ( \x -> x * x, n )
        area : Float
        area = sq (toFloat n)
        perim x = half x + sq x
    in
    area + perim 1.5 + w / h
main = let _ = Debug.log "i6" (f 3) in text "done"
