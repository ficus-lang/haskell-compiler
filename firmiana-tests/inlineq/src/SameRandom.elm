module SameRandom exposing (main)

{-| made by fuzz.py: Gen(396).module("SameRandom", 8, 4) -}


type W
    = A Int
    | B String
    | C { name : String, size : Int }
    | D { name : String, corner : Bool, more : List Int }
    | E Int String
    | F W2 Int
    | G


type W2
    = P Int Int
    | Q String { name : String, size : Int }
    | Z


wrap : Int -> W
wrap n =
    if n > 5 then
        A n

    else
        E n (String.fromInt n)


wrap2 : Maybe String -> W2
wrap2 m =
    case m of
        Just s ->
            Q s { name = s, size = 1 }

        Nothing ->
            Z


f0 : Int -> Maybe String -> W -> String
f0 a b c =
    (
    case
        (if (a) > 0 then
            (Z)
         else
            (wrap2 (Just "u")))
    of
        P x _ ->
            (
            case
                (Nothing)
            of
                Just t ->
                    ("f")

                _ ->
                    ("c")
            )

        _ ->
            ("f")
    )


f1 : Int -> Maybe String -> W -> String
f1 a b c =
    (String.concat (List.map (\x ->
        (String.concat (List.map (\t ->
            (
            case
                ((\y ->
                    (b))
                    (c))
            of
                Just _ ->
                    (
                    case
                        (P 1 2)
                    of
                        Z ->
                            (t)

                        _ ->
                            ("b")
                    )

                Nothing ->
                    (String.concat (List.map (\y ->
                        ("f"))
                        [ "1", ("c") ]))
            ))
            [ "1", ((\r ->
                (
                case
                    (Just 8)
                of
                    Nothing ->
                        (r)

                    Just n ->
                        (x)
                ))
                (
                case
                    (Nothing)
                of
                    Nothing ->
                        (x)

                    Just y ->
                        ("a")
                )) ])))
        [ "1", (String.fromInt (
            let
                n =
                    (modBy 97 ((a)
                        + 3 * (a)))
            in
                (
                case
                    (b)
                of
                    Nothing ->
                        (a)

                    Just y ->
                        (a)
                ))) ]))


f2 : Int -> Maybe String -> W -> String
f2 a b c =
    (
    let
        y =
            ((\s ->
                (
                case
                    (
                    case
                        (s)
                    of
                        B n ->
                            (b)

                        E _ t ->
                            (b)

                        C r ->
                            (b)

                        A r ->
                            (b)

                        D x ->
                            (Just "q")

                        G ->
                            (b)

                        _ ->
                            (Just "q")
                    )
                of
                    Just r ->
                        (
                        case
                            (Just 8)
                        of
                            Nothing ->
                                (r)

                            Just t ->
                                (r)
                        )

                    Nothing ->
                        (
                        case
                            (Just 8)
                        of
                            Nothing ->
                                ("a")

                            Just n ->
                                ("c")
                        )
                ))
                (A
                    (
                    case
                        ( (Just 8)
                        , (b)
                        )
                    of
                        ( (Just x), (Just r) ) ->
                            (x)

                        _ ->
                            (a)
                    )))
    in
        (
        case
            (Nothing)
        of
            Nothing ->
                (if (a) > 5 then
                    (if (a) > 0 then
                        (y)
                     else
                        (y))
                 else
                    (
                    case
                        (Nothing)
                    of
                        Just r ->
                            (y)

                        _ ->
                            (y)
                    ))

            Just x ->
                (
                case
                    (
                    case
                        (b)
                    of
                        Nothing ->
                            (wrap2 (Just "u"))

                        _ ->
                            (Z)
                    )
                of
                    P s t ->
                        (
                        case
                            (wrap2 (Just "u"))
                        of
                            Z ->
                                (y)

                            Q n _ ->
                                (n)

                            P n r ->
                                (y)
                        )

                    _ ->
                        ("a")
                )
        ))


f3 : Int -> Maybe String -> W -> String
f3 a b c =
    ((
        case
            (Nothing)
        of
            Just s ->
                ("a")

            Nothing ->
                ("c")
        )
        ++ (("a")
            ++ ("e")))


f4 : Int -> Maybe String -> W -> String
f4 a b c =
    ((
        let
            n =
                (
                let
                    r =
                        (String.fromInt (a))
                in
                    (if (a) > 5 then
                        (Just 8)
                     else
                        (Just 8)))
        in
            (
            case
                (D
                    ({ name = "l", corner = True, more = [ 3 ] }))
            of
                F t x ->
                    (("g")
                        ++ ("e"))

                E x r ->
                    (String.concat (List.map (\y ->
                        (r))
                        [ "1", ("e") ]))

                _ ->
                    ("g")
            ))
        ++ (
        case
            (Just
                (String.fromInt (a)))
        of
            Nothing ->
                ((
                    case
                        ( (Nothing)
                        , (Nothing)
                        )
                    of
                        ( Nothing, (Just r) ) ->
                            (r)

                        _ ->
                            ("b")
                    )
                    ++ (if (a) > 2 then
                        ("f")
                     else
                        ("a")))

            Just _ ->
                (
                let
                    r =
                        (
                        let
                            t =
                                ("d")
                        in
                            ({ name = "n", corner = True, more = [ 6 ] }))
                in
                    (
                    case
                        (b)
                    of
                        Just _ ->
                            ("b")

                        Nothing ->
                            ("f")
                    ))
        ))


