module CrashTodo exposing (main)

{-| ITER-e: a Debug.todo in the mapped function crashes at the element Elm reaches first (map runs from the right end): not fused. -}


boom : Int -> Int
boom x =
    if x >= 3 then
        Debug.todo ("f at " ++ String.fromInt x)

    else
        x


results : List String
results =
    [ String.fromInt (List.sum (List.range 1 3))
    , String.fromInt (List.foldl (\x a -> a + x) 0 (List.map boom (List.range 1 5)))
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\s m -> show s m) () results, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }


show : String -> () -> ()
show s m =
    let
        _ =
            Debug.log "r" s
    in
    m
