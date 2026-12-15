module Main exposing (main)
import Html exposing (text)

f : Int -> ( Int, Float, String )
f n =
    let
        { h, s } =
            { h = List.foldl (\x acc -> let go i a = if i <= 0 then a else go (i - 1) (a + x) in go n acc) 1
            , s = \a -> let dup b = ( b, a ) in Tuple.first (dup a) }
    in
    ( h [ 1, 2 ], h [ 1.5, 2 ], s "q" ++ Debug.toString (s n, s 1.5) )
main = let _ = Debug.log "d3" (f 3) in text "done"
