module Main exposing (main)
import Html exposing (text)

f : Int -> ( List Int, List Float )
f n =
    let
        ( xs, ys ) = let zs = [ 1, 2, 3 ] in ( zs, List.map (\z -> z + 1) zs )
        use1 = List.map (\x -> x + n) xs
    in
    ( use1, List.map2 (\a b -> a * 0.5 + b) xs ys )
main = let _ = Debug.log "a7" (f 3) in text "done"