f5 : Int -> Maybe String -> W -> String
f5 a b c =
    (
    case
        (
        case
            (Just
                (modBy 97 ((a)
                    + (a))))
        of
            Nothing ->
                (
                case
                    (P
                        (a)
                        (a))
                of
                    Q r t ->
                        (G)

                    _ ->
                        (A 3)
                )

            _ ->
                (
                case
                    (b)
                of
                    Just _ ->
                        (c)

                    _ ->
                        (wrap 7)
                )
        )
    of
        G ->
            (String.concat (List.map (\x ->
                (if (2) > 2 then
                    (if (1) > 4 then
                        ("f")
                     else
                        ("b"))
                 else
                    ((\s ->
                        ("f"))
                        (c))))
                [ "1", (
                case
                    (
                    case
                        (Z)
                    of
                        Q s _ ->
                            (Just 8)

                        P _ s ->
                            (Just 8)

                        Z ->
                            (Nothing)
                    )
                of
                    Nothing ->
                        (if (6) > 0 then
                            ("a")
                         else
                            ("e"))

                    _ ->
                        ("e")
                ) ]))

        C _ ->
            ((\s ->
                (
                case
                    ( (
                      case
                          (E 4 "v")
                      of
                          B n ->
                              (Z)

                          D y ->
                              (wrap2 (Just "u"))

                          G ->
                              (wrap2 (Just "u"))

                          E _ y ->
                              (wrap2 (Just "u"))

                          C r ->
                              (P 1 2)

                          _ ->
                              (P 1 2)
                      )
                    , (
                      let
                          y =
                              (4)
                      in
                          (b))
                    )
                of
                    ( (Q t x), Nothing ) ->
                        (
                        case
                            (Nothing)
                        of
                            Just r ->
                                ("c")

                            _ ->
                                (t)
                        )

                    _ ->
                        ("a")
                ))
                (B
                    (
                    case
                        (wrap2 (Just "u"))
                    of
                        Z ->
                            ("g")

                        P s t ->
                            ("c")

                        Q x y ->
                            (x)
                    )))

        F n t ->
            ((if (a) > 1 then
                    (String.fromInt (t))
                 else
                    (
                    case
                        (n)
                    of
                        Q y x ->
                            (y)

                        Z ->
                            ("d")

                        P _ y ->
                            ("a")
                    ))
                ++ (String.concat (List.map (\s ->
                    (String.concat (List.map (\x ->
                        (x))
                        [ "1", (s) ])))
                    [ "1", (
                    case
                        (Nothing)
                    of
                        Just s ->
                            ("d")

                        _ ->
                            ("c")
                    ) ])))

        E t n ->
            (
            case
                (
                case
                    (
                    case
                        (Nothing)
                    of
                        Nothing ->
                            (b)

                        _ ->
                            (Just "q")
                    )
                of
                    Nothing ->
                        (Z)

                    Just s ->
                        (
                        case
                            ( (Nothing)
                            , (E 4 "v")
                            )
                        of
                            ( Nothing, (A x) ) ->
                                (wrap2 (Just "u"))

                            _ ->
                                (P 1 2)
                        )
                )
            of
                Q _ x ->
                    (
                    let
                        r =
                            (String.concat (List.map (\s ->
                                (x.name))
                                [ "1", (x.name) ]))
                    in
                        (
                        case
                            (c)
                        of
                            F y s ->
                                (x.name)

                            C y ->
                                (n)

                            G ->
                                (x.name)

                            E s y ->
                                (r)

                            D y ->
                                (r)

                            _ ->
                                (n)
                        ))

                P s r ->
                    (
                    let
                        x =
                            (
                            case
                                (Z)
                            of
                                P _ _ ->
                                    ({ name = "j", size = 0 })

                                Z ->
                                    ({ name = "h", size = 6 })

                                Q y _ ->
                                    ({ name = "k", size = 6 })
                            )
                    in
                        (
                        case
                            (b)
                        of
                            Just y ->
                                (y)

                            _ ->
                                (n)
                        ))

                Z ->
                    (
                    case
                        (
                        case
                            (Nothing)
                        of
                            Just x ->
                                (Nothing)

                            Nothing ->
                                (b)
                        )
                    of
                        Just r ->
                            (
                            case
                                (Nothing)
                            of
                                Nothing ->
                                    ("f")

                                Just x ->
                                    ("g")
                            )

                        _ ->
                            ("f")
                    )
            )

        _ ->
            ((\y ->
                (
                let
                    x =
                        ("a")
                in
                    ("c")))
                (String.fromInt (a)))
    )


