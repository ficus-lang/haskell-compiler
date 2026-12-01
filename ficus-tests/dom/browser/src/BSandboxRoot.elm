module BSandboxRoot exposing (main)

-- a sandbox whose view's root is not a div: the root is redrawn (replaced) at init

import Browser
import Html exposing (Html, section, text)
import Html.Attributes exposing (id)


main : Program () Int ()
main =
    Browser.sandbox { init = 7, update = \_ m -> m, view = \m -> section [ id "s" ] [ text (String.fromInt m) ] }
