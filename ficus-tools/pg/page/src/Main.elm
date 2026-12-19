port module Main exposing (main)

{-| PG-2: the playground page. The editor is the custom element <fic-editor> (vendor/codemirror.js), the compiler and the
sandboxed output frame belong to js/glue.mjs; this module talks to the glue through two ports.

To the glue: {kind:"compile", main, source} | {kind:"share", main, source} | {kind:"backend", id}.
From the glue: {kind:"progress", loaded, total} | {kind:"ready", ms, backend} | {kind:"failed", message}
| {kind:"result", ok, ms, totalMs, report, text, backend} | {kind:"shared", url} | {kind:"runtime", message}
| {kind:"console", text} | {kind:"compileKey"} | {kind:"load", source, ext} (a share link pasted into the open page).

-}

import Browser
import Html exposing (Html, button, div, header, iframe, input, label, node, option, pre, select, span, text)
import Html.Attributes as A exposing (class, id, selected, value)
import Html.Events exposing (on, onClick, onInput)
import Json.Decode as D
import Json.Encode as E
import Report


port toJs : E.Value -> Cmd msg


port fromJs : (D.Value -> msg) -> Sub msg


type alias Example =
    { id : String, title : String, ext : String, source : String }


type alias Flags =
    { examples : List Example
    , initial : Maybe { source : String, ext : String }
    , backends : List { id : String, title : String }
    }


type Compiler
    = Loading Int Int
    | Ready Float
    | Failed String


type Outcome
    = NotYet
    | Compiled { ms : Float, totalMs : Float }
    | Problems { ms : Float, totalMs : Float, problems : List Report.Problem }
    | Crashed String


type alias Model =
    { examples : List Example
    , backends : List { id : String, title : String }
    , backend : String
    , example : String
    , source : String
    , ext : String
    , docId : Int
    , goto : Maybe ( Int, Report.Region )
    , compiler : Compiler
    , compiling : Bool
    , queued : Bool
    , outcome : Outcome
    , shareUrl : Maybe String
    , runtime : Maybe String
    , console : List String
    }


type Msg
    = FromJs D.Value
    | Edited String
    | CompileNow
    | PickExample String
    | PickExt String
    | PickBackend String
    | Share
    | Goto Report.Region


main : Program D.Value Model Msg
main =
    Browser.element
        { init = init
        , update = update
        , view = view
        , subscriptions = \_ -> fromJs FromJs
        }


flagsDecoder : D.Decoder Flags
flagsDecoder =
    D.map3 Flags
        (D.field "examples" (D.list (D.map4 Example (D.field "id" D.string) (D.field "title" D.string) (D.field "ext" D.string) (D.field "source" D.string))))
        (D.field "initial" (D.nullable (D.map2 (\s e -> { source = s, ext = e }) (D.field "source" D.string) (D.field "ext" D.string))))
        (D.field "backends" (D.list (D.map2 (\i t -> { id = i, title = t }) (D.field "id" D.string) (D.field "title" D.string))))


init : D.Value -> ( Model, Cmd Msg )
init raw =
    let
        flags =
            D.decodeValue flagsDecoder raw |> Result.withDefault { examples = [], initial = Nothing, backends = [] }

        first =
            List.head flags.examples |> Maybe.withDefault { id = "", title = "", ext = "elm", source = "" }

        ( source, ext, example ) =
            case flags.initial of
                Just i ->
                    ( i.source, i.ext, "" )

                Nothing ->
                    ( first.source, first.ext, first.id )
    in
    ( { examples = flags.examples
      , backends = flags.backends
      , backend = List.head flags.backends |> Maybe.map .id |> Maybe.withDefault "worker"
      , example = example
      , source = source
      , ext = ext
      , docId = 1
      , goto = Nothing
      , compiler = Loading 0 0
      , compiling = False
      , queued = False
      , outcome = NotYet
      , shareUrl = Nothing
      , runtime = Nothing
      , console = []
      }
    , Cmd.none
    )


mainFile : Model -> String
mainFile m =
    "src/Main." ++ m.ext


compile : Model -> ( Model, Cmd Msg )
compile m =
    case m.compiler of
        Ready _ ->
            if m.compiling then
                ( { m | queued = True }, Cmd.none )

            else
                ( { m | compiling = True, queued = False }
                , toJs (E.object [ ( "kind", E.string "compile" ), ( "main", E.string (mainFile m) ), ( "source", E.string m.source ) ])
                )

        _ ->
            ( m, Cmd.none )


