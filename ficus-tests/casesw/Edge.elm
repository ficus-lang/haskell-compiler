module Edge exposing (main)

-- CASE-sw edge cases: first-match order when a case becomes a switch on the tag


type Shape
    = Dot
    | Line Int
    | Box (Maybe Int) Int
    | Poly (List Int)
    | Tri Int Int Int


type Color
    = Red
    | Green
    | Blue
    | Cyan
    | Black



-- sub-pattern tests that fail fall to the wildcard (goto), the same constructor in two places (non-adjacent)


f1 : Shape -> Int
f1 s =
    case s of
        Box (Just 0) w ->
            w

        Line 3 ->
            30

        Box (Just x) 1 ->
            x + 100

        Line n ->
            n

        Poly [ a ] ->
            a * 7

        _ ->
            -1



-- a variable catch-all and an alias at the top


f2 : Shape -> String
f2 s =
    case s of
        (Tri a b c) as t ->
            "tri " ++ String.fromInt (a + b + c) ++ " " ++ f2b t

        Dot ->
            "dot"

        Poly (x :: _) ->
            "poly " ++ String.fromInt x

        other ->
            "other " ++ f2b other


f2b : Shape -> String
f2b s =
    case s of
        Dot ->
            "D"

        Line _ ->
            "L"

        Box _ _ ->
            "B"

        Poly _ ->
            "P"

        Tri _ _ _ ->
            "T"



-- no catch-all; the last branch of a constructor has a sub-pattern test (exhaustive only together)


f3 : Shape -> Int
f3 s =
    case s of
        Box Nothing w ->
            w

        Box (Just v) w ->
            v * w

        Tri 0 _ _ ->
            0

        Tri a b c ->
            a * b * c

        Poly [] ->
            1

        Poly (_ :: rest) ->
            2 + List.length rest

        Line n ->
            n

        Dot ->
            9



-- an enum scrutinee, used as a value inside an expression


f4 : Color -> Int -> Int
f4 c k =
    10
        * (case c of
            Red ->
                k

            Green ->
                k + 1

            Blue ->
                k + 2

            _ ->
                k + 3
          )



-- a case in a tail-recursive loop, nested in a case


loop : List Shape -> Int -> Int
loop xs acc =
    case xs of
        [] ->
            acc

        s :: rest ->
            case s of
                Dot ->
                    loop rest (acc + 1)

                Line n ->
                    loop rest (acc + n)

                Box (Just m) _ ->
                    case m of
                        0 ->
                            loop rest acc

                        _ ->
                            loop rest (acc + m)

                Tri a _ _ ->
                    loop rest (acc - a)

                _ ->
                    loop rest (acc * 2)



-- an enum case with a nested custom case in a branch


f5 : Color -> Shape -> String
f5 c s =
    case c of
        Black ->
            "k"

        Cyan ->
            case s of
                Dot ->
                    "c."

                Line _ ->
                    "c-"

                Tri _ _ _ ->
                    "c^"

                _ ->
                    "c?"

        Red ->
            "r"

        Green ->
            "g"

        Blue ->
            "b"


shapes : List Shape
shapes =
    [ Dot, Line 3, Line 4, Box (Just 0) 5, Box (Just 2) 1, Box (Just 2) 2, Box Nothing 6, Poly [ 4 ], Poly [], Poly [ 1, 2, 3 ], Tri 0 2 3, Tri 1 2 3 ]


colors : List Color
colors =
    [ Red, Green, Blue, Cyan, Black ]


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "f1" (List.map f1 shapes)

                    _ =
                        Debug.log "f2" (List.map f2 shapes)

                    _ =
                        Debug.log "f3" (List.map f3 shapes)

                    _ =
                        Debug.log "f4" (List.map (\c -> f4 c 5) colors)

                    _ =
                        Debug.log "loop" (loop shapes 0)

                    _ =
                        Debug.log "f5" (List.concatMap (\c -> List.map (f5 c) shapes) colors)
                in
                ( (), Cmd.none )
        , update = \_ _ -> ( (), Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
