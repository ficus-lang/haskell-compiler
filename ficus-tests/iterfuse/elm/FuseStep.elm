module FuseStep exposing (main)

{-| The Elm form of src/FuseStep.fic, over Int and Array.
-}

import Array exposing (Array)
import Iter exposing (Iter)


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


by : Int -> Int -> Int
by step n =
    Iter.rangeBy 0 n step |> Iter.foldl (\x s -> s * 3 + x) 1


total : Array Int -> Int
total v =
    Array.foldl (+) 0 v


results : List ()
results =
    [ show "up" (Iter.rangeBy 0 (size - 1) 2 |> Iter.sum)
    , show "down" (Iter.rangeBy size 1 -3 |> Iter.sum)
    , show "step not known" ( modBy 1000003 (by 7 100), modBy 1000003 (by (size // 500) 30), by -1 size )
    , show "map and filter" (Iter.rangeBy 1 size 5 |> Iter.map (\x -> x * x) |> Iter.filter (\x -> modBy 2 x == 0) |> Iter.sum)
    , show "Word32" (identity (Iter.sum (Iter.rangeBy 1 size 3)))
    , show "to vector" (total (Iter.toArray (Iter.rangeBy 1 size 4)))
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ u -> u) () results, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
