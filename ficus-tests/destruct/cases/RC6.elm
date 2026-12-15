module Main exposing (main)
import Html exposing (text)

-- the same without destructuring: the polymorphic value path
type Box a = Box a Int
f : Int -> ( ( Int, Float ), Int, ( Int, Float ) )
f n =
    let
        w = Box 3 1
        v = case w of Box x _ -> x
        get = .a
        h = get
        p = \x -> x - 3
        q = p
        g x = p x
    in
    ( ( v + n, v + 0.5 ), h { a = n, b = 1.5 } , ( q n, g 2.5 ) )
main = let _ = Debug.log "c6" (f 3) in text "done"
