module Numeric exposing (main)

{-| The Elm form of src/Numeric.fic: the expected values written with Int, Float and String.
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
    [ show "Int8 low"
        (List.map String.fromInt (List.range 3 6))
    , show "Int8 empty"
        ([])
    , show "Int8 at maxValue"
        ([ "125", "126", "127" ])
    , show "Int8 by 2 to maxValue"
        ([ "125", "127" ])
    , show "Int8 down"
        ([ "2", "-1", "-4" ])
    , show "Int8 down to minValue"
        ([ "-126", "-127", "-128" ])
    , show "Int16 low"
        (List.map String.fromInt (List.range 3 6))
    , show "Int16 empty"
        ([])
    , show "Int16 at maxValue"
        ([ "32765", "32766", "32767" ])
    , show "Int16 by 2 to maxValue"
        ([ "32765", "32767" ])
    , show "Int16 down"
        ([ "2", "-1", "-4" ])
    , show "Int16 down to minValue"
        ([ "-32766", "-32767", "-32768" ])
    , show "Int32 low"
        (List.map String.fromInt (List.range 3 6))
    , show "Int32 empty"
        ([])
    , show "Int32 at maxValue"
        ([ "2147483645", "2147483646", "2147483647" ])
    , show "Int32 by 2 to maxValue"
        ([ "2147483645", "2147483647" ])
    , show "Int32 down"
        ([ "2", "-1", "-4" ])
    , show "Int32 down to minValue"
        ([ "-2147483646", "-2147483647", "-2147483648" ])
    , show "Int64 low"
        (List.map String.fromInt (List.range 3 6))
    , show "Int64 empty"
        ([])
    , show "Int64 at maxValue"
        ([ "9223372036854775805", "9223372036854775806", "9223372036854775807" ])
    , show "Int64 by 2 to maxValue"
        ([ "9223372036854775805", "9223372036854775807" ])
    , show "Int64 down"
        ([ "2", "-1", "-4" ])
    , show "Int64 down to minValue"
        ([ "-9223372036854775806", "-9223372036854775807", "-9223372036854775808" ])
    , show "Word8 low"
        (List.map String.fromInt (List.range 3 6))
    , show "Word8 empty"
        ([])
    , show "Word8 at maxValue"
        ([ "253", "254", "255" ])
    , show "Word8 by 2 to maxValue"
        ([ "253", "255" ])
    , show "Word8 from minValue"
        (List.map String.fromInt (List.range 0 2))
    , show "Word16 low"
        (List.map String.fromInt (List.range 3 6))
    , show "Word16 empty"
        ([])
    , show "Word16 at maxValue"
        ([ "65533", "65534", "65535" ])
    , show "Word16 by 2 to maxValue"
        ([ "65533", "65535" ])
    , show "Word16 from minValue"
        (List.map String.fromInt (List.range 0 2))
    , show "Word32 low"
        (List.map String.fromInt (List.range 3 6))
    , show "Word32 empty"
        ([])
    , show "Word32 at maxValue"
        ([ "4294967293", "4294967294", "4294967295" ])
    , show "Word32 by 2 to maxValue"
        ([ "4294967293", "4294967295" ])
    , show "Word32 from minValue"
        (List.map String.fromInt (List.range 0 2))
    , show "Word64 low"
        (List.map String.fromInt (List.range 3 6))
    , show "Word64 empty"
        ([])
    , show "Word64 at maxValue"
        ([ "18446744073709551613", "18446744073709551614", "18446744073709551615" ])
    , show "Word64 by 2 to maxValue"
        ([ "18446744073709551613", "18446744073709551615" ])
    , show "Word64 from minValue"
        (List.map String.fromInt (List.range 0 2))
    , show "Int8 whole"
        (256)
    , show "Word8 whole"
        (True)
    , show "Int8 by 100"
        ([ -128, -28, 72 ])
    , show "Word8 sum wraps"
        (modBy 256 5050)
    , show "Word8 until"
        ([ 253, 254 ])
    , show "Float32"
        (List.map String.fromFloat [ 0.5, 1.5, 2.5 ])
    , show "Float32 by"
        (List.map String.fromFloat [ 1, 0.75, 0.5, 0.25, 0 ])
    , show "Float digits"
        (List.map (\i -> 0.1 + toFloat i * 0.1) (List.range 0 4) |> List.filter (\x -> x <= 0.5))
    , show "Float fraction"
        ([ 0.1, 0.1 + 1, 0.1 + 2 ])
    , show "Float stalls"
        (1)
    , show "Float NaN"
        (( [], True, 0 ))
    , show "vector"
        ([ 1, 4, 9, 16, 25 ])
    , show "vector filtered"
        ([ 8, 9, 10 ])
    , show "vector sized hint"
        (( 3, [ 1, 2, 3 ] ))
    , show "vector of strings"
        ([ "4", "5" ])
    , show "vector empty"
        (( 0, 0 ))
    ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\_ m -> m) () results, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
