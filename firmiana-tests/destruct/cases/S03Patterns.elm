module Main exposing (main)

import Html exposing (text)


-- every kind of let pattern around a polymorphic name


type Box a
    = Box a


type Two a b
    = Two a ( b, List a )


type alias R a =
    { one : a, two : List a }


f : Int -> ( ( Float, Int ), List Float, ( String, List String ) )
f n =
    let
        ( ({ one, two } as r), ( Two a ( dbl, l ), Box k ) as t ) =
            ( { one = 7, two = [ 1 ] }, ( Two 2 ( \x -> x * 2, [ 5 ] ), Box [] ) )

        add x =
            x + one

        ( Two _ ( dbl2, _ ), Box k2 ) =
            t

        lists x =
            ( x, x :: k2 )
    in
    ( ( add 0.5, add n ), [ r.one / 2, dbl 1.25, a / 4, dbl2 0.5 ] ++ two ++ l, lists "s" )


g : Int -> ( List Int, List String, Float )
g n =
    let
        ( ( x, ( y, _ ) ) as whole, z ) =
            ( ( \a -> [ a ], ( 0, "q" ) ), () )

        both a b =
            ( x a, Tuple.first whole b )
    in
    ( Tuple.first (both n "a"), Tuple.second (both n "a"), y / 4 + Tuple.first (Tuple.second whole) )


main =
    let
        _ =
            Debug.log "f" (f 3)

        _ =
            Debug.log "g" (g 3)
    in
    text "done"
