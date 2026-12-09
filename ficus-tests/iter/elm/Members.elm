module Members exposing (main)

{-| ITER-d: `List.fromIter`, `Array.toIter`, ... are the conversions of `Iter`. elm/Members.elm writes them as such.
-}

import Array exposing (Array)
import Dict exposing (Dict)
import Iter exposing (Iter)
import Set exposing (Set)


show : String -> a -> ()
show name value =
    let
        _ =
            Debug.log name value
    in
    ()


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () results, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }


results : List ()
results =
    [ show "list" (Iter.fromList [ 1, 2, 3 ] |> Iter.map ((*) 2) |> Iter.toList)
    , show "array" (Array.fromList [ 4, 5 ] |> Iter.fromArray |> Iter.toArray)
    , show "set" (Iter.toSet (Iter.fromList [ 3, 1, 3, 2 ]))
    , show "set read" (Iter.fromSet (Set.fromList [ 9, 8 ]) |> Iter.toList)
    , show "dict" (Iter.toDict (Iter.fromList [ ( 2, "b" ), ( 1, "a" ) ]))
    , show "dict read" (Iter.fromDict (Dict.fromList [ ( 5, 'x' ) ]) |> Iter.toList)
    , show "range" (Iter.range 1 5 |> Iter.toList)
    , show "alias" (Iter.fromArray (Array.fromList [ 7 ]) |> Iter.toList)
    ]
