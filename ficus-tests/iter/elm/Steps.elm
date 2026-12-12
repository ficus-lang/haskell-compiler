module Steps exposing (main)

{-| The Elm form of src/Steps.fic: every `a .. step .. b` written as `Iter.rangeBy a b step`.
-}

import Iter


show : String -> a -> ()
show name value =
    let
        _ =
            Debug.log name value
    in
    ()


type alias Span =
    { lo : Int, by : Int, hi : Int }


span : Span
span =
    { lo = 4, by = 3, hi = 12 }


evens : Int -> Int
evens n =
    Iter.rangeBy 0 (n - 1) 2 |> Iter.sum


between : Int -> Int -> Int -> List Int
between a s b =
    Iter.rangeBy a b s |> Iter.toList


results : List ()
results =
    [ show "spaces" (Iter.toList (Iter.rangeBy 0 20 5))
    , show "no spaces" (Iter.toList (Iter.rangeBy 0 20 5))
    , show "end not met" (Iter.toList (Iter.rangeBy 0 24 5))
    , show "binds looser than minus, tighter than pipe" ( evens 10, evens 1, evens 0 )
    , show "sums in all parts" (Iter.toList (Iter.rangeBy (1 + 1) (20 - 1) (2 * 2)))
    , show "down" (Iter.toList (Iter.rangeBy 10 1 -3))
    , show "down to negative" (Iter.toList (Iter.rangeBy 2 -5 -2))
    , show "variables" ( between 1 2 7, between 7 -2 1, between 1 0 7 )
    , show "fields" (Iter.toList (Iter.rangeBy span.lo span.hi span.by))
    , show "zero step" ( Iter.toList (Iter.rangeBy 1 5 0), Iter.toList (Iter.rangeBy 1 1 0) )
    , show "wrong direction" ( Iter.toList (Iter.rangeBy 1 5 -1), Iter.toList (Iter.rangeBy 5 1 1) )
    , show "one element" ( Iter.toList (Iter.rangeBy 3 3 1), Iter.toList (Iter.rangeBy 3 3 -1), Iter.toList (Iter.rangeBy 3 9 100) )
    , show "hex" (Iter.toList (Iter.rangeBy 16 64 16))
    , show "float" (Iter.toList (Iter.rangeBy 0 1 0.25))
    , show "float no spaces" (Iter.toList (Iter.rangeBy 0.5 2.5 0.5))
    , show "float down" (Iter.toList (Iter.rangeBy 1 0.45 -0.1))
    , show "float digits" (Iter.toList (Iter.rangeBy 0.1 0.7 0.1))
    , show "float zero and one" ( Iter.toList (Iter.rangeBy 1.5 2.5 0), Iter.toList (Iter.rangeBy 1.5 2.5 9) )
    , show "pipe" (Iter.rangeBy 1 9 2 |> Iter.map (\n -> n * n) |> Iter.filter (\n -> n > 1) |> Iter.toList)
    , show "ranges in parentheses" (Iter.toList (Iter.rangeBy (Iter.sum (Iter.range 1 2)) 20 (Iter.sum (Iter.rangeBy 0 4 2))))
    , show "list of ranges" (List.map Iter.sum [ (Iter.rangeBy 1 5 2), (Iter.rangeBy 10 0 -5) ])
    , show "nested" (Iter.toList (Iter.concatMap (\i -> Iter.rangeBy i 6 i) (Iter.range 1 3)))
    , show "lines"
        (Iter.rangeBy 0 9 3
            |> Iter.toList
        )
    , show "size" (Iter.length (Iter.rangeBy 0 1000 7))
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () results, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
