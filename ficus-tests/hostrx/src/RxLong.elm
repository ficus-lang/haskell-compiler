port module RxLong exposing (main)

-- GUI-R4f (ficus-tests/hostrx/order_cases.py): gui-host GuiLong (e822f85), the native port output time against Elm's

-- GUI-d2c: an update whose work exceeds the native host's budget (R5b: the page's synchronous call runs the event with
-- fic_rx_budget(4)). A click starts 20000 tasks, each a message of its own (a task chain is one step of the program: it does not
-- reach the budget). Elm (and the WASM page) run the click's update inside the listener and the tasks' messages after a
-- setTimeout(0); natively the call's reply has what was made within the budget ("clicked", w 1) and the rest follows the
-- listener in batches, so the page is free again within the budget (run.sh prints the calls' latency at the UI thread).

import Browser
import Html exposing (Html, button, div, p, text)
import Html.Attributes exposing (id)
import Html.Events exposing (onClick)
import Task


port out : String -> Cmd msg


type Msg
    = Click
    | Step Int


type alias Model =
    { clicks : Int, status : String, left : Int, sum : Int }


steps : Int
steps =
    20000


main : Program () Model Msg
main =
    Browser.element
        { init = \_ -> ( { clicks = 0, status = "idle", left = 0, sum = 0 }, Cmd.none )
        , update = update
        , view = view
        , subscriptions = \_ -> Sub.none
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg m =
    case msg of
        Click ->
            ( { m | clicks = m.clicks + 1, status = "working", left = steps, sum = m.clicks }
            , Cmd.batch
                (out ("clicked " ++ String.fromInt m.clicks)
                    :: List.map (\i -> Task.perform Step (Task.succeed i)) (List.range 1 steps)
                )
            )

        Step i ->
            let
                sum =
                    modBy 1000003 (m.sum * 31 + i)
            in
            if m.left == 1 then
                ( { m | left = 0, sum = sum, status = "done " ++ String.fromInt sum }, out ("done " ++ String.fromInt sum) )

            else
                ( { m | left = m.left - 1, sum = sum }, Cmd.none )


view : Model -> Html Msg
view m =
    div []
        [ button [ id "b", onClick Click ] [ text "go" ]
        , p [] [ text (String.fromInt m.clicks ++ " " ++ m.status) ]
        ]
