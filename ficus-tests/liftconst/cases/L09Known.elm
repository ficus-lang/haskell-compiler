module Main exposing (main)

-- Known's rule F floats closed data passed to a closure builder; equal floats of several functions become one value, and LIFT-const
-- takes what rule F leaves. Equal constants in Known's copies (renamed binders) share one value.
-- LIFT author/project:Main.useA
-- SHARED
-- FLOATS


adder : List Int -> (List Int -> List Int)
adder xs =
    \ys -> xs ++ ys


twice : (a -> a) -> a -> a
twice f x =
    f (f x)


useA : Int -> List Int
useA k =
    adder [ 1, 2 ] [ k ]


useB : Int -> List Int
useB k =
    adder [ 1, 2 ] [ k, k ]


useC : Int -> List Int
useC k =
    twice (adder [ 1, 2 ]) [ k ]


useF : Int -> List Int
useF k =
    twice (adder [ 1, 2 ]) [ k, k ]


useD : Int -> ( List String, Int )
useD k =
    ( twice (\l -> l ++ [ "z" ]) [ "y" ], k )


useE : Int -> ( List String, Int )
useE k =
    ( twice (\l -> l ++ [ "z" ]) [ "y" ], k + 1 )


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = Debug.log "known" ( ( useA 1, useB 2, useC 3 ), ( useD 4, useE 5 ), useF 6 ) in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
