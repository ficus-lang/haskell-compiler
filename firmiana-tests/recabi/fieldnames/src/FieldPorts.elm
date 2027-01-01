port module FieldPorts exposing (main)

-- FIX-FIELDS: records with field names that are not ASCII as flags, through ports both ways (the JSON has the fields in the order of Elm's
-- `Name`; a value with several wrong fields is refused for the one that Elm's decoder tries first), through a port whose own name is not
-- ASCII, and decoded with a record constructor.

import Json.Decode as D
import Json.Encode as E


type alias P =
    { é : Int, ab : Int }


type alias Flags =
    { ö : String, ab : Int, a中 : List P, abcd : Maybe Float, 𝑥 : Bool }


type alias Three =
    { λ : Int, ab : String, a中 : Float }


port outP : P -> Cmd msg


port outFlags : Flags -> Cmd msg


port größe : ( P, List P ) -> Cmd msg


port output : String -> Cmd msg


port inP : (P -> msg) -> Sub msg


port näher : (Flags -> msg) -> Sub msg


type Msg
    = GotP P
    | GotFlags Flags


two : D.Decoder P
two =
    D.map2 P (D.field "é" D.int) (D.field "ab" D.int)


three : D.Decoder Three
three =
    D.map3 Three (D.field "λ" D.int) (D.field "ab" D.string) (D.field "a中" D.float)


flipped : D.Decoder P
flipped =
    D.map2 (\ab é -> { é = é, ab = ab }) (D.field "ab" D.int) (D.field "é" D.int)


encode : P -> E.Value
encode p =
    E.object [ ( "é", E.int p.é ), ( "ab", E.int p.ab ) ]


decoded : String -> String
decoded s =
    Debug.toString ( D.decodeString two s, D.decodeString flipped s )


init : Flags -> ( Int, Cmd Msg )
init flags =
    ( 0
    , Cmd.batch
        [ output (Debug.toString flags)
        , outFlags flags
        , outP (P flags.ab 2)
        , größe ( P 1 flags.ab, flags.a中 )
        , output (decoded "{\"ab\":2,\"é\":1}")
        , output (Debug.toString (D.decodeString three "{\"ab\":\"two\",\"λ\":1,\"a中\":3.5}"))
        , output (E.encode 0 (E.list encode flags.a中))
        ]
    )


update : Msg -> Int -> ( Int, Cmd Msg )
update msg n =
    case msg of
        GotP p ->
            ( n + 1, Cmd.batch [ output (Debug.toString ( n, p, p.é - p.ab )), outP { p | é = p.ab, ab = p.é } ] )

        GotFlags f ->
            ( n + 1, Cmd.batch [ output (Debug.toString ( n, f )), outFlags { f | ö = f.ö ++ "!", a中 = P n n :: f.a中 } ] )


main : Program Flags Int Msg
main =
    Platform.worker { init = init, update = update, subscriptions = \_ -> Sub.batch [ inP GotP, näher GotFlags ] }
