module Wide exposing (main)

-- CLOSURE-N: closures of three and four chunks (20 = 9 + 9 + 2, 27 = 9 + 9 + 9 parameters), String arguments (counted
-- references copied from one rest object to the next), a shared partial application at each chunk boundary.


s20 : String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String
s20 a0 a1 a2 a3 a4 a5 a6 a7 a8 a9 a10 a11 a12 a13 a14 a15 a16 a17 a18 a19 =
    String.concat [ a0, a1, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11, a12, a13, a14, a15, a16, a17, a18, a19 ]


i27 : Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int -> Int
i27 b0 b1 b2 b3 b4 b5 b6 b7 b8 b9 b10 b11 b12 b13 b14 b15 b16 b17 b18 b19 b20 b21 b22 b23 b24 b25 b26 =
    1 * b0 + 2 * b1 + 3 * b2 + 4 * b3 + 5 * b4 + 6 * b5 + 7 * b6 + 8 * b7 + 9 * b8 + 10 * b9 + 11 * b10 + 12 * b11 + 13 * b12 + 14 * b13 + 15 * b14 + 16 * b15 + 17 * b16 + 18 * b17 + 19 * b18 + 20 * b19 + 21 * b20 + 22 * b21 + 23 * b22 + 24 * b23 + 25 * b24 + 26 * b25 + 27 * b26


apply20 : (String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> String -> r) -> r
apply20 fn =
    fn "a" "b" "c" "d" "e" "f" "g" "h" "i" "j" "k" "l" "m" "n" "o" "p" "q" "r" "s" "t"


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    q8 =
                        s20 "A" "B" "C" "D" "E" "F" "G" "H"

                    q9 =
                        q8 "I"

                    q10 =
                        q9 "J"

                    q18 =
                        q10 "K" "L" "M" "N" "O" "P" "Q" "R"

                    q19 =
                        q18 "x"

                    n9 =
                        i27 0 1 2 3 4 5 6 7 8

                    n18 =
                        n9 9 10 11 12 13 14 15 16 17

                    n20 =
                        n18 18 19

                    _ =
                        Debug.log "s20 value" (apply20 s20)

                    _ =
                        Debug.log "s20 shared q9" ( q9 "0" "1" "2" "3" "4" "5" "6" "7" "8" "9" "10", q9 "20" "21" "22" "23" "24" "25" "26" "27" "28" "29" "30" )

                    _ =
                        Debug.log "s20 shared q18" ( q18 "y" "z", q18 "1" "2", List.map q19 [ "p", "q" ] )

                    _ =
                        Debug.log "s20 lambda" (apply20 (\c0 c1 c2 c3 c4 c5 c6 c7 c8 c9 c10 c11 c12 c13 c14 c15 c16 c17 c18 c19 -> s20 c19 c18 c17 c16 c15 c14 c13 c12 c11 c10 c9 c8 c7 c6 c5 c4 c3 c2 c1 c0))

                    _ =
                        Debug.log "i27 direct" (i27 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26)

                    _ =
                        Debug.log "i27 chunks" ( n18 18 19 20 21 22 23 24 25 26, n20 20 21 22 23 24 25 26, n20 0 0 0 0 0 0 0 )

                    _ =
                        Debug.log "i27 one by one" ((\fn -> fn 0) ((\fn -> fn 1 2) ((\fn -> fn 3 4 5 6) n20)))
                    fs20 =
                        [ s20, \c0 c1 c2 c3 c4 c5 c6 c7 c8 c9 c10 c11 c12 c13 c14 c15 c16 c17 c18 c19 -> s20 c19 c18 c17 c16 c15 c14 c13 c12 c11 c10 c9 c8 c7 c6 c5 c4 c3 c2 c1 c0 ]

                    is27 =
                        [ i27, \b0 b1 b2 b3 b4 b5 b6 b7 b8 b9 b10 b11 b12 b13 b14 b15 b16 b17 b18 b19 b20 b21 b22 b23 b24 b25 b26 -> i27 b26 b25 b24 b23 b22 b21 b20 b19 b18 b17 b16 b15 b14 b13 b12 b11 b10 b9 b8 b7 b6 b5 b4 b3 b2 b1 b0 ]

                    _ =
                        Debug.log "list s20" (List.map apply20 fs20)

                    _ =
                        Debug.log "list s20 partial" (List.map (\fn -> fn "a" "b" "c" "d" "e" "f" "g" "h" "i" "j") fs20 |> List.map (\p -> ( p "k" "l" "m" "n" "o" "p" "q" "r" "s" "t", p "a" "b" "c" "d" "e" "f" "g" "h" "i" "j" )))

                    _ =
                        Debug.log "list s20 steps" (List.map (\fn -> fn "a" "b" "c" "d" "e" "f" "g" "h" "i") fs20 |> List.map (\p -> p "j" "k" "l" "m" "n" "o" "p" "q" "r") |> List.concatMap (\p -> [ p "x" "y", p "1" "2" ]))

                    _ =
                        Debug.log "list i27" (List.map (\fn -> fn 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26) is27)

                    _ =
                        Debug.log "list i27 steps" (List.map (\fn -> fn 0 1 2 3 4 5 6 7 8) is27 |> List.map (\a -> ( a 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26, a 9 10 11 12 13 14 15 16 17 |> (\b -> ( b 18 19 20 21 22 23 24 25 26, b 36 38 40 42 44 46 48 50 52 )) )))

                    _ =
                        Debug.log "list i27 over" (List.map (\fn -> fn 0 1 2 3 4 5 6 7 8 9 10 11 12) is27 |> List.map (\a -> a 39 42 45 48 51 54 57 60 63 66 69 72 75 78))
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
