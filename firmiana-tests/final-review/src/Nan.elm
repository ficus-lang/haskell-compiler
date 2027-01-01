module Nan exposing (main)

-- CTE-COST, H22-3 and the NaN comparisons: a value known at compile time and the same one made at run time (from `n`) are equal


type alias P =
    { x : Float, y : Float }


f : Float -> Float -> List Bool
f a b =
    [ a == b, a /= b, a < b, a > b, a <= b, a >= b, not (a < b), not (a >= b), isNaN a, isInfinite b ]


g : Float -> Float -> List String
g a b =
    [ if a < b then "lt" else "ge", if a >= b then "ge" else "lt", if not (a == b) then "ne" else "eq", if a < b || a == b then "le" else "gt", Debug.toString (compare a b), String.fromFloat (max a b), String.fromFloat (min a b), String.fromFloat (clamp a b 1), String.fromFloat (abs a), String.fromFloat (negate b), String.fromFloat (a / b), String.fromFloat (a * b), String.fromFloat (a ^ b), String.fromFloat (sqrt a), String.fromInt (if isNaN a || isInfinite a then 0 else round a), String.fromInt (if isNaN a || isInfinite a then 0 else floor a), Debug.toString (P a b == P a b), Debug.toString ([ a ] == [ a ]), Debug.toString (compare ( a, 1 ) ( b, 2 )), Debug.toString (Just a == Just b) ]


i : Int -> Int -> List Int
i a b =
    [ a // b, modBy b a, remainderBy b a, a * b, a - b, a ^ 2, negate a, abs a, clamp 0 9 a, a // 7, modBy 8 a, remainderBy 8 a, modBy -7 a, a // -8 ]


s : Int -> Float -> String -> List String
s a b c =
    [ String.fromInt a, String.fromFloat b, c ++ c, String.slice 1 -1 c, String.reverse c, String.toUpper c, String.padLeft 7 'é' c, Debug.toString (String.toInt c), Debug.toString (String.toFloat c), String.fromInt (String.length c), Debug.toString (String.uncons c), Debug.toString (String.split "b" c), Debug.toString (compare c "é"), Debug.toString (String.toList c), Debug.toString c ]


log : String -> a -> a
log =
    Debug.log


run : Int -> ()
run n =
    let
        z =
            toFloat (n - 1)

        nan =
            z / z

        inf =
            1 / z

        h =
            toFloat n * 0.1

        known =
            ( [ f (0 / 0) 1, f 1 (0 / 0), f (0 / 0) (0 / 0), f (1 / 0) (-1 / 0), f -0.0 0, f 0.1 0.30000000000000004 ], [ g (0 / 0) 1, g 1 (0 / 0), g (1 / 0) (-1 / 0), g -0.0 0, g 0.1 1.0e21, g 2.5 -3.5 ] )

        made =
            ( [ f nan h, f h nan, f nan nan, f inf -inf, f -z z, f h (h * 3) ], [ g nan (h * 10), g (h * 10) nan, g inf -inf, g -z z, g h (h * 1.0e22), g (h * 25) (h * -35) ] )

        _ =
            log "known" known

        _ =
            log "made" made

        _ =
            log "ints" ( [ i 7 -2, i -7 2, i -94906265 3, i 0 5 ], [ i (7 * n) (-2 * n), i (-7 * n) (2 * n), i (-94906265 * n) (3 * n), i (n - 1) (5 * n) ] )

        _ =
            log "text" ( [ s 5 1.5 "a😀b", s -1 1.0e-7 "", s 0 1.2345678901234568e20 " 12", s 1 0.1 "-0" ], [ s (5 * n) (h * 15) (String.fromChar 'a' ++ "😀b"), s -n (h * 1.0e-6) (String.repeat (n - 1) "x"), s (n - 1) 1.2345678901234568e20 (" " ++ String.fromInt (12 * n)), s n h ("-" ++ String.fromInt (n - 1)) ] )
    in
    ()


main : Program () () ()
main =
    Platform.worker { init = \_ -> ( run 1, Cmd.none ), update = \_ m -> ( m, Cmd.none ), subscriptions = \_ -> Sub.none }
