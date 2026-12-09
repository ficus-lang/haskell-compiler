module CTaskEq exposing (main)

-- COMPAT-1 (3): `==` on tasks compares succeed and fail by their values, as Elm's _Utils_eqHelp does

import Task exposing (Task)


type alias P =
    { name : String, n : Int }


same : Task x a -> Task x a -> Bool
same p q =
    p == q


show : String -> Bool -> ()
show label b =
    let
        _ =
            Debug.log label b
    in
    ()


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    t1 : Task String Int
                    t1 =
                        Task.succeed 1

                    lines =
                        [ show "succeed Int equal" (Task.succeed 1 == Task.succeed 1)
                        , show "succeed Int differ" (Task.succeed 1 == Task.succeed 2)
                        , show "fail vs mapped" (same (Task.fail "e") (Task.fail "e" |> Task.map (\x -> x + 1)))
                        , show "fail String equal" (same (Task.fail "e") (Task.fail "e"))
                        , show "fail String differ" (same (Task.fail "e") (Task.fail "f"))
                        , show "succeed vs fail" (same t1 (Task.fail "x"))
                        , show "same object" (same t1 t1)
                        , show "tuple value" (Task.succeed ( 1, "a" ) == Task.succeed ( 1, "a" ))
                        , show "record value" (Task.succeed (P "a" 2) == Task.succeed { name = "a", n = 2 })
                        , show "float value" (Task.succeed 0.5 == Task.succeed 0.5)
                        , show "list value differ" (Task.succeed [ 1, 2 ] == Task.succeed [ 1, 3 ])
                        , show "nested" (Task.succeed (Just "x") == Task.succeed (Just "x"))
                        ]
                in
                ( List.foldl (\_ m -> m) () lines, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
