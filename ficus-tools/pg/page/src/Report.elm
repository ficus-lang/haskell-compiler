module Report exposing (Chunk(..), Problem, Region, decoder, view)

{-| The data of `ficus make --report=json` (the same shape as Elm's): either
`{"type":"compile-errors","errors":[{path,name,problems:[{title,region,message}]}]}` or
`{"type":"error",path,title,message}`. A message is a list of strings and styled chunks.
-}

import Html exposing (Html, div, pre, span, text)
import Html.Attributes exposing (class, style)
import Html.Events exposing (onClick)
import Json.Decode as D


type alias Region =
    { line : Int, column : Int, endLine : Int, endColumn : Int }


type alias Problem =
    { path : Maybe String
    , moduleName : Maybe String
    , title : String
    , region : Maybe Region
    , message : List Chunk
    }


type Chunk
    = Plain String
    | Styled { string : String, color : Maybe String, bold : Bool, underline : Bool }


decoder : D.Decoder (List Problem)
decoder =
    D.field "type" D.string
        |> D.andThen
            (\t ->
                case t of
                    "compile-errors" ->
                        D.field "errors" (D.list fileProblems) |> D.map List.concat

                    _ ->
                        D.map3 (\p ti m -> [ Problem p Nothing ti Nothing m ])
                            (D.maybe (D.field "path" D.string))
                            (D.field "title" D.string)
                            (D.field "message" message)
            )


fileProblems : D.Decoder (List Problem)
fileProblems =
    D.map3 (\p n ps -> List.map (\f -> f p n) ps)
        (D.maybe (D.field "path" D.string))
        (D.maybe (D.field "name" D.string))
        (D.field "problems"
            (D.list
                (D.map3 (\ti r m p n -> Problem p n ti r m)
                    (D.field "title" D.string)
                    (D.maybe (D.field "region" region))
                    (D.field "message" message)
                )
            )
        )


region : D.Decoder Region
region =
    D.map4 Region
        (D.at [ "start", "line" ] D.int)
        (D.at [ "start", "column" ] D.int)
        (D.at [ "end", "line" ] D.int)
        (D.at [ "end", "column" ] D.int)


message : D.Decoder (List Chunk)
message =
    D.list
        (D.oneOf
            [ D.map Plain D.string
            , D.map4 (\s c b u -> Styled { string = s, color = c, bold = b, underline = u })
                (D.field "string" D.string)
                (D.field "color" (D.nullable D.string))
                (D.oneOf [ D.field "bold" D.bool, D.succeed False ])
                (D.oneOf [ D.field "underline" D.bool, D.succeed False ])
            ]
        )


{-| One problem; `goto` is given for a problem with a region in the edited file.
-}
view : Maybe (Region -> msg) -> Problem -> Html msg
view goto p =
    let
        place =
            case p.region of
                Just r ->
                    " " ++ Maybe.withDefault "" (Maybe.map fileName p.path) ++ ":" ++ String.fromInt r.line ++ ":" ++ String.fromInt r.column

                Nothing ->
                    Maybe.withDefault "" (Maybe.map (\f -> " " ++ fileName f) p.path)

        clickable =
            case ( goto, p.region ) of
                ( Just g, Just r ) ->
                    [ onClick (g r), class "goto" ]

                _ ->
                    []
    in
    div (class "problem" :: clickable)
        [ div [ class "problem-head" ] [ span [ class "problem-title" ] [ text p.title ], span [ class "problem-place" ] [ text place ] ]
        , pre [ class "problem-message" ] (List.map chunk p.message)
        ]


fileName : String -> String
fileName path =
    List.reverse (String.split "/" path) |> List.head |> Maybe.withDefault path


chunk : Chunk -> Html msg
chunk c =
    case c of
        Plain s ->
            text s

        Styled s ->
            span
                (List.filterMap identity
                    [ Maybe.map (\col -> class ("c-" ++ String.toLower col)) s.color
                    , if s.bold then
                        Just (style "font-weight" "bold")

                      else
                        Nothing
                    , if s.underline then
                        Just (style "text-decoration" "underline")

                      else
                        Nothing
                    ]
                )
                [ text s.string ]
