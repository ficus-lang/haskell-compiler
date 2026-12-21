module Project exposing
    ( Info
    , Module
    , Project
    , activeModule
    , addModule
    , decoder
    , encode
    , encodeModules
    , entry
    , files
    , info
    , isEntry
    , mainExt
    , moduleOfReportPath
    , modulesDecoder
    , new
    , normalisePath
    , removeModule
    , setActive
    , setActiveSource
    , setMainExt
    , size
    , srcPath
    )

{-| PG-2b: a playground project: a name and one or more modules, each a file under src/ (`path` is relative to src/:
"Main.elm", "Util.fic", "Data/Stack.elm"). The entry is Main.elm or Main.fic. The store (js/store.mjs) keeps projects as
the JSON of `encode`; share links and zip files carry the modules.
-}

import Json.Decode as D
import Json.Encode as E


type alias Module =
    { path : String, source : String }


type alias Project =
    { id : String
    , name : String
    , modules : List Module
    , active : String
    , created : Int
    , updated : Int
    , config : String -- PG-5: the project's elm.json; "" for the playground's own
    }


{-| What the project menu shows.
-}
type alias Info =
    { id : String, name : String, updated : Int }


info : Project -> Info
info p =
    { id = p.id, name = p.name, updated = p.updated }


new : { id : String, name : String, modules : List Module, now : Int } -> Project
new r =
    let
        modules =
            if List.isEmpty r.modules then
                [ { path = "Main.elm", source = "" } ]

            else
                r.modules

        active =
            List.filter isEntry modules ++ modules |> List.head |> Maybe.map .path |> Maybe.withDefault "Main.elm"
    in
    { id = r.id, name = r.name, modules = modules, active = active, created = r.now, updated = r.now, config = "" }


isEntry : Module -> Bool
isEntry m =
    m.path == "Main.elm" || m.path == "Main.fic"


{-| The module compiled as the program: Main.elm or Main.fic, else the first module.
-}
entry : Project -> Maybe Module
entry p =
    List.head (List.filter isEntry p.modules ++ p.modules)


mainExt : Project -> String
mainExt p =
    if List.any (\m -> m.path == "Main.fic") p.modules then
        "fic"

    else
        "elm"


{-| Main.elm becomes Main.fic or back.
-}
setMainExt : String -> Project -> Project
setMainExt ext p =
    let
        to =
            "Main." ++ ext

        rename m =
            if isEntry m then
                { m | path = to }

            else
                m
    in
    if List.any (\m -> m.path == to) p.modules then
        p

    else
        { p
            | modules = List.map rename p.modules
            , active =
                if p.active == "Main.elm" || p.active == "Main.fic" then
                    to

                else
                    p.active
        }


activeModule : Project -> Module
activeModule p =
    List.filter (\m -> m.path == p.active) p.modules ++ p.modules |> List.head |> Maybe.withDefault { path = "Main.elm", source = "" }


setActive : String -> Project -> Project
setActive path p =
    if List.any (\m -> m.path == path) p.modules then
        { p | active = path }

    else
        p


setActiveSource : String -> Project -> Project
setActiveSource s p =
    let
        a =
            (activeModule p).path
    in
    { p
        | modules =
            List.map
                (\m ->
                    if m.path == a then
                        { m | source = s }

                    else
                        m
                )
                p.modules
    }


{-| "Util", "Util.elm", "Data.Stack.fic" or "Data/Stack.fic" as a path relative to src/, or why not.
-}
normalisePath : String -> Result String String
normalisePath raw =
    let
        t =
            String.trim raw

        ( stem, ext ) =
            if String.endsWith ".elm" t then
                ( String.dropRight 4 t, "elm" )

            else if String.endsWith ".fic" t then
                ( String.dropRight 4 t, "fic" )

            else
                ( t, "elm" )

        segments =
            String.split "/" (String.replace "." "/" stem)

        good s =
            case String.uncons s of
                Just ( c, rest ) ->
                    Char.isUpper c && String.all (\x -> Char.isAlphaNum x || x == '_') rest

                Nothing ->
                    False
    in
    if List.all good segments then
        Ok (String.join "/" segments ++ "." ++ ext)

    else
        Err "A module name is capitalised words joined by dots, like Util or Data.Stack, optionally ending in .elm or .fic."


moduleName : String -> String
moduleName path =
    String.replace "/" "." (String.dropRight 4 path)


addModule : String -> Project -> Result String Project
addModule raw p =
    normalisePath raw
        |> Result.andThen
            (\path ->
                if List.any (\m -> String.dropRight 4 m.path == String.dropRight 4 path) p.modules then
                    Err ("The project already has a module " ++ moduleName path ++ ".")

                else
                    Ok
                        { p
                            | modules = p.modules ++ [ { path = path, source = "module " ++ moduleName path ++ " exposing (..)\n\n\n" } ]
                            , active = path
                        }
            )


removeModule : String -> Project -> Project
removeModule path p =
    let
        rest =
            List.filter (\m -> m.path /= path) p.modules
    in
    if List.isEmpty rest then
        p

    else
        { p
            | modules = rest
            , active =
                if p.active == path then
                    entry { p | modules = rest } |> Maybe.map .path |> Maybe.withDefault ""

                else
                    p.active
        }


srcPath : Module -> String
srcPath m =
    "src/" ++ m.path


{-| The files the compiler gets: src/PATH and the text.
-}
files : Project -> List ( String, String )
files p =
    List.map (\m -> ( srcPath m, m.source )) p.modules


{-| The module a problem of the compiler's report belongs to (its path ends in src/PATH).
-}
moduleOfReportPath : Project -> String -> Maybe Module
moduleOfReportPath p reportPath =
    List.filter (\m -> String.endsWith (srcPath m) reportPath) p.modules |> List.head


{-| Characters in all modules.
-}
size : List Module -> Int
size =
    List.foldl (\m n -> n + String.length m.source) 0



-- JSON


encodeModules : List Module -> E.Value
encodeModules =
    E.list (\m -> E.object [ ( "path", E.string m.path ), ( "source", E.string m.source ) ])


modulesDecoder : D.Decoder (List Module)
modulesDecoder =
    D.list (D.map2 Module (D.field "path" D.string) (D.field "source" D.string))


encode : Project -> E.Value
encode p =
    E.object
        [ ( "id", E.string p.id )
        , ( "name", E.string p.name )
        , ( "modules", encodeModules p.modules )
        , ( "active", E.string p.active )
        , ( "created", E.int p.created )
        , ( "updated", E.int p.updated )
        , ( "config", E.string p.config )
        ]


decoder : D.Decoder Project
decoder =
    D.map7 Project
        (D.field "id" D.string)
        (D.field "name" D.string)
        (D.field "modules" modulesDecoder)
        (D.field "active" D.string)
        (D.field "created" D.int)
        (D.field "updated" D.int)
        (D.oneOf [ D.field "config" D.string, D.succeed "" ])
