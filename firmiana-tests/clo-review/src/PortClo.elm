port module PortClo exposing (main)

-- REV-1, attack 1: the closures of ports (tagger, Sub.map, Cmd.map) return tuples and types of several constructors, and the same closures
-- are called by the program and matched there.


port come : (( Int, Maybe String ) -> msg) -> Sub msg


port out : ( Int, List (Maybe String) ) -> Cmd msg


type Msg
    = A Int (Maybe String)
    | B ( Int, String )
    | C


tag : Int -> ( Int, Maybe String ) -> Msg
tag k ( n, m ) =
    case m of
        Just s -> if n > 5 then B ( n + k, s ) else A (n * k) m
        Nothing -> if n > 5 then C else A n Nothing


show : (( Int, Maybe String ) -> Msg) -> Int -> String
show f n =
    case f ( n, Just "s" ) of
        A k m -> String.fromInt k ++ Maybe.withDefault "?" m
        B ( k, s ) -> s ++ String.fromInt k
        C -> "c"


update : Msg -> Int -> ( Int, Cmd Msg )
update msg n =
    let
        _ = Debug.log "msg" ( n, msg, List.map (show (tag n)) [ 1, 9 ] )
    in
    case msg of
        A k m -> ( n + k, out ( n, [ m, Nothing ] ) )
        B ( k, s ) -> ( n + k, Cmd.map (tag k) (Cmd.map (\x -> ( x, Nothing )) (out ( k, [ Just s ] ))) )
        C -> ( n + 1, Cmd.none )


main : Program () Int Msg
main =
    Platform.worker
        { init = \_ -> ( 1, Cmd.none ), update = update
        , subscriptions = \n -> Sub.batch [ come (tag n), Sub.map (tag 2) (come (\( k, m ) -> ( k + 5, m ))) ]
        }
