module Helper exposing (main)

import Html exposing (Html)


main : Html msg
main =
    Html.text (Debug.log "auxMain" (String.repeat 2 "ab"))
