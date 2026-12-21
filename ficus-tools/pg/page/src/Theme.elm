module Theme exposing (view)

{-| PG-4: the theme control. The choice ("system", "light" or "dark") is applied and stored by the script in the head of
index.html (window.ficTheme), so that the first paint has it; this is only the menu.
-}

import Html exposing (Html, label, option, select, text)
import Html.Attributes exposing (class, id, selected, title, value)
import Html.Events exposing (onInput)


view : String -> (String -> msg) -> Html msg
view choice pick =
    label [ class "theme", title "System follows the operating system's light or dark setting" ]
        [ text "Theme "
        , select [ id "theme", onInput pick ]
            (List.map (\( v, t ) -> option [ value v, selected (v == choice) ] [ text t ])
                [ ( "system", "System" ), ( "light", "Light" ), ( "dark", "Dark" ) ]
            )
        ]
