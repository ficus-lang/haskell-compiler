module SameSibling exposing (main)

{-| FIX-samename: one pattern variable name in several `case` expressions on known constructors next to each other. `--rc` made `let`s of
the pattern variables and declared them twice in one C block.
-}


type Shape
    = Dot
    | Circle { name : String, size : Int }
    | Square { name : String, corner : Bool }


type Step
    = Pair Int Int
    | Word String Int
    | Both String String
    | None


differentTypes : String
differentTypes =
    (case Circle { name = "c", size = 1 } of
        Circle r ->
            r.name

        Square r ->
            r.name

        Dot ->
            ""
    )
        ++ (case Square { name = "s", corner = True } of
                Circle r ->
                    r.name

                Square r ->
                    r.name

                Dot ->
                    ""
           )


sameType : String -> String -> String
sameType a b =
    (case Word a 2 of
        Word r n ->
            r ++ String.fromInt n

        _ ->
            ""
    )
        ++ (case Word (b ++ a) 3 of
                Word r n ->
                    r ++ String.fromInt (n + 1)

                _ ->
                    ""
           )
        ++ (case Pair 4 5 of
                Pair r n ->
                    String.fromInt (r * n)

                _ ->
                    ""
           )


inCall : Int -> List String
inCall a =
    [ case Pair a (a + 1) of
        Pair r s ->
            String.fromInt (r * 10 + s)

        _ ->
            ""
    , case Both "x" "y" of
        Both s r ->
            r ++ s

        _ ->
            ""
    , case ( Just a, Word "t" a ) of
        ( Just r, Word s _ ) ->
            s ++ String.fromInt r

        _ ->
            ""
    ]


inLet : Int -> Int
inLet a =
    let
        one =
            case Pair a 2 of
                Pair r s ->
                    r + s

                _ ->
                    0

        two =
            case Pair one 3 of
                Pair s r ->
                    r * s

                _ ->
                    0
    in
    if
        (case Pair two one of
            Pair r s ->
                r > s

            _ ->
                False
        )
    then
        case Pair two one of
            Pair r s ->
                r - s

            _ ->
                0

    else
        case Pair one two of
            Pair r s ->
                r * 100 - s

            _ ->
                0


{-| both variables are captured by a function, so neither can simply get another name
-}
captured : List Int -> List String
captured l =
    (case Circle { name = "c", size = List.length l } of
        Circle r ->
            List.map (\x -> r.name ++ String.fromInt (r.size + x)) l

        _ ->
            []
    )
        ++ (case Square { name = "s", corner = List.isEmpty l } of
                Square r ->
                    List.map
                        (\x ->
                            if r.corner then
                                r.name

                            else
                                r.name ++ String.fromInt x
                        )
                        l

                _ ->
                    []
           )


{-| names that look like the ones the C generator makes
-}
madeNames : Int -> Int
madeNames a =
    (case Pair a 1 of
        Pair r r__2 ->
            r * 10 + r__2

        _ ->
            0
    )
        + (case Pair 2 a of
            Pair r__2 r ->
                (case Pair r__2 r of
                    Pair r__3 n ->
                        r__3 * 1000 + n * 100 + r

                    _ ->
                        0
                )
                    + r__2

            _ ->
                0
          )


{-| a tail recursive loop: the parameters are assigned in the body
-}
loop : Int -> Int -> Int
loop n acc =
    if n <= 0 then
        acc

    else
        loop
            (case Pair n 1 of
                Pair r s ->
                    r - s

                _ ->
                    0
            )
            (case Pair acc n of
                Pair r s ->
                    r * 2 + s

                _ ->
                    0
            )


lines : List String
lines =
    [ differentTypes, sameType "a" "b", String.fromInt (inLet 4), String.fromInt (inLet -9), String.fromInt (madeNames 7), String.fromInt (loop 9 1) ]
        ++ inCall 6
        ++ captured [ 1, 2 ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\line _ -> Debug.log "out" line |> always ()) () lines, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
