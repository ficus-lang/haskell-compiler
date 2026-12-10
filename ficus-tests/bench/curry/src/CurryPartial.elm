module CurryPartial exposing (main)

{-| ANN-bench, currying: a partial application is made each iteration (1 of 3 arguments), then called with the other 2.
All five programs run 100 million iterations of the same arithmetic, so the time
over CurryBase is the cost of the call shape.
-}

import Bitwise


iterations : Int
iterations =
    100000000


mixA : Int -> Int -> Int -> Int
mixA k acc i =
    Bitwise.and 16777215 (acc * 3 + i + k)


mixB : Int -> Int -> Int -> Int
mixB k acc i =
    Bitwise.and 16777215 (acc * 5 + i + k)


loop : Int -> Int -> Int
loop i acc =
    if i >= iterations then
        acc

    else
        let
            step =
                if Bitwise.and 1 i == 0 then
                    mixA (Bitwise.and 7 i)

                else
                    mixB (Bitwise.and 7 i)
        in
        loop (i + 1) (step acc i)


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log (String.fromInt (loop 0 0)) ()
                in
                ( (), Cmd.none )
        , update = \_ _ -> ( (), Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
