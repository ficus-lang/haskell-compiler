port module Main exposing (main)

-- IO-b (IO-D4 items 1 and 3): argv as List String flags (non-UTF-8 repaired to U+FFFD), one line per turn on `output`, then
-- `exit 3` (the batch order of firmiana-tests/io/cases/io-fizzbuzz/elm: output first, then the task)

import Platform
import Task


port output : String -> Cmd msg


port exit : Int -> Cmd msg


type Msg
    = Next


next : Cmd Msg
next =
    Task.perform (\_ -> Next) (Task.succeed ())


main : Program (List String) (List String) Msg
main =
    Platform.worker
        { init = \flags -> ( flags, Cmd.batch [ output (String.fromInt (List.length flags) ++ " flags"), next ] )
        , update =
            \_ model ->
                case model of
                    [] ->
                        ( [], exit 3 )

                    a :: rest ->
                        ( rest, Cmd.batch [ output ("[" ++ a ++ "] " ++ String.fromInt (String.length a)), next ] )
        , subscriptions = \_ -> Sub.none
        }
