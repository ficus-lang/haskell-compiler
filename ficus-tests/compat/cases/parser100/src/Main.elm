module Main exposing (main)

-- COMPAT-a C1: elm/parser 1.0.0 does not expose Parser.Advanced, which the parser overlay imports.

import Parser exposing ((|.), (|=), Parser)


pair : Parser ( Int, Int )
pair =
    Parser.succeed Tuple.pair
        |. Parser.symbol "("
        |= Parser.int
        |. Parser.multiComment "{-" "-}" Parser.Nestable
        |. Parser.symbol ","
        |= Parser.int
        |. Parser.symbol ")"


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "ok" (Result.toMaybe (Parser.run pair "(12{- a {- b -} -},34)"))

                    _ =
                        Debug.log "bad" (Result.toMaybe (Parser.run pair "(12;3)"))
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
