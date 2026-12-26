module Packages exposing (Entry, Handlers, Model, catalog, init, loading, view)

{-| PG-5: the package picker: a search box over the package list (name and summary), a version for each result, and the
project's own packages with Remove. The project file (elm.json or firmiana.json) is the truth: what is listed as in the project
is read from its text, so typing in the file changes the picker, and a picker change writes the file.
-}

import Clock
import Html exposing (Html, button, div, input, li, pre, span, text, ul)
import Html.Attributes as A exposing (class, id)
import Html.Events exposing (onClick, onInput)
import Json.Decode as D


type alias Entry =
    { name : String, summary : String, version : String }


type Catalog
    = NotAsked
    | Loading
    | Loaded { entries : List Entry, fetchedAt : Maybe Int, now : Int, problem : Maybe String }


type alias Model =
    { open : Bool
    , query : String
    , catalog : Catalog
    , busy : Maybe String -- what is being done to the project's packages
    , message : Maybe { ok : Bool, text : String }
    }


init : Model
init =
    { open = False, query = "", catalog = NotAsked, busy = Nothing, message = Nothing }


loading : Model -> Model
loading m =
    { m | catalog = Loading }


{-| The list from the glue: {ok, error, fetchedAt, now, packages}. A failed fetch keeps the list it has.
-}
catalog : D.Value -> Model -> Model
catalog v m =
    let
        entry =
            D.map3 Entry (D.field "name" D.string) (D.field "summary" D.string) (D.field "version" D.string)

        entries =
            D.decodeValue (D.field "packages" (D.list entry)) v |> Result.withDefault []

        kept =
            case ( entries, m.catalog ) of
                ( [], Loaded old ) ->
                    old.entries

                _ ->
                    entries
    in
    { m
        | catalog =
            Loaded
                { entries = kept
                , fetchedAt = D.decodeValue (D.field "fetchedAt" D.int) v |> Result.toMaybe
                , now = D.decodeValue (D.field "now" D.int) v |> Result.withDefault 0
                , problem = D.decodeValue (D.field "error" D.string) v |> Result.toMaybe
                }
    }



-- THE PROJECT FILE


