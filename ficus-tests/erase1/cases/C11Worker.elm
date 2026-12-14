port module Main exposing (main)

-- A program of effects: model, messages and flags inside erased types, ports both ways (a port's value is taken out of the type: no
-- custom type can cross), Task, Random, Process and Time commands, Cmd.map and Sub.map with an erased constructor. The managers' own
-- command types stay boxed.
-- ERASED Model Wrap Ticks elm/random:Random.Generator
-- BOXED elm/core:Task.MyCmd elm/random:Random.MyCmd elm/time:Time.Posix
-- PORTS inn 5
-- PORTS inn 7
-- PORTS rec {"name":"né","ids":[3,1]}
-- FLAGS {"start":3,"tag":"flag"}

import Process
import Random
import Task
import Time


port out : Int -> Cmd msg


port outRec : { name : String, ids : List Int } -> Cmd msg


port inn : (Int -> msg) -> Sub msg


port rec : ({ name : String, ids : List Int } -> msg) -> Sub msg


type Ticks
    = Ticks Int


type Model
    = Model { ticks : Ticks, tag : String, seen : List Msg }


type Wrap
    = Wrap Msg


type Msg
    = In Ticks
    | Rec { name : String, ids : List Int }
    | Rolled (List Int)
    | Slept (Result String Ticks)
    | At Time.Posix


type alias Flags =
    { start : Int, tag : String }


init : Flags -> ( Model, Cmd Wrap )
init { start, tag } =
    ( Model { ticks = Ticks start, tag = tag, seen = [] }
    , Cmd.map Wrap
        (Cmd.batch
            [ Random.generate Rolled (Random.list 3 (Random.int 1 6))
            , Task.attempt Slept (Process.sleep 5 |> Task.andThen (\_ -> Task.succeed (Ticks 9)))
            , Task.attempt Slept (Task.fail "no" |> Task.mapError (\e -> e ++ "!"))
            , Task.perform At (Task.succeed (Time.millisToPosix 77))
            , Cmd.map In (Cmd.map Ticks (Task.perform identity (Task.succeed 1)))
            ]
        )
    )


update : Wrap -> Model -> ( Model, Cmd Wrap )
update ((Wrap msg) as wrapped) (Model model) =
    let
        _ =
            Debug.log "update" wrapped

        (Ticks t) =
            model.ticks

        next =
            Model { model | ticks = Ticks (t + 1), seen = msg :: model.seen }
    in
    case msg of
        In (Ticks n) ->
            ( Debug.log "model" next, out (n * 10 + t) )

        Rec r ->
            ( next, outRec { r | name = r.name ++ model.tag, ids = t :: r.ids } )

        _ ->
            ( next, Cmd.none )


main : Program Flags Model Wrap
main =
    Platform.worker
        { init = init
        , update = update
        , subscriptions = \_ -> Sub.map Wrap (Sub.batch [ inn (Ticks >> In), rec Rec ])
        }
