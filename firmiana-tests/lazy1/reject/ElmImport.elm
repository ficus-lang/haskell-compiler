module ElmImport exposing (main)

{-| LAZY-1 test 8: a .elm module does not see the core library's Lazy (Elm 0.19.3 has none): MODULE NOT FOUND, also to C. -}

import Lazy


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
