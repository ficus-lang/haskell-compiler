port module Main exposing (main)

-- IO-b (IO-D4 item 3): `exit` in one batch with two `output` values and a task: what the runner prints before it stops must be what
-- node prints under elm0193 (the order of the managers, a batch of one port delivered in reverse)

import Platform
import Task


port output : String -> Cmd msg


port exit : Int -> Cmd msg


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), Cmd.batch [ output "a", exit 5, Task.perform (\_ -> ()) (Task.succeed ()), output "b" ] )
        , update = \_ m -> ( m, output "update ran" )
        , subscriptions = \_ -> Sub.none
        }
