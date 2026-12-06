module KernelLog exposing (main)

import Expect
import Test.Runner


main : Program () Int ()
main =
    Platform.worker { init = \flags -> ( run flags, Cmd.none ), update = \_ m -> ( m, Cmd.none ), subscriptions = \_ -> Sub.none }


run : () -> Int
run () =
    let
        _ =
            Debug.log "equal" (Test.Runner.getFailureReason (Expect.equal { c = 'x', f = 1.5 } { c = 'y', f = -0.5 }))
    in
    0
