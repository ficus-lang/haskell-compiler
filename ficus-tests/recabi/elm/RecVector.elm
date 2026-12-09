module RecVector exposing (main)

{-| PERF-recabi: the golden form of src/RecVector.fic (the same program over Array).
-}

import Array exposing (Array)


size : Int
size =
    1000


show : String -> a -> ()
show name value =
    let
        _ =
            Debug.log name value
    in
    ()


type alias Acc3 =
    { sum : Int, count : Int, mx : Int }


step3 : Int -> Acc3 -> Acc3
step3 x r =
    { sum = r.sum + x, count = r.count + 1, mx = max r.mx x }


results : Array Int -> List ()
results v =
    [ show "vector foldl step3" (Array.foldl step3 { sum = 0, count = 0, mx = 0 } v)
    , show "vector foldr step3" (Array.foldr step3 { sum = 1, count = 1, mx = -5 } v)
    , show "vector foldl lambda" (Array.foldl (\x r -> { r | sum = r.sum + x * 2 }) { sum = 0, count = 7, mx = 0 } v)
    , show "vector foldl pair" (Array.foldl (\x ( a, b ) -> ( a + x, if x == 8 then b ++ "eight" else b )) ( 0, "" ) v)
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () (results (Array.initialize size (\i -> i * 7 + 1))), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
