port module Main exposing (main)

-- IO-a: the Elm 0.19.3 twin of ../Main.fic: one line per update on the port `output` (a batch of port commands is delivered in
-- reverse order by Elm, so each number is its own turn)

import Platform
import Task


port output : String -> Cmd msg


fizz : Int -> String
fizz n =
    if modBy 15 n == 0 then
        "FizzBuzz"

    else if modBy 3 n == 0 then
        "Fizz"

    else if modBy 5 n == 0 then
        "Buzz"

    else
        String.fromInt n


step : Int -> Cmd Int
step n =
    if n > 100 then
        Cmd.none

    else
        Cmd.batch [ output (fizz n), Task.perform (\_ -> n + 1) (Task.succeed ()) ]


main : Program () () Int
main =
    Platform.worker
        { init = \_ -> ( (), step 1 )
        , update = \n m -> ( m, step n )
        , subscriptions = \_ -> Sub.none
        }
