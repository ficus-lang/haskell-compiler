module Main exposing (main)
import Html exposing (text)

f : Int -> List ( Int, Float )
f n =
    let
        ( get, set ) = ( .x, \v r -> { r | x = v } )
        bump r = set (get r + 1) r
        r1 = bump { x = n, y = "q" }
        r2 = bump { x = 1.5, w = 'c' }
    in
    [ ( r1.x, r2.x ) ]
main = let _ = Debug.log "i5" (f 3) in text "done"
