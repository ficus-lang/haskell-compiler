port module HistorySim exposing (main)

{-| PG-2b: History.elm in long sessions, run by sim.mjs. Each scenario is a list of autosave times (ms); the result is
the most snapshots ever kept and the ages of those kept at the end (seconds before the last save).
-}

import History
import Json.Encode as E


port out : E.Value -> Cmd msg


type alias Scenario =
    { name : String, saves : List Int }


scenarios : List Scenario
scenarios =
    [ -- typing with autosaves every 1.2 s for 2 minutes
      { name = "burst 2 min, a save each 1.2 s", saves = List.map (\i -> i * 1200) (List.range 0 100) }

    -- an 8 hour day: a save every 20 s while typing, 5 minutes of typing in every 15
    , { name = "8 h, typing 5 min in 15, a save each 20 s"
      , saves = List.range 0 (8 * 180) |> List.map (\i -> i * 20000) |> List.filter (\t -> modBy 900000 t < 300000)
      }

    -- a week of 2 h sessions, a save each 40 s
    , { name = "7 days, 2 h a day, a save each 40 s"
      , saves = List.range 0 6 |> List.concatMap (\d -> List.range 0 180 |> List.map (\i -> d * 86400000 + i * 40000))
      }
    ]


run : Scenario -> E.Value
run sc =
    let
        step t ( list, hi ) =
            let
                ( kept, _ ) =
                    History.add { at = t, bytes = 0, label = "" } list
            in
            ( kept, max hi (List.length kept) )

        ( final, most ) =
            List.foldl step ( [], 0 ) sc.saves

        last =
            List.reverse sc.saves |> List.head |> Maybe.withDefault 0
    in
    E.object
        [ ( "name", E.string sc.name )
        , ( "saves", E.int (List.length sc.saves) )
        , ( "most", E.int most )
        , ( "agesS", E.list (\s -> E.int ((last - s.at) // 1000)) final )
        ]


main : Program () () ()
main =
    Platform.worker
        { init = \_ -> ( (), out (E.list run scenarios) )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
