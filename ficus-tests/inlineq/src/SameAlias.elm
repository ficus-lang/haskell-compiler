module SameAlias exposing (main)

{-| FIX-samename: `let n = q in ..` where `n` is not used and `q` is a record: the Rc pass removed the alias, the last use of `q`, and
nothing dropped `q` (the count check refused the program).
-}


type W
    = Q String { name : String, size : Int }
    | Z


make : Maybe String -> W
make m =
    case m of
        Just s ->
            Q s { name = s ++ "n", size = 1 }

        Nothing ->
            Z


unused : Maybe String -> String
unused m =
    case make m of
        Q s q ->
            let
                n =
                    q
            in
            s

        Z ->
            "z"


used : Maybe String -> String
used m =
    case make m of
        Q s q ->
            let
                n =
                    q
            in
            s ++ n.name

        Z ->
            "z"


inList : List (Maybe String) -> List String
inList l =
    List.map
        (\m ->
            case make m of
                Q s q ->
                    let
                        n =
                            q

                        k =
                            n
                    in
                    s

                Z ->
                    "z"
        )
        l


lines : List String
lines =
    [ unused (Just "a"), unused Nothing, used (Just "b") ] ++ inList [ Just "c", Nothing ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\line _ -> Debug.log "out" line |> always ()) () lines, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
