module FuseCollect exposing (main)

{-| The Elm form of src/FuseCollect.fic (Array for Vector, Iter.range for `..`).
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


total : Array Int -> Int
total v =
    Array.foldl (+) 0 v


results : List ()
results =
    [ show "range to vector" (total (Iter.toArray (Iter.range 1 size)))
    , show "mapped range to vector" (total (Iter.toArray (Iter.map (\x -> x * x) (Iter.range 1 size))))
    , show "until to vector" (Array.length (Iter.toArray (Iter.until 0 size)))
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ u -> u) () results, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
