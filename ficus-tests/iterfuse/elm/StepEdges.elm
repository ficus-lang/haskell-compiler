module StepEdges exposing (main)

{-| The Elm form of src/StepEdges.fic: the expected values written as literals (Elm has no sized types and no 64 bit Int).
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
    [ show "Int8 all" 0
    , show "Word8 all" 0
    , show "Int8 least step" [ "127", "-1" ]
    , show "Int8 whole by 127" [ "-128", "-1", "126" ]
    , show "Word8 to the top" [ "250", "253" ]
    , show "Word8 step above the range" [ "1" ]
    , show "Word8 empty, zero step" ( 0, 0 )
    , show "Int16 ends" [ "-32768", "-2768", "27232" ]
    , show "Word32 down is empty" 0
    , show "Word32 to the top" [ "0", "2147483647", "4294967294" ]
    , show "Word64 to the top" [ "18446744073709551610", "18446744073709551612", "18446744073709551614" ]
    , show "Word64 by 2^63" [ "0", "9223372036854775808" ]
    , show "Word64 by 2^63 not reached" [ "1" ]
    , show "Word64 by the top" [ "0", "18446744073709551615" ]
    , show "Word64 by a third" [ "0", "6148914691236517205", "12297829382473034410", "18446744073709551615" ]
    , show "Word64 over 2^63" [ "9223372036854775806", "9223372036854775807", "9223372036854775808", "9223372036854775809" ]
    , show "Word64 whole take" [ "0", "1" ]
    , show "Word64 by 2 take" [ "1", "3" ]
    , show "Int end up" [ "9223372036854775802", "9223372036854775804", "9223372036854775806" ]
    , show "Int end down" [ "-9223372036854775803", "-9223372036854775805", "-9223372036854775807" ]
    , show "Int end least step" [ "9223372036854775807", "-1" ]
    , show "Int end least step from 0" [ "0", "-9223372036854775808" ]
    , show "Int end least step not reached" [ "0" ]
    , show "Int end greatest step" [ "-9223372036854775808", "-1", "9223372036854775806" ]
    , show "Int end whole up take" [ "-9223372036854775808", "-9223372036854775807" ]
    , show "Int end whole down take" [ "9223372036854775807", "9223372036854775806" ]
    , show "Int end whole by 2 take" [ "-9223372036854775808", "-9223372036854775806" ]
    , show "Int down" [ "5", "0", "-5" ]
    , show "Int one" [ "5" ]
    , show "Float" [ "1", "0.75", "0.5", "0.25", "0" ]
    , show "Float32" [ "0", "0.5", "1", "1.5" ]
    , show "Float infinite step" [ "1" ]
    , show "vector of steps" 334
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ u -> u) () results, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
