module CrashEq exposing (main)

{-| ITER-e: `==` on functions in the mapped function (Elm's runtime error 5): not calm, not fused. -}


same : (Int -> Int) -> (Int -> Int) -> Bool
same f g =
    f == g


check : Int -> Int
check x =
    if x >= 3 && same (\y -> y + x) identity then
        0

    else
        x


results : List String
results =
    [ String.fromInt (List.sum (List.filter (\x -> x > 1) (List.range 1 3)))
    , String.fromInt (List.foldl (\x a -> a + x) 0 (List.map check (List.range 1 5)))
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
