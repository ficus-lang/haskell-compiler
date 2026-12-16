module Through exposing (main)

-- PERF-borrow, the stack: as Deep, for a function that also calls itself through a function value, whose entry drops what the function
-- borrows. Only for gcc: clang does not make a jump of a call through a function value (with or without the path rule).

import Platform


type Chain
    = End
    | Link (List Int) Chain


hop : List (Int -> Chain -> List Int) -> Int -> Chain -> List Int
hop fs n chain =
    case fs of
        f :: _ ->
            f n chain

        [] ->
            []


through : Int -> Chain -> List Int
through n chain =
    case chain of
        Link xs rest ->
            if n <= 0 then
                xs

            else if modBy 2 n == 0 then
                through (n - 1) rest

            else
                hop [ through ] (n - 1) rest

        End ->
            hop [ through ] (n - 1) (Link [ n ] End)


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "through" (through 10000000 End)
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
