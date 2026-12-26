module BApp exposing (main)

-- DOM-d: Browser.application: init's URL, links (internal, external, another port, a modifier key, target, download: the last three
-- not diverted), pushUrl from onUrlRequest, replaceUrl, back and forward (Elm's key() at once, then popstate), the browser's own
-- history steps, load of a fragment of the same page, the title from the path.

import Browser
import Browser.Navigation as Nav
import Html exposing (..)
import Html.Attributes exposing (download, href, id, target)
import Html.Events exposing (onClick)
import Url


type Msg
    = Req Browser.UrlRequest
    | Changed Url.Url
    | Replace
    | Back
    | Forward
    | Load


type alias Model =
    { key : Nav.Key, log : List String }


main : Program () Model Msg
main =
    Browser.application
        { init = \_ url key -> ( Model key [ "init " ++ Url.toString url ], Cmd.none )
        , update = update
        , subscriptions = \_ -> Sub.none
        , onUrlRequest = Req
        , onUrlChange = Changed
        , view = view
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg m =
    case msg of
        Req (Browser.Internal url) -> ( log m ("internal " ++ Url.toString url), Nav.pushUrl m.key (Url.toString url) )
        Req (Browser.External s) -> ( log m ("external " ++ s), Cmd.none )
        Changed url -> ( log m ("changed " ++ Url.toString url), Cmd.none )
        Replace -> ( log m "replace", Nav.replaceUrl m.key "/r?y=3" )
        Back -> ( log m "back", Nav.back m.key 1 )
        Forward -> ( log m "forward", Nav.forward m.key 1 )
        Load -> ( log m "load", Nav.load "#loaded" )


log : Model -> String -> Model
log m s =
    { m | log = s :: m.log }


view : Model -> Browser.Document Msg
view m =
    { title = String.fromInt (List.length m.log)
    , body =
        [ a [ id "in", href "/a" ] [ text "a" ]
        , a [ id "q", href "b?q=2#h" ] [ text "b" ]
        , a [ id "out", href "https://elm-lang.org/news" ] [ text "elm" ]
        , a [ id "port", href "https://example.com:8080/p" ] [ text "port" ]
        , a [ id "blank", href "/c", target "_blank" ] [ text "c" ]
        , a [ id "dl", href "/d", download "d.txt" ] [ text "d" ]
        , button [ id "rep", onClick Replace ] [ text "r" ]
        , button [ id "back", onClick Back ] [ text "<" ]
        , button [ id "fwd", onClick Forward ] [ text ">" ]
        , button [ id "load", onClick Load ] [ text "l" ]
        , ul [] (List.map (\s -> li [] [ text s ]) (List.reverse m.log))
        ]
    }
