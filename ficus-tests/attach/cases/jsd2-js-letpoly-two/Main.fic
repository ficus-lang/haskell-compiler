module Main exposing (main)


type Money
    = Money Int
    where
        compare : Money -> Money -> Order
        compare (Money a) (Money b) =
            Basics.compare b a


lines : List String
lines =
    let
        lt =
            (<=)
    in
    [ Debug.toString ( lt (Money 4) (Money 5), lt 4 5 ) ]


logAll : List String -> ()
logAll items =
    List.foldl (\s acc -> let _ = Debug.log "r" s in acc) () items


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = logAll lines in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
