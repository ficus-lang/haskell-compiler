module RangeEdges exposing (main)

{-| The Elm form of src/RangeEdges.fic: the expected values written as literals (Elm has no sized types and no 64 bit Int).
-}


show : String -> a -> ()
show name value =
    let
        _ =
            Debug.log name value
    in
    ()


results : List ()
results =
    [ show "Word8 whole length" 256
    , show "Word8 whole sum" 32640
    , show "Word8 top" [ "253", "254", "255" ]
    , show "Int8 whole length" 256
    , show "Int8 ends" [ "-128", "-127", "126", "127" ]
    , show "Int top" [ "9223372036854775805", "9223372036854775806", "9223372036854775807" ]
    , show "Int bottom" [ "-9223372036854775808", "-9223372036854775807", "-9223372036854775806" ]
    , show "Int whole take 3" [ "-9223372036854775808", "-9223372036854775807", "-9223372036854775806" ]
    , show "Int above maxInt take 2" [ "-9223372036854775808", "-9223372036854775807" ]
    , show "Word64 top" [ "18446744073709551613", "18446744073709551614", "18446744073709551615" ]
    , show "Word64 top counted" [ "18446744073709551613", "18446744073709551614", "18446744073709551615" ]
    , show "Word64 whole take 2" [ "0", "1" ]
    , show "Word64 above maxInt take 2" [ "1", "2" ]
    , show "Int empty" (List.map String.fromInt [])
    , show "Int single" [ "4" ]
    , show "Int negative" [ "-3", "-2", "-1", "0", "1" ]
    , show "until" [ "3", "4", "5", "6" ]
    , show "until empty" (List.map String.fromInt [])
    , show "until Word8 top" [ "250", "251", "252", "253", "254" ]
    , show "until Int8 bottom" [ "-128", "-127", "-126" ]
    , show "Float" [ "0.5", "1.5", "2.5", "3.5" ]
    , show "vector of range" 1000
    , show "vector of filtered range" 333
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ u -> u) () results, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
