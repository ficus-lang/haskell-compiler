module NoFuse exposing (main)

{-| ITER-e: chains the table must leave alone (Debug.log in a function, directly or through a call, a printing function given to a
higher order kernel, a function-typed top level value, an unknown function): Elm's order of the lines (map and filter from the right
end, before the consumer). -}


size : Int
size =
    4


sq : Int -> Int
sq x =
    x * x


loud : Int -> Int
loud x =
    Debug.log "loud" x


pick : Int -> Int
pick =
    if size > 0 then
        loud

    else
        identity


apply : (Int -> Int) -> Int
apply f =
    List.sum (List.map f (List.range 1 3))


results : List String
results =
    [ String.fromInt (List.sum (List.map (\x -> Debug.log "f" x) (List.range 1 size)))
    , String.fromInt (List.foldl (\x a -> Debug.log "g" (a + x)) 0 (List.map sq (List.range 1 size)))
    , String.fromInt (List.length (List.filter (\x -> Debug.log "p" (x > 2)) (List.range 1 5)))
    , String.fromInt (List.foldl (\x a -> Debug.log "g" x + a) 0 (List.map (\x -> Debug.log "f" (x * 2)) (List.filter (\x -> Debug.log "p" (x /= 2)) (List.range 1 size))))
    , String.fromInt (List.sum (List.map (\x -> loud x + 1) (List.range 1 3)))
    , String.fromInt (List.sum (List.map (\s -> String.length (String.map (\c -> Debug.log "c" c) s)) [ "ab", "cd" ]))
    , String.fromInt (List.sum (List.map pick (List.range 1 3)))
    , String.fromInt (List.sum (List.map (\x -> pick x * 2) (List.range 1 3)))
    , String.fromInt (apply loud)
    , String.fromInt (apply sq)
    , String.fromInt (List.foldl (\x a -> a + x) 0 (List.map (\x -> Debug.log "xs" x) [ 5, 6, 7 ]))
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
