module Sugar exposing (main)

{-| The Elm form of src/Sugar.fic: every `a .. b` written as `Iter.range a b`.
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
    { lo : Int, hi : Int }


span : Span
span =
    { lo = 4, hi = 6 }


upTo : Int -> List Int
upTo n =
    Iter.range 0 (n - 1) |> Iter.toList


tight : Int -> Int -> List Int
tight a b =
    Iter.range a b |> Iter.toList


results : List ()
results =
    [ show "spaces" (Iter.toList (Iter.range 1 5))
    , show "no spaces" (Iter.toList (Iter.range 1 5))
    , show "pipe" (Iter.range 1 5 |> Iter.map (\n -> n * 10) |> Iter.toList)
    , show "binds looser than minus" (upTo 4)
    , show "variables" (tight 2 4)
    , show "number then name"
        (let
            n =
                3
         in
         Iter.toList (Iter.range 1 n)
        )
    , show "fields" (Iter.toList (Iter.range span.lo span.hi))
    , show "record and parens" (Iter.toList (Iter.range { span | hi = 8 }.hi (2 * 5)))
    , show "negative" ( Iter.toList (Iter.range -2 1), Iter.toList (Iter.range -3 -1) )
    , show "empty and reversed" ( Iter.toList (Iter.range 1 0), Iter.toList (Iter.range 5 1) )
    , show "float" (Iter.toList (Iter.range 1.5 4))
    , show "float no spaces" (Iter.toList (Iter.range 0.5 2.5))
    , show "hex and underscore" ( Iter.toList (Iter.range 0xA 0xC), Iter.toList (Iter.range 1000 1002), Iter.toList (Iter.range 2 4) )
    , show "zero" (Iter.toList (Iter.range 0 2))
    , show "argument in parens" (Iter.length (Iter.range 1 1000))
    , show "list of ranges" (List.map Iter.sum [ Iter.range 1 3, Iter.range 4 6 ])
    , show "list of folded" [ Iter.sum (Iter.range 1 3), Iter.sum (Iter.range 1 4) ]
    , show "tuple" (Iter.toList (Iter.zip (Iter.range 1 3) (Iter.range 7 9)))
    , show "next line"
        (Iter.toList
            (Iter.range 1 3)
        )
    , show "two lines"
        (Iter.range 1 (List.length [ (), () ])
            |> Iter.toList
        )
    , show "nested" (Iter.toList (Iter.concatMap (\i -> Iter.range i 3) (Iter.range 1 3)))
    , show "sum" (Iter.sum (Iter.range 1 100))
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () results, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
