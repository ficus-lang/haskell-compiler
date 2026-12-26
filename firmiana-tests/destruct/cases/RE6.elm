module Main exposing (main)
import Html exposing (text)

f : Int -> ( Float, List Float, String )
f n =
    let
        ( { lo, hi }, _ ) = ( { lo = 1, hi = 10 }, n )
        ls = [ lo, hi ]
        mb = Just hi
        fn _ = [ hi ]
    in
    ( List.sum ls / 4, Maybe.withDefault [] (Maybe.map (\h -> [ h / 4 ]) mb), Debug.toString (List.map (\x -> x / 4) (fn n)) )
main = let _ = Debug.log "e6" (f 3) in text "done"
