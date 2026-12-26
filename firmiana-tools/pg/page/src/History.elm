module History exposing (Snap, add, limit, minGap, thin)

{-| PG-2b: which snapshots of a project to keep. At most `limit` (20); the store holds them, this module only decides.

  - The newest snapshot is provisional: a new one replaces it while the one before it is less than `minGap` (30 s) older
    than the new one, so a burst of autosaves leaves one snapshot, not one a keystroke. A labelled snapshot ("before
    restore") is never replaced this way.
  - Past the limit, `thin` drops the interior snapshot whose removal leaves the smallest gap for its age:
    (next - previous) / (now - its time). The oldest and the newest stay; in a long session the kept times spread out
    roughly geometrically (dense in the last minutes, sparse hours back).

Lists are oldest first; `at` is milliseconds since 1970 and unique in a project (`add` moves a clash 1 ms later).

-}


type alias Snap =
    { at : Int, bytes : Int, label : String }


limit : Int
limit =
    20


minGap : Int
minGap =
    30000


{-| The list with the snapshot added, and the times of the snapshots to delete.
-}
add : Snap -> List Snap -> ( List Snap, List Int )
add s list =
    let
        at =
            case List.reverse list of
                newest :: _ ->
                    max s.at (newest.at + 1)

                [] ->
                    s.at

        ( base, replaced ) =
            case List.reverse list of
                newest :: prev :: older ->
                    if at - prev.at < minGap && newest.label == "" then
                        ( List.reverse (prev :: older), [ newest.at ] )

                    else
                        ( list, [] )

                _ ->
                    ( list, [] )

        ( kept, thinned ) =
            thin at (base ++ [ { s | at = at } ])
    in
    ( kept, replaced ++ thinned )


{-| At most `limit` snapshots, and the times of those dropped.
-}
thin : Int -> List Snap -> ( List Snap, List Int )
thin now list =
    if List.length list <= limit then
        ( list, [] )

    else
        let
            ( kept, dropped ) =
                dropOne now list

            ( rest, more ) =
                thin now kept
        in
        ( rest, dropped :: more )


dropOne : Int -> List Snap -> ( List Snap, Int )
dropOne now list =
    let
        -- (index, cost) of every interior snapshot
        costs =
            List.map3
                (\( i, prev ) cur next -> ( i, toFloat (next.at - prev.at) / toFloat (max 1 (now - cur.at)) ))
                (List.indexedMap (\i p -> ( i + 1, p )) list)
                (List.drop 1 list)
                (List.drop 2 list)

        best =
            List.foldl
                (\( i, c ) acc ->
                    case acc of
                        Just ( _, bc ) ->
                            if c < bc then
                                Just ( i, c )

                            else
                                acc

                        Nothing ->
                            Just ( i, c )
                )
                Nothing
                costs
                |> Maybe.map Tuple.first
                |> Maybe.withDefault 1
    in
    ( List.take best list ++ List.drop (best + 1) list
    , List.drop best list |> List.head |> Maybe.map .at |> Maybe.withDefault 0
    )
