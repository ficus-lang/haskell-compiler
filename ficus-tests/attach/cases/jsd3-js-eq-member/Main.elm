module Main exposing (main)


type Name
    = Name String
    where
        eq : Name -> Name -> Bool
        eq (Name a) (Name b) =
            String.toLower a == String.toLower b


out =
    List.member (Name "X") [ Name "x" ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> let _ = Debug.log "r" out in ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }

