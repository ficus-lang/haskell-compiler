port module WyWork exposing (main)

-- WASM-yield: the elm0193 twin of ../../fic/src/WyWork.fic: each job runs behind Process.sleep 0 (Elm has no Concurrent).

import Browser
import Process
import Html exposing (Html, div, text)
import Html.Attributes exposing (id)
import Task exposing (Task)


port done : Int -> Cmd msg


port poke : (Int -> msg) -> Sub msg


count : Int
count =
    1000


work : Int -> Int
work i =
    loop i 0 7


loop : Int -> Int -> Int -> Int
loop i k acc =
    if k >= 40000 then
        acc

    else
        loop i (k + 1) (modBy 1000003 (acc * 31 + k * i + 1))


job : Int -> Task Never Int
job i =
    Process.sleep 0 |> Task.andThen (\_ -> Task.succeed (work i))


type alias Model =
    { n : Int, sum : Int }


type Msg
    = Got Int Int
    | Poked Int


init : () -> ( Model, Cmd Msg )
init _ =
    ( { n = 0, sum = 0 }, Cmd.batch (List.map (\i -> Task.perform (Got i) (job i)) (List.range 1 count)) )


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        Got i r ->
            let
                m =
                    { n = model.n + 1, sum = modBy 1000003 (model.sum + r * i) }

                _ =
                    if modBy 100 i == 0 then
                        Debug.log "got" ( i, r )

                    else
                        ( i, r )
            in
            if m.n == count then
                ( m, done (Debug.log "total" m.sum) )

            else
                ( m, Cmd.none )

        Poked k ->
            ( Debug.log "poked" { model | n = model.n + 0 * k }, Cmd.none )


view : Model -> Html Msg
view model =
    div [ id "status" ] [ text ("done " ++ String.fromInt model.n) ]


main : Program () Model Msg
main =
    Browser.element { init = init, update = update, subscriptions = \_ -> poke Poked, view = view }
