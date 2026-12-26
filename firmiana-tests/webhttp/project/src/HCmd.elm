module HCmd exposing (main)

{-| FIX-dist (DIST-AUDIT P03): an Http program with no flags, built as a WASM command (run.py "command"): no browser host. -}

import Http
import Json.Decode as D


type Msg
    = Got (Result Http.Error String)


main : Program () () Msg
main =
    Platform.worker
        { init = \_ -> ( (), Http.get { url = "/x.json", expect = Http.expectJson Got (D.field "a" D.string) } )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