f6 : Int -> Maybe String -> W -> String
f6 a b c =
    ((
        case
            (Z)
        of
            Q r s ->
                (r)

            P _ x ->
                ("c")

            Z ->
                ("a")
        )
        ++ (
        case
            (Just 8)
        of
            Nothing ->
                ("g")

            _ ->
                ("g")
        ))


f7 : Int -> Maybe String -> W -> String
f7 a b c =
    ((String.fromInt (
            case
                (if (a) > 2 then
                    (P 1 2)
                 else
                    (P 1 2))
            of
                P x r ->
                    (
                    case
                        (b)
                    of
                        Just _ ->
                            (4)

                        _ ->
                            (5)
                    )

                Z ->
                    (
                    case
                        (wrap2 (Just "u"))
                    of
                        P n r ->
                            (r)

                        Z ->
                            (a)

                        _ ->
                            (0)
                    )

                _ ->
                    (8)
            ))
        ++ ((
            case
                (
                case
                    (Nothing)
                of
                    Nothing ->
                        (Z)

                    Just t ->
                        (P 1 2)
                )
            of
                Q r t ->
                    ((r)
                        ++ (r))

                P n y ->
                    (
                    case
                        (Nothing)
                    of
                        Just s ->
                            ("b")

                        Nothing ->
                            ("g")
                    )

                _ ->
                    ("a")
            )
            ++ (
            case
                (
                case
                    (b)
                of
                    Nothing ->
                        (E 4 "v")

                    Just r ->
                        (B "w")
                )
            of
                G ->
                    (String.concat (List.map (\n ->
                        (n))
                        [ "1", ("a") ]))

                A y ->
                    (String.fromInt (y))

                C r ->
                    (
                    case
                        (P 1 2)
                    of
                        P t n ->
                            ("d")

                        _ ->
                            (r.name)
                    )

                B n ->
                    (
                    case
                        (wrap2 (Just "u"))
                    of
                        Q x s ->
                            (x)

                        _ ->
                            (n)
                    )

                _ ->
                    ("b")
            )))


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    _ =
                        Debug.log "out"
                            [ f0 1 (Just "ab") (A 2)
                            , f0 9 Nothing (C { name = "cc", size = 5 })
                            , f0 4 (Just "") (D { name = "dd", corner = True, more = [ 1, 2 ] })
                            , f0 0 Nothing (F (Q "qq" { name = "q", size = 3 }) 6)
                            , f1 1 (Just "ab") (A 2)
                            , f1 9 Nothing (C { name = "cc", size = 5 })
                            , f1 4 (Just "") (D { name = "dd", corner = True, more = [ 1, 2 ] })
                            , f1 0 Nothing (F (Q "qq" { name = "q", size = 3 }) 6)
                            , f2 1 (Just "ab") (A 2)
                            , f2 9 Nothing (C { name = "cc", size = 5 })
                            , f2 4 (Just "") (D { name = "dd", corner = True, more = [ 1, 2 ] })
                            , f2 0 Nothing (F (Q "qq" { name = "q", size = 3 }) 6)
                            , f3 1 (Just "ab") (A 2)
                            , f3 9 Nothing (C { name = "cc", size = 5 })
                            , f3 4 (Just "") (D { name = "dd", corner = True, more = [ 1, 2 ] })
                            , f3 0 Nothing (F (Q "qq" { name = "q", size = 3 }) 6)
                            , f4 1 (Just "ab") (A 2)
                            , f4 9 Nothing (C { name = "cc", size = 5 })
                            , f4 4 (Just "") (D { name = "dd", corner = True, more = [ 1, 2 ] })
                            , f4 0 Nothing (F (Q "qq" { name = "q", size = 3 }) 6)
                            , f5 1 (Just "ab") (A 2)
                            , f5 9 Nothing (C { name = "cc", size = 5 })
                            , f5 4 (Just "") (D { name = "dd", corner = True, more = [ 1, 2 ] })
                            , f5 0 Nothing (F (Q "qq" { name = "q", size = 3 }) 6)
                            , f6 1 (Just "ab") (A 2)
                            , f6 9 Nothing (C { name = "cc", size = 5 })
                            , f6 4 (Just "") (D { name = "dd", corner = True, more = [ 1, 2 ] })
                            , f6 0 Nothing (F (Q "qq" { name = "q", size = 3 }) 6)
                            , f7 1 (Just "ab") (A 2)
                            , f7 9 Nothing (C { name = "cc", size = 5 })
                            , f7 4 (Just "") (D { name = "dd", corner = True, more = [ 1, 2 ] })
                            , f7 0 Nothing (F (Q "qq" { name = "q", size = 3 }) 6)
                            ]
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
