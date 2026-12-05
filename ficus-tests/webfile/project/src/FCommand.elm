module FCommand exposing (main)

{-| ERR-1: elm/file in a command (--output=NAME.wasm: no reactor, no shim), as a program that only reaches File.decoder through
a package (mpizenberg/elm-pointer-events). It must link and run.
-}

import File exposing (File)
import File.Select as Select
import Json.Decode as Decode


main : Program () () (Maybe File)
main =
    Platform.worker
        { init =
            \() ->
                let
                    _ =
                        Debug.log "decoded" (Result.toMaybe (Decode.decodeString File.decoder "{}") |> Maybe.map File.name)
                in
                ( (), Cmd.none )
        , update =
            \msg model ->
                case msg of
                    Just _ ->
                        ( model, Cmd.none )

                    Nothing ->
                        ( model, Select.file [] Just )
        , subscriptions = \_ -> Sub.none
        }
