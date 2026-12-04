module Main exposing (main)

import A


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "even" ( A.isEven 10, A.isOdd 7, A.isEven (String.length "abc") )

                    _ =
                        Debug.log "pairs" ( A.pairUp [ "a", "b", "c" ], A.pairUp [ 1.5, 2.5 ] )
                in
                ( (), Cmd.none )
        , update = \_ _ -> ( (), Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
