module Main exposing (main)
import Html exposing (text)

-- a top level polymorphic function with a destructuring let; and constrained type variables
f : (number -> number) -> number -> number -> ( number, number )
f g a b =
    let
        ( x, y ) = ( a, g b )
        ( p, q ) = ( \z -> z + x, \z -> z - y )
        r z = p (q z)
    in
    ( r a, p b )
pairUp : a -> ( a -> a, List a )
pairUp a =
    let
        ( k, l ) = ( \_ -> a, \b -> [ b, a ] )
        m z = l (k z)
    in
    ( k, m a )
main = let
        _ = Debug.log "k1" ( f negate 1 2, f (\x -> x / 2) 1.5 2.5, Tuple.second (pairUp 1.5) )
        _ = Debug.log "k2" ( Tuple.second (pairUp { a = 1, b = "x" }), Tuple.second (pairUp "s"), Tuple.second (pairUp ( 1, 2.5 )) )
       in text "done"
