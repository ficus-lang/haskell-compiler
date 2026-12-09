module FuseList exposing (main)

{-| ITER-e: chains that the List rewrite table fuses (calm functions); outputs against Elm. -}


size : Int
size =
    1000


sq : Int -> Int
sq x =
    x * x


add : Int -> Int -> Int
add a b =
    a + b


isEven : Int -> Bool
isEven x =
    modBy 2 x == 0


results : List String
results =
    let
        k =
            size // 100

        xs =
            List.range 1 size
    in
    [ String.fromInt (List.foldl (+) 0 (List.map sq xs))
    , String.fromInt (List.sum (List.filter (\x -> modBy 3 x == 0) (List.range 1 size)))
    , String.fromInt (xs |> List.map (\x -> x + k) |> List.filter (\x -> x > k) |> List.foldl (\x acc -> modBy 1000003 (acc * 3 + x)) 7)
    , String.fromFloat (List.product (List.map toFloat (List.range 1 12)))
    , String.fromInt (List.length (List.filter isEven (List.range 1 size)))
    , String.fromInt (List.sum (List.range 5 4))
    , String.fromInt (List.sum (List.range (-3) (-3)))
    , String.fromInt (List.sum (List.range (-10) 7))
    , String.fromInt (List.foldl (\r acc -> acc + r.x * r.y) 0 (List.map (\i -> { x = i, y = i + 1 }) (List.range 1 size)))
    , List.foldl (\( a, s ) acc -> acc ++ s ++ String.fromInt a) "" (List.map (\i -> ( i, String.fromInt (i * i) )) (List.range 1 6))
    , String.fromInt (List.sum (List.map (add k) (List.range 1 size)))
    , String.fromInt (List.foldl max 0 (List.map (modBy 7) (List.range 1 size)))
    , String.fromInt (List.foldl (\m acc -> case m of
                                                Just v -> acc + v
                                                Nothing -> acc) 0 (List.map Just (List.range 1 5)))
    , String.fromInt (List.sum (List.map sq (List.filter isEven (List.map (\x -> x + 1) (List.range 1 size)))))
    , String.fromFloat (List.sum (List.map (\i -> 1 / toFloat i) (List.range 1 size)))
    , String.fromInt (List.foldl (+) (Debug.log "z" 0) (List.map sq (Debug.log "xs" [ 1, 2, 3 ])))
    , String.fromInt (List.sum (List.map (\n -> n * 2) (List.filter (\c -> c /= 3) (List.map String.length [ "a", "bb", "ccc", "dddd" ]))))
    , String.fromInt (List.length (List.map sq []))
    , String.fromInt (List.foldl (\x acc -> acc - x) 100 (List.range 1 10))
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
