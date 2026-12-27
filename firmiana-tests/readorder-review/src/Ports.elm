port module Ports exposing (main)

-- REV-2, attack: the model of a program with ports: nested records and arrays of records updated by messages, Tasks and Sub taggers that keep
-- the model of the step before.

import Array exposing (Array)
import Task


port come : (( Int, String ) -> msg) -> Sub msg


port out : ( Int, List Int ) -> Cmd msg


type alias Bag =
    { items : Array Int, n : Int }


type alias Model =
    { bag : Bag, before : Maybe Bag, rows : Array Bag, turns : Int }


type Msg
    = Got Bag Int ( Int, String )
    | Later Model Int
    | Grow (Int -> Bag)


put : Int -> Bag -> Bag
put x b =
    { b | items = Array.push x b.items, n = Array.length b.items }


row : Int -> Int -> Array Bag -> Array Bag
row i x rows =
    case Array.get i rows of
        Just b ->
            Array.set i (put x b) rows

        Nothing ->
            Array.push { items = Array.fromList [ x ], n = Array.length rows } rows


update : Msg -> Model -> ( Model, Cmd Msg )
update msg m =
    let
        _ =
            Debug.log "msg" (what msg)
    in
    case msg of
        Got old n ( k, s ) ->
            ( { m | bag = put k m.bag, before = Just old, rows = row (modBy 3 k) (String.length s) m.rows, turns = m.turns + n }
            , Cmd.batch [ Task.perform (Later m) (Task.succeed (Array.length m.bag.items)), out ( m.turns, Array.toList m.bag.items ), Task.perform Grow (Task.succeed (\j -> put j m.bag)) ]
            )

        Later o n ->
            ( { m | bag = put (n + o.turns) m.bag, rows = row (modBy 2 n) m.turns o.rows, turns = m.turns + Array.length o.bag.items }, out ( n, Array.toList o.bag.items ) )

        Grow f ->
            let
                b =
                    f m.turns
            in
            ( { m | bag = put b.n m.bag, before = Just b }, out ( Array.length m.bag.items, Array.toList (f 2).items ) )


what : Msg -> ( String, List Int, Int )
what msg =
    case msg of
        Got b n ( k, s ) ->
            ( s, Array.toList b.items, n + k )

        Later o n ->
            ( "later", Array.toList o.bag.items ++ List.concatMap (\b -> b.n :: Array.toList b.items) (Array.toList o.rows), n )

        Grow f ->
            ( "grow", Array.toList (f 0).items, 0 )


main : Program () Model Msg
main =
    Platform.worker
        { init = \_ -> ( { bag = { items = Array.fromList [ 1 ], n = 1 }, before = Nothing, rows = Array.empty, turns = 1 }, Cmd.none )
        , update = update
        , subscriptions = \m -> come (Got m.bag (Array.length m.rows))
        }