update : Msg -> Model -> ( Model, Cmd Msg )
update msg m =
    case msg of
        Edited s ->
            ( { m | source = s, shareUrl = Nothing }, Cmd.none )

        CompileNow ->
            compile m

        PickExample i ->
            case List.filter (\e -> e.id == i) m.examples of
                e :: _ ->
                    compile { m | example = i, source = e.source, ext = e.ext, docId = m.docId + 1, shareUrl = Nothing }

                [] ->
                    ( m, Cmd.none )

        PickExt e ->
            ( { m | ext = e, shareUrl = Nothing }, Cmd.none )

        PickBackend b ->
            ( { m | backend = b, compiler = Loading 0 0, compiling = False, queued = False }
            , toJs (E.object [ ( "kind", E.string "backend" ), ( "id", E.string b ) ])
            )

        Share ->
            ( m, toJs (E.object [ ( "kind", E.string "share" ), ( "main", E.string (mainFile m) ), ( "source", E.string m.source ) ]) )

        Goto r ->
            ( { m | goto = Just ( Maybe.withDefault 0 (Maybe.map Tuple.first m.goto) + 1, r ) }, Cmd.none )

        FromJs v ->
            case D.decodeValue (D.field "kind" D.string) v of
                Ok kind ->
                    fromGlue kind v m

                Err _ ->
                    ( m, Cmd.none )


fromGlue : String -> D.Value -> Model -> ( Model, Cmd Msg )
fromGlue kind v m =
    let
        get f d =
            D.decodeValue (D.field f d) v

        num f =
            get f D.float |> Result.withDefault 0
    in
    case kind of
        "progress" ->
            ( { m | compiler = Loading (num "loaded" |> round) (num "total" |> round) }, Cmd.none )

        "ready" ->
            compile { m | compiler = Ready (num "ms") }

        "failed" ->
            ( { m | compiler = Failed (get "message" D.string |> Result.withDefault "?"), compiling = False }, Cmd.none )

        "result" ->
            let
                outcome =
                    if get "ok" D.bool == Ok True then
                        Compiled { ms = num "ms", totalMs = num "totalMs" }

                    else
                        case get "report" Report.decoder of
                            Ok ps ->
                                Problems { ms = num "ms", totalMs = num "totalMs", problems = ps }

                            Err _ ->
                                Crashed (get "text" D.string |> Result.withDefault "the compiler stopped without a report")

                next =
                    { m | compiling = False, outcome = outcome, runtime = Nothing, console = [] }
            in
            if m.queued then
                compile next

            else
                ( next, Cmd.none )

        "shared" ->
            ( { m | shareUrl = get "url" D.string |> Result.toMaybe }, Cmd.none )

        "runtime" ->
            ( { m | runtime = get "message" D.string |> Result.toMaybe }, Cmd.none )

        "console" ->
            ( { m | console = List.take 200 (m.console ++ [ get "text" D.string |> Result.withDefault "" ]) }, Cmd.none )

        "compileKey" ->
            compile m

        "load" ->
            compile
                { m
                    | source = get "source" D.string |> Result.withDefault m.source
                    , ext = get "ext" D.string |> Result.withDefault m.ext
                    , example = ""
                    , docId = m.docId + 1
                    , shareUrl = Nothing
                }

        _ ->
            ( m, Cmd.none )



-- VIEW


