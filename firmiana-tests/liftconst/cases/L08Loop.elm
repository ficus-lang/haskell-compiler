module Main exposing (main)

-- A hot loop that builds the same constants at every step: far fewer allocations. The counts of the lifted program are checked by
-- faults (FIRMIANA_RC_MUTATE), all rejected.
-- LIFT author/project:Main.weights
-- FEWER
-- MUTATE


type Op
    = Plus Int
    | Times Int


weights : Int -> List Op
weights k =
    if modBy 2 k == 0 then
        [ Plus 1, Times 2, Plus 3 ]

    else
        [ Times 3, Plus 0 ]


apply : Op -> Int -> Int
apply op x =
    case op of
        Plus n ->
            x + n

        Times n ->
            modBy 1000003 (x * n)


run : Int -> Int -> Int
run n acc =
    if n <= 0 then
        acc

    else
        run (n - 1) (List.foldl apply acc (weights n))


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = Debug.log "run" (run 2000 1) in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
