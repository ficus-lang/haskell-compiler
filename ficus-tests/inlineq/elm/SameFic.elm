module SameFic exposing (main)


type Step
    = Pair Int Int
    | Cell String V
    | None


type alias V =
    { name : String, items : List Int }


ranges : Int -> Int
ranges n =
    (case Pair n (n * 2) of
        Pair r s ->
            List.sum (List.range r s)

        _ ->
            0
    )
        + (case Pair (n + 1) (n + 4) of
            Pair s r ->
                List.sum (List.map (\x -> x * r) (List.range s r))

            _ ->
                0
          )


cells : Maybe Int -> String
cells m =
    case
        case m of
            Just r ->
                if r > 1 then
                    Cell "big" { name = String.fromInt r, items = identity [ r, r + 1, r + 2 ] }

                else
                    Pair (r + 1) r

            Nothing ->
                None
    of
        Cell s r ->
            s ++ r.name ++ String.fromInt (List.sum r.items)

        Pair r s ->
            String.fromInt (r * 10 + s)

        None ->
            "none"


lines : List String
lines =
    [ String.fromInt (ranges 3), cells (Just 7), cells (Just 1), cells Nothing ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( List.foldl (\line _ -> Debug.log "out" line |> always ()) () lines, Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
