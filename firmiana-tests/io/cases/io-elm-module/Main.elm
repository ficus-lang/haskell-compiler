module Main exposing (main)

-- IO-a: Console is a Firmiana module: a .elm module that imports it gets elm0193's report (MODULE NOT FOUND)

import Console
import Platform


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
