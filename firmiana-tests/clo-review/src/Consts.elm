module Consts exposing (main)

-- CLO-FIX1, finding 1: constants given back by functions that return slots, in every place that Firmiana.Mono.LiftConst could lift them from: a
-- branch, a let, a field of a constant record, a tuple, a nested constant, a call of a function on constants, the result of a loop


type Step
    = Done Int (List Int) String
    | Loop Int
    | Stop


type alias Config =
    { first : Step, other : { inner : Maybe (List Int) }, pair : ( Step, Step ) }


config : Config
config =
    { first = Done 1 [ 1, 2 ] "first", other = { inner = Just [ 7, 8 ] }, pair = ( Loop 3, Done 2 [] "pair" ) }


big : Int -> Step
big n =
    Done n [ n, n + 1 ] "big"


fromField : Int -> Step
fromField n =
    if n > 3 then config.first else if n > 1 then Loop n else Tuple.second config.pair


fromLet : Int -> Step
fromLet n =
    let
        s =
            Done 5 [ 5 ] "let"

        t =
            if n == 0 then s else Stop
    in
    if n > 2 then s else t


fromCall : Int -> Step
fromCall n =
    case n of
        0 ->
            big 10

        1 ->
            Done 3 (List.map (\x -> x + 1) [ 1, 2 ]) "list"

        2 ->
            fromField 9

        _ ->
            if n > 5 then big n else fromLet 7


inner : Int -> Maybe (List Int)
inner n =
    if n > 3 then config.other.inner else if n > 1 then Just [ n ] else Nothing


looping : Int -> Step
looping n =
    if n > 100 then config.first else if n < 0 then Stop else looping (n * 3 + 1)


always1 : Int -> Step
always1 _ =
    config.first


pairOf : Int -> { a : List Int, b : String, c : Int }
pairOf n =
    if n > 1 then { a = [ 1, 2, 3 ], b = "const", c = 4 } else { a = [ n ], b = "var", c = n }


show : (Int -> Step) -> Int -> String
show f n =
    case f n of
        Done a l s ->
            s ++ String.fromInt (a + List.sum l)

        Loop k ->
            "loop" ++ String.fromInt k

        Stop ->
            "stop"


showInner : (Int -> Maybe (List Int)) -> Int -> Int
showInner f n =
    case f n of
        Just l ->
            List.sum l

        Nothing ->
            -1


showPair : (Int -> { a : List Int, b : String, c : Int }) -> Int -> String
showPair f n =
    let
        r =
            f n
    in
    r.b ++ String.fromInt (r.c + List.sum r.a)


main : Program () () ()
main =
    Platform.worker
        { init =
            \_ ->
                let
                    ns =
                        [ -1, 0, 1, 2, 3, 4, 9 ]

                    _ =
                        Debug.log "steps" (List.map (\f -> List.map (show f) ns) [ fromField, fromLet, fromCall, looping, always1 ])

                    _ =
                        Debug.log "inner" (List.map (showInner inner) ns)

                    _ =
                        Debug.log "pair" (List.map (showPair pairOf) ns)

                    _ =
                        Debug.log "kept" ( List.map fromField ns, List.map fromCall ns, config )
                in
                ( (), Cmd.none )
        , update = \_ m -> ( m, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }
