module BGYield exposing (main)

-- R2 #2: Browser.Events under WASM-yield with one step per call (the script's env FIC_WASM_YIELD_STEPS=1). The decoder of a global
-- event runs in the manager's onSelfMsg, steps after the listener's spawn; a budget stop falls between them. The decoders read
-- fields that the snapshot has not learnt yet (clientX, clientY, then key), so the live event must still answer dom_more when the
-- manager decodes it. Before the fix every event was filtered (no message), and the trie never grew.

import Browser
import Browser.Events as E
import Html exposing (..)
import Json.Decode as D


type Msg
    = Move Int Int
    | Key String


main : Program () (List String) Msg
main =
    Browser.element
        { init = \_ -> ( [], Cmd.none )
        , update =
            \msg m ->
                case msg of
                    Move x y -> ( ("move " ++ String.fromInt x ++ "," ++ String.fromInt y) :: m, Cmd.none )
                    Key k -> ( ("key " ++ k) :: m, Cmd.none )
        , view = \m -> ul [] (List.map (\s -> li [] [ text s ]) (List.reverse m))
        , subscriptions =
            \_ ->
                Sub.batch
                    [ E.onMouseMove (D.map2 Move (D.field "clientX" D.int) (D.field "clientY" D.int))
                    , E.onKeyDown (D.map Key (D.field "key" D.string))
                    ]
        }
