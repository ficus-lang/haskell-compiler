module Main exposing (main)


type Name
    = Name String
    where
        eq : Name -> Name -> Bool
        eq (Name a) (Name b) =
            String.toLower a == String.toLower b


same : a -> a -> Bool
same x y =
    x == y


twice : a -> a -> Bool
twice x y =
    same x y && same y x


out =
    twice (Name "a") (Name "A")


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = Debug.log "r" out in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }

