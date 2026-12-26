module CurryOver exposing (main)

{-| ANN-bench, currying: over-application: a one parameter function that returns a function, given all 3 arguments at once.
All five programs run 100 million iterations of the same arithmetic, so the time
over CurryBase is the cost of the call shape.
-}

import Bitwise


iterations : Int
iterations =
    100000000


plusA : Int -> Int -> Int
plusA acc i =
    Bitwise.and 16777215 (acc * 3 + i + Bitwise.and 7 i)


plusB : Int -> Int -> Int
plusB acc i =
    Bitwise.and 16777215 (acc * 5 + i + Bitwise.and 7 i)


pick : Int -> (Int -> Int -> Int)
pick i =
    if Bitwise.and 1 i == 0 then
        plusA

    else
        plusB


loop : Int -> Int -> Int
loop i acc =
    if i >= iterations then
        acc

    else
        loop (i + 1) (pick i acc i)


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
