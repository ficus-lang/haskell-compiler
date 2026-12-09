module CKernelEq exposing (main)

-- COMPAT-1 (4): a kernel function used as a value is one function, so `==` on it is True as in Elm (identity first)


same : (a -> b) -> (a -> b) -> Bool
same p q =
    p == q


same2 : (a -> b -> c) -> (a -> b -> c) -> Bool
same2 p q =
    p == q


f : Int -> Int
f x =
    x + 1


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
                    lines =
                        [ show "negate" (same negate negate)
                        , show "user function" (same f f)
                        , show "not" (same not not)
                        , show "toFloat" (same toFloat toFloat)
                        , show "plus" (same2 (+) (+))
                        , show "modBy" (same2 modBy modBy)
                        , show "record of negate" ({ h = negate } == { h = negate })
                        , show "list of sqrt" ([ sqrt, sqrt ] == [ sqrt, sqrt ])
                        , show "negate used" (List.map negate [ 1, 2 ] == [ -1, -2 ])
                        ]
                in
                ( List.foldl (\_ m -> m) () lines, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
