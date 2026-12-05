module ExpectEqual exposing (main)

import Expect
import Random
import Test
import Test.Runner


main : Program () Int ()
main =
    Platform.worker { init = \flags -> ( run flags, Cmd.none ), update = \_ m -> ( m, Cmd.none ), subscriptions = \_ -> Sub.none }


reasons : Test.Runner.SeededRunners -> List (List String)
reasons seeded =
    case seeded of
        Test.Runner.Plain runners ->
            List.map (\r -> List.map (\e -> Debug.toString (Test.Runner.getFailureReason e)) (r.run ())) runners

        _ ->
            []


run : () -> Int
run () =
    let
        _ =
            Debug.log "equal" (Test.Runner.getFailureReason (Expect.equal { a = 1, b = "x" } { a = 2, b = "y" }))

        tests =
            Test.describe "d"
                [ Test.test "pass" (\_ -> Expect.pass)
                , Test.test "fail" (\_ -> Expect.equal [ Just 'c', Nothing ] [])
                ]

        _ =
            Debug.log "runner" (reasons (Test.Runner.fromTest 1 (Random.initialSeed 0) tests))
    in
    0
