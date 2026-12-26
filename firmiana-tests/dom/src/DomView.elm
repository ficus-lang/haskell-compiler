module DomView exposing (main)

import Html exposing (..)
import Html.Attributes exposing (..)
import Html.Events exposing (onClick)
import Html.Keyed as Keyed
import Html.Lazy exposing (lazy)


type alias Todo =
    { id : Int, title : String, done : Bool }


type alias Model =
    { todos : List Todo, filter : String, count : Int }


type Msg
    = Toggle Int
    | Remove Int


model : Model
model =
    { todos = List.indexedMap (\i t -> { id = i, title = t, done = modBy 2 i == 0 }) [ "milk", "eggs & ham", "<bread>", "café" ]
    , filter = "all"
    , count = 4
    }


viewTodo : Todo -> ( String, Html Msg )
viewTodo t =
    ( String.fromInt t.id
    , li [ classList [ ( "done", t.done ), ( "todo", True ) ], onClick (Toggle t.id) ]
        [ input [ type_ "checkbox", checked t.done ] []
        , label [] [ text (String.toUpper t.title) ]
        , button [ onClick (Remove t.id), class "destroy" ] [ text "×" ]
        ]
    )


viewFooter : Int -> Html Msg
viewFooter n =
    footer [ class "footer", hidden (n == 0) ]
        [ span [ class "count" ] [ strong [] [ text (String.fromInt n) ], text (if n == 1 then " item left" else " items left") ] ]


view : Model -> Html Msg
view m =
    section [ class "app" ]
        [ header [] [ h1 [] [ text "todos" ] ]
        , Keyed.ul [ class "list" ] (List.map viewTodo (List.filter (\t -> m.filter == "all" || not t.done) m.todos))
        , lazy viewFooter (List.length (List.filter (not << .done) m.todos))
        ]


main : Html Msg
main =
    view model
