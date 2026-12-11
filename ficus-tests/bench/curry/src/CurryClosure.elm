module CurryClosure exposing (main)

{-| ANN-bench, currying: an unknown two argument call: one of two closures (each captures a variable) is chosen at run time.
All five programs run 100 million iterations of the same arithmetic, so the time
over CurryBase is the cost of the call shape.
-}

import Bitwise


iterations : Int
iterations =
    100000000


make : Int -> List (Int -> Int -> Int)
make seven =
    [ \acc i -> Bitwise.and 16777215 (acc * 3 + i + Bitwise.and seven i)
    , \acc i -> Bitwise.and 16777215 (acc * 5 + i + Bitwise.and seven i)
    ]


loop : (Int -> Int -> Int) -> (Int -> Int -> Int) -> Int -> Int -> Int
loop f g i acc =
    if i >= iterations then
        acc

    else
        let
            h =
                if Bitwise.and 1 i == 0 then
                    f

                else
                    g
        in
        loop f g (i + 1) (h acc i)


run : List (Int -> Int -> Int) -> Int
run fs =
    case fs of
        [ f, g ] ->
            loop f g 0 0

        _ ->
            -1


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log (String.fromInt (run (make 7))) ()
                in
                ( (), Cmd.none )
        , update = \_ _ -> ( (), Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
