module Arity exposing (main)

-- CLOSURE-N: functions of 10, 12 and 16 parameters as values, partial application at several splits,
-- over-application, captured variables, shared partial applications, mixed argument classes (Int, Float,
-- String, a record (a struct), a custom type, a list).


type Shape
    = Circle Float
    | Rect Float Float


type alias P =
    { x : Int, y : Int }


f10 : Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int
f10 a b c d e f g h i j =
    a + 2 * b + 3 * c + 4 * d + 5 * e + 6 * f + 7 * g + 8 * h + 9 * i + 10 * j


f12 : String -> Int -> Float -> P -> Shape -> List Int -> String -> Int -> Float -> P -> Shape -> String -> String
f12 s1 i1 x1 p1 sh1 l s2 i2 x2 p2 sh2 s3 =
    String.join ","
        [ s1
        , String.fromInt i1
        , String.fromFloat x1
        , String.fromInt (p1.x + p1.y)
        , shape sh1
        , String.fromInt (List.sum l)
        , s2
        , String.fromInt i2
        , String.fromFloat x2
        , String.fromInt (p2.x * p2.y)
        , shape sh2
        , s3
        ]


f16 : Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> List Int
f16 a b c d e f g h i j k l m n o p =
    [ a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p ]


shape : Shape -> String
shape s =
    case s of
        Circle r ->
            "C" ++ String.fromFloat r

        Rect w h ->
            "R" ++ String.fromFloat w ++ "x" ++ String.fromFloat h


-- returns a function: called with 11 arguments (over-application)
adder10 : Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> (Int -> Int)
adder10 a b c d e f g h i j =
    \k -> a + b + c + d + e + f + g + h + i + j + k


type T10
    = T10 Int String Int String Int String Int String Int String


t10Show : T10 -> String
t10Show (T10 a b c d e f g h i j) =
    String.join "" [ String.fromInt a, b, String.fromInt c, d, String.fromInt e, f, String.fromInt g, h, String.fromInt i, j ]


apply10 : (Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> r) -> r
apply10 fn =
    fn 1 2 3 4 5 6 7 8 9 10


apply12 : (String -> Int -> Float -> P -> Shape -> List Int -> String -> Int -> Float -> P -> Shape -> String -> r) -> r
apply12 fn =
    fn "a" 1 1.5 { x = 2, y = 3 } (Circle 2.5) [ 1, 2, 3 ] "b" 4 0.25 { x = 5, y = 6 } (Rect 1 2) "c"


apply16 : (Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> r) -> r
apply16 fn =
    fn 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16


-- a lambda of 10 parameters that captures variables
captured : Int -> String -> (Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> String)
captured k s =
    \a b c d e f g h i j -> s ++ String.fromInt (k * (a + b + c + d + e + f + g + h + i + j))


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    p1 =
                        f12 "x"

                    p3 =
                        f12 "x" 7 2.5

                    p8 =
                        f12 "x" 7 2.5 { x = 1, y = 1 } (Circle 1) [ 4, 5 ] "y" 8

                    p9 =
                        p8 0.5

                    p10 =
                        p9 { x = 3, y = 4 }

                    p11 =
                        p10 (Rect 3 4)

                    g9 =
                        f16 1 2 3 4 5 6 7 8 9

                    g13 =
                        g9 10 11 12 13

                    h =
                        captured 3 "cap"

                    h5 =
                        h 1 2 3 4 5

                    _ =
                        Debug.log "f10 direct" (f10 1 2 3 4 5 6 7 8 9 10)

                    _ =
                        Debug.log "f10 value" (apply10 f10)

                    _ =
                        Debug.log "f10 splits" (List.map (\pa -> pa 9 10) [ f10 1 2 3 4 5 6 7 8, f10 8 7 6 5 4 3 2 1 ])

                    _ =
                        Debug.log "f10 one by one" (f10 1 |> (\fn -> fn 2) |> (\fn -> fn 3) |> (\fn -> fn 4 5 6 7 8) |> (\fn -> fn 9) |> (\fn -> fn 10))

                    _ =
                        Debug.log "f12 value" (apply12 f12)

                    _ =
                        Debug.log "f12 p1" (p1 1 2.0 { x = 0, y = 0 } (Circle 0) [] "s" 2 3.0 { x = 1, y = 2 } (Rect 1 1) "end")

                    _ =
                        Debug.log "f12 p3" (p3 { x = 0, y = 9 } (Circle 0.5) [ 9 ] "s" 2 3.0 { x = 1, y = 2 } (Rect 1 1) "end")

                    _ =
                        Debug.log "f12 p8 shared" ( p8 1.25 { x = 2, y = 2 } (Circle 3) "one", p8 2.25 { x = 3, y = 3 } (Circle 4) "two" )

                    _ =
                        Debug.log "f12 p9 p10" ( p9 { x = 9, y = 9 } (Circle 9) "nine", p10 (Circle 10) "ten" )

                    _ =
                        Debug.log "f12 p11 map" (List.map p11 [ "a", "b", "c" ])

                    _ =
                        Debug.log "f16 value" (apply16 f16)

                    _ =
                        Debug.log "f16 g9 g13" ( g9 10 11 12 13 14 15 16, g13 14 15 16, List.map (g13 0 0) [ 1, 2 ] )

                    _ =
                        Debug.log "f16 splits" (List.map (\k -> List.sum (apply16 (\a b c d e f g hh i j kk l m n o pp -> f16 a b c d e f g hh i j kk l m n o (pp * k)))) [ 1, 2, 3 ])

                    _ =
                        Debug.log "over" ( adder10 1 1 1 1 1 1 1 1 1 1 5, apply10 adder10 100 )

                    _ =
                        Debug.log "over value" (List.map (\fn -> fn 1 2 3 4 5 6 7 8 9 10 11) [ adder10 ])

                    _ =
                        Debug.log "ctor" (List.map t10Show (List.map (\fn -> fn "j") [ T10 1 "a" 2 "b" 3 "c" 4 "d" 5, T10 6 "e" 7 "f" 8 "g" 9 "h" 0 ]))

                    _ =
                        Debug.log "captured" ( apply10 h, h5 6 7 8 9 10, h5 1 1 1 1 1 )
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
