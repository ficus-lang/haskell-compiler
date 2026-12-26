module Main exposing (main)
import Html exposing (text)

-- comparable pair of helpers used in a local sort
f : List String -> List ( String, Int )
f xs =
    let
        ( less, more ) = ( \a b -> a < b, \a b -> a > b )
        insert x ys = case ys of
            [] -> [ x ]
            y :: rest -> if less x y then x :: ys else y :: insert x rest
    in
    List.indexedMap (\i s -> ( s, i )) (List.foldl insert [] xs)
main = let _ = Debug.log "i3" (f [ "b", "c", "a" ]) in text "done"
