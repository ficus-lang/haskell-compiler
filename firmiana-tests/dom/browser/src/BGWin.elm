module BGWin exposing (main)

-- DOM-d: Browser.Events on the window and the document's visibility: onResize (target.innerWidth and innerHeight: the snapshot grows
-- through the window object), onVisibilityChange (target.hidden), a resize while the subscription is off.

import Browser
import Browser.Events as E
import Html exposing (..)


type Msg
    = Resized Int Int
    | Vis E.Visibility


main : Program () (List String) Msg
main =
    Browser.element
        { init = \_ -> ( [], Cmd.none )
        , update =
            \msg m ->
                case msg of
                    Resized w h -> ( ("size " ++ String.fromInt w ++ "x" ++ String.fromInt h) :: m, Cmd.none )
                    Vis E.Hidden -> ( "hidden" :: m, Cmd.none )
                    Vis E.Visible -> ( "visible" :: m, Cmd.none )
        , view = \m -> ul [] (List.map (\s -> li [] [ text s ]) (List.reverse m))
        , subscriptions =
            \m ->
                Sub.batch
                    [ if List.length m < 3 || List.length m > 4 then E.onResize Resized else Sub.none
                    , E.onVisibilityChange Vis
                    ]
        }
