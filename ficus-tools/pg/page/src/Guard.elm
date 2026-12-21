module Guard exposing (banner)

{-| PG-4: the two-tab guard's banner. The lock itself is js/guard.mjs; a locked page is read-only (Main.elm).
-}

import Html exposing (Html, button, div, text)
import Html.Attributes exposing (class, id)
import Html.Events exposing (onClick)


banner : Bool -> msg -> Html msg
banner locked editHere =
    if locked then
        div [ id "tab-banner", class "banner" ]
            [ text "This project is open in another tab. It is read-only here. "
            , button [ id "edit-here", onClick editHere ] [ text "Edit here" ]
            ]

    else
        text ""
