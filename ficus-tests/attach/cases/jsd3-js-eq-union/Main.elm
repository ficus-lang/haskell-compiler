module Main exposing (main)


type Name
    = Name String
    where
        eq : Name -> Name -> Bool
        eq (Name a) (Name b) =
            String.toLower a == String.toLower b


type Wrap
    = Wrap Name Int


out =
    Wrap (Name "a") 1 == Wrap (Name "A") 1


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = Debug.log "r" out in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }

