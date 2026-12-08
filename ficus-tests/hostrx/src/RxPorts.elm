port module RxPorts exposing (main)

-- GUI-R4g (ficus-tests/hostrx/order_cases.py): gui-host GuiPorts (e822f85), the order of echoed port values against Elm's

-- GUI-d4: ports both ways. The player's "echo" subscriber of `ask` sends back on `reply` at once, inside the subscriber; the
-- player's "stopOn" subscriber of `halt` calls app.stop() (Elm's page: the player's own stop). Outputs: `note` and `ask` (the
-- script's "outs"). Driven by sends on `inn` only, so no DOM event line is involved.

import Browser
import Html exposing (Html, li, p, text, ul)
import Html.Attributes exposing (id)
import Json.Encode as E


port ask : String -> Cmd msg


port reply : (String -> msg) -> Sub msg


port note : E.Value -> Cmd msg


port halt : () -> Cmd msg


port inn : (Int -> msg) -> Sub msg


type alias Model =
    { log : List String, asked : Int }


type Msg
    = Inn Int
    | Reply String


main : Program () Model Msg
main =
    Browser.element
        { init = \_ -> ( { log = [ "init" ], asked = 0 }, ask "from init" )
        , update = update
        , view = view
        , subscriptions = \_ -> Sub.batch [ reply Reply, inn Inn ]
        }


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        Reply s ->
            ( { model | log = ("reply " ++ s) :: model.log }
            , if String.length s < 40 && String.startsWith "echo" s then
                Cmd.batch [ note (E.string ("got " ++ s)), ask ("again " ++ s) ]

              else
                note (E.string ("last " ++ s))
            )

        Inn 9 ->
            -- the stop: halt's subscriber stops the program between the two notes; the model is unchanged
            ( model, Cmd.batch [ note (E.string "before halt"), halt (), note (E.string "after halt") ] )

        Inn k ->
            ( { model | log = ("inn " ++ String.fromInt k) :: model.log, asked = model.asked + 1 }
            , Cmd.batch
                [ ask ("q" ++ String.fromInt k)
                , note (E.object [ ( "k", E.int k ), ( "half", E.float (toFloat k / 2) ), ( "s", E.string "é🌳\"\n" ) ])
                , ask ("r" ++ String.fromInt k)
                ]
            )


view : Model -> Html Msg
view model =
    Html.div []
        [ p [ id "asked" ] [ text (String.fromInt model.asked) ]
        , ul [] (List.map (\s -> li [] [ text s ]) (List.reverse model.log))
        ]
