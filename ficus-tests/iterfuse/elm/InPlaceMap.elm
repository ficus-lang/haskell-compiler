module InPlaceMap exposing (main)

{-| The Elm form of src/InPlaceMap.fic (Array for Vector).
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


polyMap : (a -> a) -> Array a -> Array a
polyMap f v =
    Iter.fromArray v |> Iter.map f |> Iter.toArray


results : Array Int -> List ()
results v =
    let
        doubled =
            Iter.fromArray v |> Iter.map (\x -> x * 2) |> Iter.toArray

        strings =
            Iter.toArray (Iter.map String.fromInt (Iter.fromArray v))

        fresh =
            Iter.toArray <| Iter.map (\x -> x + 1) <| Iter.fromArray (Array.initialize size (\i -> i * 3))

        logged =
            Iter.toArray (Iter.map (\x -> Debug.log "element" (x * 10)) (Iter.fromArray (Array.initialize 3 identity)))
    in
    [ show "doubled" (total doubled)
    , show "original after doubling" (total v)
    , show "strings" ( Array.length strings, Array.get 7 strings )
    , show "fresh" (total fresh)
    , show "logged" (total logged)
    , show "poly" (total (polyMap (\x -> x - 1) v))
    , show "original at the end" (total v)
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ u -> u) () (results (Array.initialize size (\i -> i * 7 + 1))), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
