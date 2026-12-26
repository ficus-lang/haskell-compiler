module BGKeys exposing (main)

-- DOM-d: Browser.Events on the document: keys (key, code, repeat read by the decoders, so the snapshot grows on the first event of a
-- type), mouse buttons and moves, clicks; subscriptions that come and go (a kill removes the listener), the same event type twice
-- with different decoders, and a decoder that fails (no message).

import Browser
import Browser.Events as E
import Html exposing (..)
import Html.Attributes exposing (id)
import Html.Events exposing (onClick)
import Json.Decode as D


type Msg
    = Down String Bool
    | Up String
    | Press String
    | Move Int Int
    | MDown Int
    | MUp
    | Click Int
    | Toggle


type alias Model =
    { log : List String, moves : Bool, n : Int }


main : Program () Model Msg
main =
    Browser.element
        { init = \_ -> ( Model [] False 0, Cmd.none )
        , update = update
        , view = view
        , subscriptions = subs
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg m =
    case msg of
        Toggle -> ( { m | moves = not m.moves, log = "toggle" :: m.log }, Cmd.none )
        _ -> ( { m | log = show msg :: m.log, n = m.n + 1 }, Cmd.none )


show : Msg -> String
show msg =
    case msg of
        Down k r -> "down " ++ k ++ (if r then " repeat" else "")
        Up c -> "up " ++ c
        Press k -> "press " ++ k
        Move x y -> "move " ++ String.fromInt x ++ "," ++ String.fromInt y
        MDown b -> "mdown " ++ String.fromInt b
        MUp -> "mup"
        Click n -> "click " ++ String.fromInt n
        Toggle -> "toggle"


subs : Model -> Sub Msg
subs m =
    Sub.batch
        [ E.onKeyDown (D.map2 Down (D.field "key" D.string) (D.field "repeat" D.bool))
        , E.onKeyUp (D.map Up (D.field "code" D.string))
        , E.onKeyPress (D.field "key" D.string |> D.andThen (\k -> if k == "x" then D.fail "no x" else D.succeed (Press k)))
        , if m.moves then E.onMouseMove (D.map2 Move (D.field "clientX" D.int) (D.field "clientY" D.int)) else Sub.none
        , E.onMouseDown (D.map MDown (D.field "button" D.int))
        , if modBy 2 m.n == 1 then E.onMouseUp (D.succeed MUp) else Sub.none
        , E.onClick (D.map Click (D.at [ "target", "id" ] D.string |> D.map String.length))
        ]


view : Model -> Html Msg
view m =
    div []
        [ button [ id "t", onClick Toggle ] [ text "toggle" ]
        , div [ id "log" ] (List.map (\s -> p [] [ text s ]) (List.reverse m.log))
        ]
