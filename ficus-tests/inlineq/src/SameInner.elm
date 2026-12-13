module SameInner exposing (main)

{-| FIX-samename: the scrutinee of a `case` binds a name that the branches of the same `case` bind too. `--rc` gave C that read the
variable being declared (`int64_t v_r = v_r;`: silently wrong when the two were in different blocks), or a program that the count check
refused.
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


inIf : Maybe Int -> Int
inIf m =
    case
        case m of
            Just r ->
                if r > 2 then
                    Pair (r + 1) r

                else
                    Word "low" r

            Nothing ->
                None
    of
        Pair r s ->
            r * 1000 + s

        Word s r ->
            String.length s + r

        _ ->
            -1


sameOrder : Maybe Int -> Int
sameOrder m =
    case
        case m of
            Just r ->
                Pair (r + 1) r

            Nothing ->
                None
    of
        Pair s r ->
            s * 1000 + r

        _ ->
            -1


otherOrder : Maybe Int -> Int
otherOrder m =
    case
        case m of
            Just r ->
                Pair (r + 1) r

            Nothing ->
                None
    of
        Pair r s ->
            r * 1000 + s

        _ ->
            -1


strings : Maybe String -> String
strings m =
    case
        case m of
            Just r ->
                if String.length r > 2 then
                    Both (r ++ "!") r

                else
                    Word r (String.length r)

            Nothing ->
                None
    of
        Both r s ->
            r ++ s ++ r

        Word s r ->
            s ++ String.fromInt r ++ s

        _ ->
            "none"


viaLet : String -> String
viaLet a =
    case
        let
            r =
                a ++ "1"

            s =
                r ++ "2"
        in
        Both s r
    of
        Both r s ->
            r ++ "," ++ s

        _ ->
            ""


tuple : Maybe Int -> Maybe String -> String
tuple a b =
    case
        ( case a of
            Just s ->
                Pair (s + 1) s

            Nothing ->
                None
        , case b of
            Just r ->
                Both (r ++ r) r

            Nothing ->
                None
        )
    of
        ( Pair r t, Both s n ) ->
            String.fromInt (r * 100 + t) ++ s ++ n

        _ ->
            "no"


tupleOfRecords : Maybe String -> String
tupleOfRecords b =
    case
        ( Circle { name = "c", size = 2 }
        , case b of
            Just r ->
                Square { name = r ++ r, corner = r == "" }

            Nothing ->
                Dot
        )
    of
        ( Circle r, Square s ) ->
            r.name ++ s.name ++ String.fromInt r.size

        _ ->
            "no"


twoLevels : Maybe String -> String
twoLevels m =
    case
        case
            case m of
                Just r ->
                    Both r (r ++ "a")

                Nothing ->
                    None
        of
            Both s r ->
                Both (r ++ "b") s

            _ ->
                None
    of
        Both r s ->
            case Both s r of
                Both x y ->
                    r ++ s ++ x ++ y

                _ ->
                    ""

        _ ->
            "none"


{-| the scrutinee's variable is captured by a function inside the scrutinee, the branch's one inside the branch
-}
captured : Maybe Int -> List Int -> List Int
captured m l =
    case
        case m of
            Just r ->
                Pair (List.sum (List.map (\x -> x * r) l)) r

            Nothing ->
                None
    of
        Pair r s ->
            List.map (\x -> x + r * 10 + s) l

        _ ->
            []


hidden : Maybe String -> Maybe String -> String
hidden a b =
    case a of
        Just x ->
            case
                ( Both x "k"
                , case b of
                    Just r ->
                        Word r (String.length r)

                    Nothing ->
                        None
                )
            of
                ( Both r _, Word s n ) ->
                    r ++ s ++ String.fromInt n ++ r

                _ ->
                    x

        Nothing ->
            "none"


lines : List String
lines =
    List.map String.fromInt
        ([ inIf (Just 5), inIf (Just 1), inIf Nothing, sameOrder (Just 5), sameOrder Nothing, otherOrder (Just 5) ]
            ++ captured (Just 3) [ 1, 2 ]
            ++ captured Nothing [ 1 ]
        )
        ++ [ strings (Just "abc")
           , strings (Just "d")
           , strings Nothing
           , viaLet "q"
           , tuple (Just 7) (Just "t")
           , tuple Nothing (Just "t")
           , tupleOfRecords (Just "u")
           , tupleOfRecords Nothing
           , twoLevels (Just "w")
           , twoLevels Nothing
           , hidden (Just "x") (Just "yy")
           , hidden (Just "x") Nothing
           ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\line _ -> Debug.log "out" line |> always ()) () lines, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