view : Model -> Html Msg
view m =
    div [ class "pg" ]
        [ header [ class "bar" ]
            [ span [ class "brand" ] [ text "Ficus playground" ]
            , select [ id "examples", onInput PickExample ]
                (option [ value "", selected (m.example == "") ] [ text "Examples…" ]
                    :: List.map (\e -> option [ value e.id, selected (e.id == m.example) ] [ text e.title ]) m.examples
                )
            , select [ id "ext", onInput PickExt, A.title "The file is src/Main.elm or src/Main.fic" ]
                (List.map (\e -> option [ value e, selected (e == m.ext) ] [ text ("Main." ++ e) ]) [ "elm", "fic" ])
            , button [ id "compile", onClick CompileNow, A.disabled (not (isReady m)), A.title "Ctrl+Enter" ] [ text "Compile" ]
            , button [ id "share", onClick Share ] [ text "Share" ]
            , case m.shareUrl of
                Just u ->
                    input [ id "share-url", A.readonly True, value u ] []

                Nothing ->
                    text ""
            , span [ class "spacer" ] []
            , label [ class "backend" ]
                [ text "Compiler "
                , select [ id "backend", onInput PickBackend ]
                    (List.map (\b -> option [ value b.id, selected (b.id == m.backend) ] [ text b.title ]) m.backends)
                ]
            ]
        , div [ class "main" ]
            [ div [ class "left" ]
                [ node "fic-editor"
                    [ id "editor"
                    , A.property "doc" (E.object [ ( "id", E.int m.docId ), ( "text", E.string m.source ) ])
                    , A.property "goto" (gotoValue m.goto)
                    , on "edit" (D.map Edited (D.at [ "detail", "text" ] D.string))
                    , on "compile" (D.succeed CompileNow)
                    ]
                    []
                ]
            , div [ class "right" ]
                [ iframe
                    [ id "output"
                    , A.attribute "sandbox" "allow-scripts"
                    , A.title "program output"
                    , A.style "display" (if showsOutput m then "block" else "none")
                    ]
                    []
                , problemsView m
                , runtimeView m
                ]
            ]
        , div [ id "status", class "status" ] [ text (status m) ]
        ]


isReady : Model -> Bool
isReady m =
    case m.compiler of
        Ready _ ->
            True

        _ ->
            False


showsOutput : Model -> Bool
showsOutput m =
    case m.outcome of
        Compiled _ ->
            True

        _ ->
            False


gotoValue : Maybe ( Int, Report.Region ) -> E.Value
gotoValue g =
    case g of
        Just ( i, r ) ->
            E.object
                [ ( "id", E.int i )
                , ( "line", E.int r.line )
                , ( "column", E.int r.column )
                , ( "endLine", E.int r.endLine )
                , ( "endColumn", E.int r.endColumn )
                ]

        Nothing ->
            E.null


problemsView : Model -> Html Msg
problemsView m =
    case m.outcome of
        Problems p ->
            div [ id "problems", class "problems" ]
                (List.map
                    (\pr ->
                        Report.view
                            (if inMain m pr then
                                Just Goto

                             else
                                Nothing
                            )
                            pr
                    )
                    p.problems
                )

        Crashed s ->
            div [ id "problems", class "problems" ] [ pre [ class "crash" ] [ text s ] ]

        _ ->
            text ""


inMain : Model -> Report.Problem -> Bool
inMain m p =
    case p.path of
        Just path ->
            String.endsWith ("Main." ++ m.ext) path

        Nothing ->
            False


runtimeView : Model -> Html Msg
runtimeView m =
    div [ class "console" ]
        ((case m.runtime of
            Just r ->
                [ pre [ id "runtime", class "runtime" ] [ text r ] ]

            Nothing ->
                []
         )
            ++ (if List.isEmpty m.console || not (showsOutput m) then
                    []

                else
                    [ pre [ id "console" ] [ text (String.join "\n" m.console) ] ]
               )
        )


status : Model -> String
status m =
    let
        mb n =
            String.fromFloat (toFloat (round (toFloat n / 104857.6)) / 10) ++ " MB"

        s ms =
            if ms >= 1000 then
                String.fromFloat (toFloat (round (ms / 100)) / 10) ++ " s"

            else
                String.fromInt (round ms) ++ " ms"
    in
    case m.compiler of
        Loading loaded total ->
            if total > 0 then
                "Loading the compiler: " ++ String.fromInt (100 * loaded // total) ++ " % (" ++ mb loaded ++ " of " ++ mb total ++ ")"

            else
                "Loading the compiler…"

        Failed e ->
            "The compiler did not load: " ++ e

        Ready readyMs ->
            if m.compiling then
                "Compiling " ++ mainFile m ++ "…"

            else
                case m.outcome of
                    NotYet ->
                        "Compiler ready in " ++ s readyMs ++ "."

                    Compiled c ->
                        "Compiled " ++ mainFile m ++ " in " ++ s c.ms ++ " (" ++ s c.totalMs ++ " with the round trip)."

                    Problems p ->
                        let
                            n =
                                List.length p.problems
                        in
                        String.fromInt n
                            ++ (if n == 1 then
                                    " problem"

                                else
                                    " problems"
                               )
                            ++ " in "
                            ++ s p.ms
                            ++ "."

                    Crashed _ ->
                        "The compiler stopped."
