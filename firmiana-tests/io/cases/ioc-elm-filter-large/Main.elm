port module Main exposing (main)

{-| IO-c (IO-D4 item 4): a line filter as a .elm worker: stdin lines on `port input`, the kept ones (upper case) on `port output`;
compared with elm0193 under firmiana-tests/io/elmrun.js. -}

import Platform


port input : (String -> msg) -> Sub msg


port output : String -> Cmd msg


type Msg
    = Line String


main : Program () Int Msg
main =
    Platform.worker
        { init = \_ -> ( 0, Cmd.none )
        , update = update
        , subscriptions = \_ -> input Line
        }


update : Msg -> Int -> ( Int, Cmd Msg )
update (Line l) n =
    if String.contains "a" l || String.contains "99" l || String.isEmpty l then
        ( n + 1, output (String.fromInt (n + 1) ++ " " ++ String.fromInt (String.length l) ++ " [" ++ String.toUpper l ++ "]") )

    else
        ( n, Cmd.none )
