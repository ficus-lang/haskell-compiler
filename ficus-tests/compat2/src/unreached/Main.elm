port module Main exposing (main)

{-| The other module has a port of the same name that the program does not reach: Elm leaves it out, so there is no clash.
-}

import Other


port income : (String -> msg) -> Sub msg


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "r" Other.name
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> income (\_ -> ())
        }
