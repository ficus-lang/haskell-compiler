module Script exposing (main)

import Html


main : Html.Html msg
main =
    Html.div []
        [ Html.p [] [ Html.text "</script><script>alert(1)</script>" ]
        , Html.p [] [ Html.text "<!--<script> </SCRIPT > <\\/script> a<b" ]
        ]
