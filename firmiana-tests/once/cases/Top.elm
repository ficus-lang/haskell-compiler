module Main exposing (main)

import Html exposing (text)


top =
    Debug.log "top" 2


empty =
    Debug.log "empty" []


other =
    Debug.log "other" "o"


main =
    let
        _ =
            Debug.log "use1" ( top + List.length [], 1 :: empty, other )

        _ =
            Debug.log "use2" ( top + 0.5, "a" :: empty )
    in
    text "done"
