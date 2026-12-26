module Selectors exposing (main)

{-| ITER-d: the bare names `toIter` and `fromIter` pick the container (`fromIter` by the result type), also in a `where`
block and for a custom type with the members. elm/Selectors.elm writes the conversions out.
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


type Bag
    = Bag (List Int)


unbag : Bag -> List Int
unbag (Bag items) =
    items


asList : Iter s a -> List a
asList it =
    Iter.toList it


asSet : Iter s comparable -> Set comparable
asSet it =
    Iter.toSet it


asDict : Iter s ( comparable, v ) -> Dict comparable v
asDict it =
    Iter.toDict it


asArray : Iter s a -> Array a
asArray it =
    Iter.toArray it


two : List Int
two =
    Iter.toList (Iter.take 2 (Iter.range 1 9))


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () results, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }


results : List ()
results =
    [ show "list" (asList (Iter.range 1 4))
    , show "set" (asSet (Iter.fromList [ 2, 2, 1 ]))
    , show "dict" (asDict (Iter.fromList [ ( 1, 2 ) ]))
    , show "array" (asArray (Iter.fromSet (Set.fromList [ 5, 4 ])))
    , show "inferred" (two)
    , show "total list" (List.sum [ 1, 2, 3 ])
    , show "total array" (9)
    , show "total set" (7)
    , show "total bag" (30)
    , show "double list" ([ 2, 4 ])
    , show "double array" (Array.fromList [ 6 ])
    , show "double set" (Set.fromList [ 2, 6 ])
    , show "double bag" ([ 14 ])
    , show "bag member" ([ 8 ])
    ]
