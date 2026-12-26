module Unchanged exposing (main)

{-| Loops that must be left as Elm writes them: no function in the loop, or one that reads only variables no iteration changes.
-}


total : Int -> Int -> Int
total n sum =
    if n <= 0 then
        sum

    else
        total (n - 1) (sum + n)


same : Int -> Int -> List (() -> Int) -> List (() -> Int)
same k n accum =
    if n <= 0 then
        accum

    else
        same k (n - 1) ((\() -> k) :: accum)


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "r" ( total 10 0, List.map (\f -> f ()) (same 7 3 []) )
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
