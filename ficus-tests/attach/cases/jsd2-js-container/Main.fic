module Main exposing (main)


type Money
    = Money Int
    where
        compare : Money -> Money -> Order
        compare (Money a) (Money b) =
            Basics.compare b a


largest : a -> List a -> a
    where
        a has compare : a -> a -> Order
largest first xs =
    List.foldl (\x top -> if compare x top == GT then x else top) first xs


longest : List (List a) -> List a
    where
        a has compare : a -> a -> Order
longest xss =
    largest [] xss


lines : List String
lines =
    [ Debug.toString (longest [ [ Money 1 ], [ Money 2, Money 0 ] ]) ]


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
