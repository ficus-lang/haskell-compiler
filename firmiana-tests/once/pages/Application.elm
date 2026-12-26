module Main exposing (main)

import Browser
import Html exposing (button, div, text)
import Html.Events exposing (onClick)


type Msg
    = Add
    | Other


main =
    let
        z =
            Debug.log "rhs" 2

        ( e, name ) =
            Debug.log "pat" ( [], "name" )
    in
    Browser.application
        { init = \() _ _ -> ( 0, Cmd.none )
        , update = \_ n -> ( Debug.log "upd" (n + z + List.length ("s" :: e)), Cmd.none )
        , view = \n -> { title = name, body = [ button [ onClick Add ] [ text (String.fromInt (n + z)) ], text (String.fromFloat (z + 0.5) ++ String.fromInt (List.length (1 :: e))) ] }
        , subscriptions = \_ -> always Sub.none (Debug.log "subs" (z + 0.25))
        , onUrlRequest = \_ -> Debug.log (String.fromFloat (z + 0.75)) Other
        , onUrlChange = \_ -> Debug.log (String.fromFloat (z + 0.125)) Other
        }
