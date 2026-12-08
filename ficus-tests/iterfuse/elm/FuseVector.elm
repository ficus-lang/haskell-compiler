module FuseVector exposing (main)

{-| ITER-b must fuse: an Iter over a Vector; this is its Elm form, over Array.
-}

import Iter exposing (Iter)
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


results : Array Int -> List ()
results v =
    [ show "vector map sum" (Iter.fromArray v |> Iter.map (\x -> x * 3) |> Iter.sum)
    , show "vector filter fold" (Iter.fromArray v |> Iter.filter (\x -> modBy 5 x == 1) |> Iter.foldl (\x a -> a * 3 + x |> modBy 1000003) 7)
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () (results (Array.initialize size (\i -> i * 7 + 1))), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
