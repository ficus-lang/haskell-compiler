module BDoc exposing (main)

-- DOM-d: Browser.document: the view's title (set after the patches, only when it changed) and body (the document's body is taken
-- over: the page's own <div id="root"> goes at the first draw), clicks, a timer, keyed body children, a title equal to the last.

import Browser
import Html exposing (..)
import Html.Attributes exposing (id)
import Html.Events exposing (onClick)
import Html.Keyed as Keyed
import Time


type Msg
    = Inc
    | Tick Time.Posix
    | Same


main : Program () ( Int, Int ) Msg
main =
    Browser.document
        { init = \_ -> ( ( 0, 0 ), Cmd.none )
        , update =
            \msg ( n, t ) ->
                case msg of
                    Inc -> ( ( n + 1, t ), Cmd.none )
                    Tick _ -> ( ( n, t + 1 ), Cmd.none )
                    Same -> ( ( n, t ), Cmd.none )
        , subscriptions = \( _, t ) -> if t < 4 then Time.every 50 Tick else Sub.none
        , view =
            \( n, t ) ->
                { title = if n == 0 then "" else "count " ++ String.fromInt (min n 2)
                , body =
                    [ button [ id "inc", onClick Inc ] [ text "+" ]
                    , button [ id "same", onClick Same ] [ text "=" ]
                    , Keyed.node "ul" [] (List.map (\i -> ( String.fromInt i, li [] [ text (String.fromInt i) ] )) (List.range t (t + n)))
                    , text ("ticks " ++ String.fromInt t)
                    ]
                }
        }
