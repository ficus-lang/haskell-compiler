port module Common exposing (Msg(..), line, run, say, showResponse)

{-| WEB-http test cases (firmiana-tests/webhttp/run.py): a Platform.worker that runs its steps one after the other. A step is a Cmd
that ends in `Line text` (the text goes out on the port `out`, then the next step starts); `Do cmd` runs a command without moving
on. Progress events are collected per tracker and summarised before the next line (their number depends on the network's chunks,
so only the first and the last event, and whether the values only grow, are printed). The flags: "BASE REFUSED" (the test server's
URL and a URL whose port refuses connections). After the last step: "done".
-}

import Http
import Platform


port out : String -> Cmd msg


type Msg
    = Line String
    | Do (Cmd Msg)
    | Prog String Http.Progress


type alias Model =
    { steps : List (Cmd Msg), progress : List ( String, Http.Progress ), trackers : List String }


{-| `out` for the other modules (a port named from another module has no definition in a build to C)
-}
say : String -> Cmd msg
say text =
    out text


line : String -> a -> Msg
line label value =
    Line (label ++ ": " ++ Debug.toString value)


run : (String -> String -> List (Cmd Msg)) -> List String -> Program String Model Msg
run steps trackers =
    Platform.worker
        { init =
            \flags ->
                case String.split " " flags of
                    [ base, refused ] ->
                        next { steps = steps base refused, progress = [], trackers = trackers }

                    _ ->
                        ( { steps = [], progress = [], trackers = [] }, out ("bad flags: " ++ flags) )
        , update = update
        , subscriptions = \model -> Sub.batch (List.map (\t -> Http.track t (Prog t)) model.trackers)
        }


next : Model -> ( Model, Cmd Msg )
next model =
    case model.steps of
        [] ->
            ( model, out "done" )

        step :: rest ->
            ( { model | steps = rest }, step )


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        Line text ->
            let
                ( m, cmd ) =
                    next { model | progress = [] }
            in
            ( m, Cmd.batch (List.map out (summary (List.reverse model.progress) ++ [ text ])) |> (\o -> Cmd.batch [ o, cmd ]) )

        Do cmd ->
            ( model, cmd )

        Prog t p ->
            ( { model | progress = ( t, p ) :: model.progress }, Cmd.none )


summary : List ( String, Http.Progress ) -> List String
summary events =
    let
        trackers =
            List.foldl (\( t, _ ) acc -> if List.member t acc then acc else acc ++ [ t ]) [] events

        sends t =
            List.filterMap (\( u, p ) -> case p of
                                            Http.Sending s -> if u == t then Just s else Nothing
                                            _ -> Nothing) events

        receives t =
            List.filterMap (\( u, p ) -> case p of
                                            Http.Receiving r -> if u == t then Just r else Nothing
                                            _ -> Nothing) events

        grows xs =
            List.map2 (<=) xs (List.drop 1 xs) |> List.all identity

        -- field by field: Debug.toString prints Elm's kernel record { received, size } in the kernel's order, Firmiana's in its own.
        -- The number of events and the first one depend on the network's chunks; the last one is printed only for a transfer that
        -- completed (a cancelled one stops anywhere).
        sending s =
            case List.head (List.reverse s) of
                Nothing ->
                    "none"

                Just p ->
                    "last sent " ++ String.fromInt p.sent ++ " size " ++ String.fromInt p.size ++ " grows " ++ Debug.toString (grows (List.map .sent s))
                        ++ " fraction " ++ String.fromFloat (Http.fractionSent p)

        receiving r =
            case List.head (List.reverse r) of
                Nothing ->
                    "none"

                Just p ->
                    (if p.size == Nothing || p.size == Just p.received then
                        "last received " ++ String.fromInt p.received ++ " size " ++ Debug.toString p.size ++ " fraction " ++ String.fromFloat (Http.fractionReceived p)

                     else
                        "partial"
                    )
                        ++ " grows " ++ Debug.toString (grows (List.map .received r))
    in
    List.concatMap
        (\t -> [ "progress " ++ t ++ ": sending " ++ sending (sends t), "progress " ++ t ++ ": receiving " ++ receiving (receives t) ])
        trackers


{-| A Response with its Metadata field by field (Debug.toString would print the record in Firmiana's field order, Elm's kernel record
in its own: url, statusCode, statusText, headers)
-}
showResponse : (body -> String) -> Http.Response body -> String
showResponse body r =
    let
        meta m =
            "url " ++ m.url ++ ", statusCode " ++ String.fromInt m.statusCode ++ ", statusText " ++ m.statusText
                ++ ", headers " ++ Debug.toString m.headers
    in
    case r of
        Http.BadUrl_ u ->
            "BadUrl_ " ++ u

        Http.Timeout_ ->
            "Timeout_"

        Http.NetworkError_ ->
            "NetworkError_"

        Http.BadStatus_ m b ->
            "BadStatus_ (" ++ meta m ++ ") " ++ body b

        Http.GoodStatus_ m b ->
            "GoodStatus_ (" ++ meta m ++ ") " ++ body b
