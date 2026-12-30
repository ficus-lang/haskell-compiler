module Main exposing (main)

import Browser
import Html exposing (Html, button, text)
import Html.Events exposing (onClick)


type Game memory
    = Game (Maybe Int) memory Int


type Msg
    = Tick Int
    | Up


gameUpdate updateMemory msg (Game a memory n) =
    case msg of
        Tick t ->
            Game a (updateMemory (n + t) memory) (n + 1)

        Up ->
            Game a memory (n + 1)


gameView : (Int -> memory -> List String) -> Game memory -> Html Msg
gameView view (Game a memory n) =
    button [ onClick (Tick 1) ] (List.map text (view n memory))


gameInit initial flags =
    ( Game Nothing initial 0, Cmd.none )


game : (Int -> memory -> List String) -> (Int -> memory -> memory) -> memory -> Program () (Game memory) Msg
game viewMemory updateMemory initialMemory =
    let
        view model =
            { title = "Playground"
            , body = [ gameView viewMemory model ]
            }

        update msg model =
            ( gameUpdate updateMemory msg model
            , Cmd.none
            )
    in
    Browser.document
        { init = gameInit initialMemory
        , view = view
        , update = update
        , subscriptions = \_ -> Sub.none
        }


type alias Memory =
    { x : Int, y : Float, inner : { name : String, on : Bool } }


show n m =
    [ String.fromInt n
    , " "
    , String.fromInt m.x
    , " "
    , String.fromFloat m.y
    , " "
    , m.inner.name
    , if m.inner.on then
        " on"

      else
        " off"
    ]


next n m =
    let
        inner =
            m.inner
    in
    { m | x = m.x + n, y = m.y / 3, inner = { inner | name = inner.name ++ "+", on = not inner.on } }


main =
    game show next (Memory 0 1 { name = "a", on = False })
