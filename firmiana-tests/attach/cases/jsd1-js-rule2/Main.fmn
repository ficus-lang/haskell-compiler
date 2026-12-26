module Main exposing (main)


type Money
    = Money Int
    where
        compare : Money -> Money -> Order
        compare (Money a) (Money b) =
            Basics.compare b a


inner : a -> a -> Bool
    where
        a has compare : a -> a -> Order
inner x y =
    compare x y == LT


outer : a -> a -> Bool
    where
        a has compare : a -> a -> Order
outer x y =
    inner y x


lines : List String
lines =
    [ Debug.toString (outer (Money 1) (Money 2)) ]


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
