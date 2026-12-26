port module BPorts exposing (main)

-- Browser.element with record flags, an incoming port that drives the view, an outgoing port from init and update, Cmd.batch

import Browser
import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Keyed as Keyed


port toJs : { n : Int, word : String } -> Cmd msg


port fromJs : (List String -> msg) -> Sub msg


type alias Flags =
    { title : String, start : Int }


type alias Model =
    { title : String, n : Int, words : List String }


type Msg
    = Got (List String)


main : Program Flags Model Msg
main =
    Browser.element
        { init = \f -> ( { title = f.title, n = f.start, words = [] }, toJs { n = f.start, word = "init" } )
        , update = update
        , view = view
        , subscriptions = \_ -> fromJs Got
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update (Got ws) m =
    ( { m | n = m.n + 1, words = ws }, Cmd.batch [ toJs { n = m.n + 1, word = String.join "," ws }, Cmd.none ] )


view : Model -> Html Msg
view m =
    div [ id "app", title m.title ]
        [ h1 [] [ text (m.title ++ " " ++ String.fromInt m.n) ]
        , Keyed.ul [] (List.map (\w -> ( w, li [] [ text w ] )) m.words)
        ]
