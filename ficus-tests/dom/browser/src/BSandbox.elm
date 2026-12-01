module BSandbox exposing (main)

-- a sandbox: one draw at init, from the virtualized <div id="root"></div> (the id goes, a class comes)

import Browser
import Html exposing (Html, div, li, text, ul)
import Html.Attributes exposing (class, title)


type alias Model =
    { items : List String, title : String }


main : Program () Model ()
main =
    Browser.sandbox { init = { items = [ "a", "b", "c" ], title = "t" }, update = \_ m -> m, view = view }


view : Model -> Html ()
view m =
    div [ class "app", title m.title ] [ text "list", ul [] (List.map (\i -> li [] [ text i ]) m.items) ]
