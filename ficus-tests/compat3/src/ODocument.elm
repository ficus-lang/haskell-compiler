module ODocument exposing (main)

-- a Browser.document: an extension appends its element to the body, a translator changes the program's text

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick)


main : Program () Int ()
main =
    Browser.document { init = \_ -> ( 0, Cmd.none ), update = \_ m -> ( m + 1, Cmd.none ), view = view, subscriptions = \_ -> Sub.none }


view : Int -> Browser.Document ()
view n =
    { title = "doc " ++ String.fromInt n
    , body =
        [ h1 [ id "t" ] [ text ("Title " ++ String.fromInt n) ]
        , button [ id "b", onClick () ] [ text "+" ]
        ]
            ++ List.map (\i -> p [] [ text (String.fromInt i) ]) (List.range 1 n)
    }