{-| The direct dependencies that the project file names (a package's file: its dependencies), or why they cannot be read.
-}
direct : String -> Result String (List ( String, String ))
direct file =
    let
        versions =
            D.keyValuePairs D.string
    in
    D.decodeString (D.field "dependencies" (D.oneOf [ D.field "direct" versions, versions ])) file
        |> Result.mapError (\_ -> "The project file cannot be read: fix its text to use this list.")
        |> Result.map (List.sortBy Tuple.first)



-- VIEW


type alias Handlers msg =
    { close : msg
    , query : String -> msg
    , add : String -> msg
    , remove : String -> msg
    , refresh : msg
    }


view : Handlers msg -> { local : Bool, locked : Bool, fileName : String, file : String } -> Model -> Html msg
view handlers project m =
    let
        here =
            direct project.file

        frozen =
            project.locked || m.busy /= Nothing || (Result.toMaybe here == Nothing)
    in
    div [ id "packages-panel", class "packages" ]
        [ div [ class "history-head" ]
            [ text ("Packages (" ++ project.fileName ++ ")")
            , button [ id "packages-close", class "x", onClick handlers.close, A.title "Close" ] [ text "×" ]
            ]
        , input [ id "pkg-search", A.type_ "search", A.placeholder "Search packages by name or summary", A.value m.query, onInput handlers.query ] []
        , messageView m
        , results handlers frozen here m
        , div [ class "pkg-section" ] [ text "In this project" ]
        , case here of
            Ok [] ->
                div [ class "snap-hint" ] [ text "No packages." ]

            Ok list ->
                ul [ id "pkg-project", class "pkg-list" ]
                    (List.map
                        (\( name, version ) ->
                            li [ A.attribute "data-name" name ]
                                [ span [ class "pkg-name" ] [ text name ]
                                , span [ class "pkg-version" ] [ text version ]
                                , if name == "elm/core" then
                                    text ""

                                  else
                                    button [ class "pkg-remove", A.disabled frozen, onClick (handlers.remove name) ] [ text "Remove" ]
                                ]
                        )
                        list
                    )

            Err why ->
                div [ id "pkg-file-error", class "pkg-error" ] [ text why ]
        , footer handlers project.local m
        ]


messageView : Model -> Html msg
messageView m =
    case ( m.busy, m.message ) of
        ( Just doing, _ ) ->
            div [ id "pkg-busy", class "snap-hint" ] [ text doing ]

        ( Nothing, Just message ) ->
            if message.ok then
                div [ id "pkg-message", class "pkg-done" ] [ text message.text ]

            else
                pre [ id "pkg-message", class "pkg-error" ] [ text message.text ]

        _ ->
            text ""


results : Handlers msg -> Bool -> Result String (List ( String, String )) -> Model -> Html msg
results handlers frozen here m =
    case m.catalog of
        Loaded c ->
            let
                words =
                    -- Elm's words "" is [ "" ], which every package would match
                    String.words (String.toLower m.query) |> List.filter (\w -> w /= "")

                matches e =
                    let
                        all =
                            String.toLower (e.name ++ " " ++ e.summary)
                    in
                    List.all (\w -> String.contains w all) words

                -- names that match come before summaries that match
                rank e =
                    if List.all (\w -> String.contains w (String.toLower e.name)) words then
                        0

                    else
                        1

                found =
                    List.filter matches c.entries |> List.sortBy (\e -> ( rank e, e.name ))

                shown =
                    List.take 30 found

                present =
                    Result.withDefault [] here |> List.map Tuple.first
            in
            if List.isEmpty words then
                div [ id "pkg-count", class "snap-hint" ] [ text ("Type to search " ++ String.fromInt (List.length c.entries) ++ " packages.") ]

            else if List.isEmpty found then
                div [ id "pkg-none", class "snap-hint" ] [ text "No package in the list matches." ]

            else
                div []
                    [ ul [ id "pkg-results", class "pkg-list" ]
                        (List.map
                            (\e ->
                                li [ A.attribute "data-name" e.name ]
                                    [ span [ class "pkg-name" ] [ text e.name ]
                                    , span [ class "pkg-version" ] [ text e.version ]
                                    , if List.member e.name present then
                                        span [ class "pkg-present" ] [ text "in the project" ]

                                      else
                                        button [ class "pkg-add", A.disabled frozen, onClick (handlers.add e.name) ] [ text "Add" ]
                                    , div [ class "pkg-summary" ] [ text e.summary ]
                                    ]
                            )
                            shown
                        )
                    , if List.length found > List.length shown then
                        div [ class "snap-hint" ] [ text (String.fromInt (List.length found - List.length shown) ++ " more: add a word to narrow them.") ]

                      else
                        text ""
                    ]

        _ ->
            div [ class "snap-hint" ] [ text "Getting the package list…" ]


footer : Handlers msg -> Bool -> Model -> Html msg
footer handlers local m =
    if local then
        div [ class "pkg-footer" ]
            (case m.catalog of
                Loaded c ->
                    [ span [ id "pkg-age" ]
                        [ text
                            (case c.fetchedAt of
                                Just t ->
                                    "List from package.elm-lang.org, fetched " ++ Clock.ago c.now t ++ ". "

                                Nothing ->
                                    "No package list yet. "
                            )
                        ]
                    , button [ id "pkg-refresh", onClick handlers.refresh ] [ text "Refresh" ]
                    , case c.problem of
                        Just why ->
                            div [ id "pkg-list-error", class "pkg-error" ] [ text why ]

                        Nothing ->
                            text ""
                    , div [] [ text "These are Elm packages; there is no firmiana-lang package index yet." ]
                    ]

                _ ->
                    []
            )

    else
        div [ id "pkg-online-note", class "pkg-footer" ]
            [ text "This page lists the packages it can compile. For any other package use the local playground: fmn playground."
            , case m.catalog of
                Loaded c ->
                    case c.problem of
                        Just why ->
                            div [ id "pkg-list-error", class "pkg-error" ] [ text why ]

                        Nothing ->
                            text ""

                _ ->
                    text ""
            ]
