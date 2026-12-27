module Switch exposing (main)

-- REV-1, finding 3 (repaired in CLO-FIX1): with FIRMIANA_NO_INLINEMATCH=1 this was not compiled ("reference pattern variable of a struct field"): the switch also turned
-- off a repair in UnboxCapture that the slots of CR-3 need


type alias R =
    { a : List Int, b : String }


firstOf : (a -> Maybe b) -> (a -> Maybe b) -> (b -> Bool) -> List a -> b -> b
firstOf f g ok xs d =
    case xs of
        [] ->
            d

        x :: rest ->
            case f x of
                Just y ->
                    if ok y then y else firstOf f g ok rest d

                Nothing ->
                    case g x of
                        Just y ->
                            y

                        Nothing ->
                            firstOf f g ok rest d


rec1 : Int -> R
rec1 n =
    firstOf (\k -> if k > n then Just { a = [ k ], b = "f" } else Nothing) (\k -> if k == n then Just { a = [ k, k ], b = "g" } else Nothing) (\r -> r.b /= "") (List.range 1 5) { a = [], b = "" }


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = Debug.log "r" (List.map rec1 [ 9, 0, 1, 2 ]) in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
