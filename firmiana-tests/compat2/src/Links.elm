module Links exposing (main)

{-| #2149: which clicked links reach `onUrlRequest`. Elm 0.19.3: only the link without a target (a). Firmiana: also `_self`, in any
case (b, c); never `_blank` or a named window (d, e).
-}

import Browser
import Html exposing (a, div, p, text)
import Html.Attributes exposing (href, id, target)


type Msg
    = Request Browser.UrlRequest
    | Changed


link : String -> List (Html.Attribute Msg) -> Html.Html Msg
link name attrs =
    a (id name :: href ("/" ++ name) :: attrs) [ text name ]


main : Program () (List String) Msg
main =
    Browser.application
        { init = \_ _ _ -> ( [], Cmd.none )
        , update =
            \msg seen ->
                case msg of
                    Request (Browser.Internal url) ->
                        ( seen ++ [ url.path ], Cmd.none )

                    _ ->
                        ( seen, Cmd.none )
        , subscriptions = \_ -> Sub.none
        , onUrlRequest = Request
        , onUrlChange = \_ -> Changed
        , view =
            \seen ->
                { title = "links"
                , body =
                    [ div []
                        [ link "a" []
                        , link "b" [ target "_self" ]
                        , link "c" [ target "_SELF" ]
                        , link "d" [ target "_blank" ]
                        , link "e" [ target "other" ]
                        ]
                    , p [] [ text (String.join " " seen) ]
                    ]
                }
        }
