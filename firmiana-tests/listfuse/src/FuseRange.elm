module FuseRange exposing (main)

{-| ITER-e: chains over List.range that the table fuses into loops without a list: the allocation count does not grow with size. -}


size : Int
size =
    1000


sq : Int -> Int
sq x =
    x * x


results : List String
results =
    [ String.fromInt (List.sum (List.filter (\x -> modBy 3 x == 0) (List.range 1 size)))
    , String.fromInt (List.foldl (\x acc -> modBy 1000003 (acc * 31 + x)) 1 (List.map sq (List.filter (\x -> x /= 7) (List.range (0 - size) size))))
    , String.fromFloat (List.sum (List.map (\i -> 1 / toFloat i) (List.range 1 size)))
    , String.fromInt (List.length (List.filter (\x -> modBy 7 x < 3) (List.range 1 size)))
    , String.fromInt (List.product (List.map (\x -> modBy 5 x + 1) (List.range 1 20)))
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
