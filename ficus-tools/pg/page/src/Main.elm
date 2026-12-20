port module Main exposing (main)

{-| The playground page (PG-2; projects, autosave and history PG-2b). The editor is the custom element <fic-editor>
(vendor/codemirror.js); the compiler, the output frame, the store (IndexedDB), share links and files belong to js/glue.mjs.
This module owns the state; the glue only carries it out. Ports:

PG-5: the package picker (Packages.elm). The project file (elm.json, or ficus.json of a folder) is a tab beside the modules;
online it is each project's `config`, under `ficus playground` it is the folder's one. To the glue: {kind:"catalog", refresh}
| {kind:"packageEdit", op:"add"|"remove"|"switch", name, id, config}. From the glue: {kind:"catalog", ...} and {kind:"packageDone", op,
name, ok, text, config}.

To the glue: {kind:"compile", main, files:{path:text}, config} | {kind:"share", project} | {kind:"backend", id}
| {kind:"save", project, snapshot:{at,bytes,label}|null, drop:[at]} | {kind:"setLast", id} | {kind:"deleteProject", id}
| {kind:"listHistory", id} | {kind:"loadSnapshot", id, at} | {kind:"dropSnapshots", id, drop:[at]} | {kind:"download", project}
| {kind:"draft", project} (when the project or the tab in the editor changes; see "Saving") | {kind:"theme", choice}
| {kind:"editHere", id}.

From the glue: {kind:"progress", loaded, total} | {kind:"ready", ms, backend} | {kind:"failed", message}
| {kind:"result", ok, ms, totalMs, report, text} | {kind:"shared", url} | {kind:"runtime", message} | {kind:"console", text}
| {kind:"compileKey"} | {kind:"load", name, modules} (a share link pasted into the open page) | {kind:"flush"} (the page is
being hidden: save now) | {kind:"saved", ok, error, full} | {kind:"storage", state} (state "asking", "persistent" or "best-effort") | {kind:"history", id, items}
| {kind:"snapshot", id, at, modules} | {kind:"opened", name, modules} | {kind:"openFailed", message}
| {kind:"lock", id, locked, project} (PG-4, js/guard.mjs: the project is edited in another tab, so this page is read-only;
or it is this page's again, and `project` is the newest stored copy or null).

PG-3, the local playground (`ficus playground`): the flag `disk` names the project that is the folder on disk (js/disk.mjs
keeps its files in step with each save). From the glue: {kind:"diskChanged", paths} (files changed outside the page: the
banner offers to load them) | {kind:"diskModules", modules} (the files on disk, after Load). To the glue: {kind:"diskReload"}
| {kind:"diskKeep"} (keep the page's text: the next save writes over the files).

Saving: an edit schedules a save 1 s later (a later edit moves it); a structural change (new project, module, rename,
restore) saves at once; the glue asks for a save when the page is hidden. Elm's outgoing port delivers one message a
tick, too late for a page being closed, so the glue also writes a draft to localStorage then: the last project it heard
of (a save or a draft) with the editor's text (data-project, data-path on <fic-editor> say whose). A save writes the project and, when its modules
changed since the last snapshot, a snapshot (History decides which of the 20 to keep).

-}

import Browser
import Clock
import Guard
import History
import Html exposing (Html, button, div, header, iframe, input, label, li, node, option, pre, select, span, text, ul)
import Html.Attributes as A exposing (class, id, selected, value)
import Html.Events exposing (on, onClick, onInput)
import Html.Keyed as Keyed
import Json.Decode as D
import Json.Encode as E
import Packages
import Process
import Project exposing (Module, Project)
import Report
import Task
import Theme
import Time


port toJs : E.Value -> Cmd msg


port fromJs : (D.Value -> msg) -> Sub msg


type alias Example =
    { id : String, title : String, ext : String, source : String }


type alias Stored =
    { projects : List Project, last : Maybe String }


type alias Flags =
    { examples : List Example
    , backends : List { id : String, title : String }
    , now : Int
    , tz : Int
    , storage : { available : Bool, reason : String, persisted : Bool }
    , stored : Maybe Stored
    , shared : Maybe { name : String, modules : List Module, config : String }
    , disk : Maybe { id : String, dir : String }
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


{-| PG-6: a curated version the project could switch to, instead of the one its elm.json names.
-}
type alias Offer =
    { name : String, from : String, to : String }


type alias Storage =
    { available : Bool
    , problem : Maybe String
    , persist : String -- "", "asking", "persistent" or "best-effort": navigator.storage.persist()
    , savedAt : Maybe Int
    }


type Dialog
    = NoDialog
    | Renaming String
    | AddingModule String (Maybe String)
    | ConfirmDeleteProject
    | ConfirmDeleteModule String


type alias HistoryView =
    { preview : Maybe { at : Int, modules : List Module } }


type alias Model =
    { examples : List Example
    , examplesKey : Int
    , backends : List { id : String, title : String }
    , backend : String
    , project : Project
    , others : List Project
    , seq : Int
    , docId : Int
    , goto : Maybe ( Int, Report.Region )
    , compiler : Compiler
    , compiling : Bool
    , queued : Bool
    , outcome : Outcome
    , shareUrl : Maybe String
    , runtime : Maybe String
    , console : List String
    , now : Int
    , tz : Int
    , editSeq : Int
    , dirty : Bool
    , snapDirty : Bool
    , history : List History.Snap
    , historyView : Maybe HistoryView
    , dialog : Dialog
    , notice : Maybe String
    , storage : Storage
    , disk : Maybe { id : String, dir : String }
    , diskChanged : List String
    , theme : String
    , locked : Bool
    , defaultConfig : String
    , folderConfig : Maybe String -- the folder's project file (under `ficus playground`)
    , configName : String
    , packages : Packages.Model
    , offer : List Offer -- PG-6
    }


type Msg
    = FromJs D.Value
    | Tick Time.Posix
    | Edited String
    | AutosaveDue Int
    | CompileNow
    | PickExample String
    | PickExt String
    | PickBackend String
    | Share
    | Goto String Report.Region
    | PickProject String
    | NewProject
    | StartRename
    | RenameInput String
    | RenameDone
    | AskDeleteProject
    | AskDeleteModule String
    | ConfirmYes
    | CloseDialog
    | PickTab String
    | StartAddModule
    | AddModuleInput String
    | AddModuleDone
    | ToggleHistory
    | ViewSnapshot Int
    | RestoreSnapshot
    | Download
    | DismissNotice
    | DiskReload
    | DiskKeep
    | PickTheme String
    | EditHere
    | TogglePackages
    | PkgQuery String
    | PkgAdd String
    | PkgRemove String
    | PkgSwitch
    | PkgRefresh


main : Program D.Value Model Msg
main =
    Browser.element
        { init = init
        , update = update
        , view = view
        , subscriptions = \_ -> Sub.batch [ fromJs FromJs, Time.every 1000 Tick ]
        }



-- FLAGS AND INIT


flagsDecoder : D.Decoder Flags
flagsDecoder =
    D.map8 Flags
        (D.field "examples" (D.list (D.map4 Example (D.field "id" D.string) (D.field "title" D.string) (D.field "ext" D.string) (D.field "source" D.string))))
        (D.field "backends" (D.list (D.map2 (\i t -> { id = i, title = t }) (D.field "id" D.string) (D.field "title" D.string))))
        (D.field "now" D.int)
        (D.field "tz" D.int)
        (D.field "storage"
            (D.map3 (\a r p -> { available = a, reason = r, persisted = p })
                (D.field "available" D.bool)
                (D.field "reason" D.string)
                (D.field "persisted" D.bool)
            )
        )
        (D.field "stored" (D.nullable (D.map2 Stored (D.field "projects" (D.list Project.decoder)) (D.field "last" (D.nullable D.string)))))
        (D.field "shared" (D.nullable sharedDecoder))
        (D.oneOf [ D.field "disk" (D.nullable (D.map2 (\i d -> { id = i, dir = d }) (D.field "id" D.string) (D.field "dir" D.string))), D.succeed Nothing ])


sharedDecoder : D.Decoder { name : String, modules : List Module, config : String }
sharedDecoder =
    D.map3 (\n ms c -> { name = n, modules = ms, config = c })
        (D.field "name" D.string)
        (D.field "modules" Project.modulesDecoder)
        (D.oneOf [ D.field "config" D.string, D.succeed "" ])


noProject : Project
noProject =
    { id = "", name = "", modules = [], active = "", created = 0, updated = 0, config = "" }


init : D.Value -> ( Model, Cmd Msg )
init raw =
    let
        flags =
            D.decodeValue flagsDecoder raw
                |> Result.withDefault
                    { examples = []
                    , backends = []
                    , now = 0
                    , tz = 0
                    , storage = { available = False, reason = "the page could not read its start data", persisted = False }
                    , stored = Nothing
                    , shared = Nothing
                    , disk = Nothing
                    }

        projects =
            flags.stored |> Maybe.map .projects |> Maybe.withDefault [] |> newestFirst

        lastOne =
            case flags.stored |> Maybe.andThen .last of
                Just l ->
                    List.filter (\p -> p.id == l) projects ++ projects |> List.head

                Nothing ->
                    List.head projects

        defaultConfig =
            D.decodeValue (D.field "config" D.string) raw |> Result.withDefault ""

        m0 =
            { examples = flags.examples
            , examplesKey = 0
            , backends = flags.backends
            , backend = List.head flags.backends |> Maybe.map .id |> Maybe.withDefault "worker"
            , project = Maybe.withDefault noProject lastOne
            , others = List.filter (\p -> Just p.id /= Maybe.map .id lastOne) projects
            , seq = 0
            , docId = 1
            , goto = Nothing
            , compiler = Loading 0 0
            , compiling = False
            , queued = False
            , outcome = NotYet
            , shareUrl = Nothing
            , runtime = Nothing
            , console = []
            , now = flags.now
            , tz = flags.tz
            , editSeq = 0
            , dirty = False
            , snapDirty = False
            , history = []
            , historyView = Nothing
            , dialog = NoDialog
            , notice = Nothing
            , storage =
                { available = flags.storage.available
                , problem =
                    if flags.storage.available then
                        Nothing

                    else
                        Just flags.storage.reason
                , persist =
                    if flags.storage.persisted then
                        "persistent"

                    else
                        ""
                , savedAt = Nothing
                }
            , disk = flags.disk
            , diskChanged = []
            , theme = D.decodeValue (D.field "theme" D.string) raw |> Result.withDefault "system"
            , locked = False
            , defaultConfig = defaultConfig
            , folderConfig = Maybe.map (\_ -> defaultConfig) flags.disk
            , configName = D.decodeValue (D.field "configName" D.string) raw |> Result.withDefault "elm.json"
            , packages = Packages.init
            , offer = []
            }
    in
    case ( flags.shared, lastOne ) of
        ( Just s, _ ) ->
            openNew s.name s.modules s.config m0
                |> andThen (\m1 -> ( { m1 | notice = Just "Opened the shared program as a new project." }, Cmd.none ))

        ( Nothing, Just p ) ->
            ( { m0 | notice = Just ("Restored your work from " ++ Clock.hhmm flags.tz p.updated ++ ".") }
            , Cmd.batch [ listHistory p.id, send "setLast" [ ( "id", E.string p.id ) ], send "draft" [ ( "project", Project.encode p ) ] ]
            )

        ( Nothing, Nothing ) ->
            case flags.examples of
                e :: _ ->
                    openNew e.title [ { path = "Main." ++ e.ext, source = e.source } ] "" m0

                [] ->
                    openNew "Untitled" [ helloModule ] "" m0


{-| Newest first; ties by id, so the order does not depend on which project is current (the menu's options keep their
places when the current project changes).
-}
newestFirst : List Project -> List Project
newestFirst =
    List.sortWith
        (\a b ->
            case compare b.updated a.updated of
                EQ ->
                    compare a.id b.id

                o ->
                    o
        )



-- COMMANDS TO THE GLUE


send : String -> List ( String, E.Value ) -> Cmd msg
send kind fields =
    toJs (E.object (( "kind", E.string kind ) :: fields))


listHistory : String -> Cmd msg
listHistory pid =
    send "listHistory" [ ( "id", E.string pid ) ]


{-| The text of the project file: the folder's, or the project's own.
-}
configText : Model -> String
configText m =
    case m.folderConfig of
        Just t ->
            t

        Nothing ->
            if m.project.config == "" then
                m.defaultConfig

            else
                m.project.config


setConfig : String -> Model -> Model
setConfig s m =
    case m.folderConfig of
        Just _ ->
            { m | folderConfig = Just s }

        Nothing ->
            let
                p =
                    m.project
            in
            { m
                | project =
                    { p
                        | config =
                            if s == m.defaultConfig then
                                ""

                            else
                                s
                    }
            }


showsFile : Model -> Bool
showsFile m =
    m.project.active == m.configName


{-| What the editor shows: a module, or the project file.
-}
shown : Model -> Module
shown m =
    if showsFile m then
        { path = m.configName, source = configText m }

    else
        Project.activeModule m.project


entryFile : Model -> String
entryFile m =
    Project.entry m.project |> Maybe.map Project.srcPath |> Maybe.withDefault "src/Main.elm"


compile : Model -> ( Model, Cmd Msg )
compile m =
    case m.compiler of
        Ready _ ->
            if m.compiling then
                ( { m | queued = True }, Cmd.none )

            else
                ( { m | compiling = True, queued = False }
                , send "compile"
                    [ ( "main", E.string (entryFile m) )
                    , ( "files", E.object (List.map (\( p, s ) -> ( p, E.string s )) (Project.files m.project)) )
                    , ( "config", E.string (configText m) )
                    ]
                )

        _ ->
            ( m, Cmd.none )


{-| Write the project (and a snapshot when its modules changed since the last one).
-}
save : String -> Model -> ( Model, Cmd Msg )
save label m =
    if m.locked then
        ( { m | dirty = False, snapDirty = False }, Cmd.none )

    else
        write label m


write : String -> Model -> ( Model, Cmd Msg )
write label m =
    let
        p0 =
            m.project

        p =
            { p0 | updated = m.now }

        ( history, snapshot, drop ) =
            if m.snapDirty then
                let
                    ( h, d ) =
                        History.add { at = m.now, bytes = Project.size p.modules, label = label } m.history
                in
                ( h, List.reverse h |> List.head, d )

            else
                ( m.history, Nothing, [] )
    in
    ( { m | project = p, history = history, dirty = False, snapDirty = False }
    , send "save"
        [ ( "project", Project.encode p )
        , ( "config", Maybe.map E.string m.folderConfig |> Maybe.withDefault E.null )
        , ( "snapshot"
          , case snapshot of
                Just s ->
                    E.object [ ( "at", E.int s.at ), ( "bytes", E.int s.bytes ), ( "label", E.string s.label ) ]

                Nothing ->
                    E.null
          )
        , ( "drop", E.list E.int drop )
        ]
    )


{-| A structural change: save now (`modules`: the modules changed, so a snapshot too).
-}
changed : Bool -> Model -> ( Model, Cmd Msg )
changed modules m =
    save ""
        { m
            | dirty = True
            , snapDirty = m.snapDirty || modules
            , shareUrl = Nothing
        }


saveIfDirty : Model -> ( Model, Cmd Msg )
saveIfDirty m =
    if m.dirty && m.project.id /= "" then
        save "" m

    else
        ( m, Cmd.none )


andThen : (Model -> ( Model, Cmd Msg )) -> ( Model, Cmd Msg ) -> ( Model, Cmd Msg )
andThen f ( m, c ) =
    let
        ( m2, c2 ) =
            f m
    in
    ( m2, Cmd.batch [ c, c2 ] )


freshId : Model -> ( String, Model )
freshId m =
    ( "p" ++ String.fromInt m.now ++ "-" ++ String.fromInt m.seq, { m | seq = m.seq + 1 } )


{-| Leave the current project (saved) for another one, shown in the editor and compiled.
-}
switchTo : Project -> Model -> ( Model, Cmd Msg )
switchTo target m0 =
    saveIfDirty m0
        |> andThen
            (\m ->
                let
                    others =
                        List.filter (\p -> p.id /= target.id && p.id /= m.project.id) m.others
                            ++ (if m.project.id == "" || m.project.id == target.id then
                                    []

                                else
                                    [ m.project ]
                               )
                in
                compile
                    { m
                        | project = target
                        , others = newestFirst others
                        , history = []
                        , historyView = Nothing
                        , dialog = NoDialog
                        , docId = m.docId + 1
                        , outcome = NotYet
                        , shareUrl = Nothing
                        , runtime = Nothing
                        , console = []
                        , dirty = False
                        , snapDirty = False
                        , locked = False
                    }
            )
        |> andThen
            (\m ->
                ( m
                , Cmd.batch
                    [ listHistory target.id
                    , send "setLast" [ ( "id", E.string target.id ) ]
                    , send "draft" [ ( "project", Project.encode target ) ]
                    ]
                )
            )


{-| A new project (an example, an opened file, a share link), never over the user's work.
-}
openNew : String -> List Module -> String -> Model -> ( Model, Cmd Msg )
openNew name modules config m =
    let
        ( pid, m1 ) =
            freshId m

        p =
            Project.new { id = pid, name = uniqueName name m1, modules = modules, now = m.now }
    in
    switchTo { p | config = config } m1 |> andThen (changed True)


uniqueName : String -> Model -> String
uniqueName base m =
    let
        names =
            List.map .name (m.project :: m.others)

        go n =
            let
                c =
                    base ++ " (" ++ String.fromInt n ++ ")"
            in
            if List.member c names then
                go (n + 1)

            else
                c
    in
    if List.member base names then
        go 2

    else
        base


helloModule : Module
helloModule =
    { path = "Main.elm"
    , source = "module Main exposing (main)\n\nimport Html exposing (text)\n\n\nmain =\n    text \"Hello!\"\n"
    }



-- UPDATE


update : Msg -> Model -> ( Model, Cmd Msg )
update msg m =
    case msg of
        Tick t ->
            ( { m | now = Time.posixToMillis t }, Cmd.none )

        Edited s ->
            if m.locked || s == (shown m).source then
                ( m, Cmd.none )

            else
                let
                    edited =
                        if showsFile m then
                            setConfig s m

                        else
                            { m | project = Project.setActiveSource s m.project, snapDirty = True }
                in
                ( { edited
                    | shareUrl = Nothing
                    , dirty = True
                    , editSeq = m.editSeq + 1
                  }
                , Process.sleep 1000 |> Task.perform (\_ -> AutosaveDue (m.editSeq + 1))
                )

        AutosaveDue n ->
            if n == m.editSeq then
                saveIfDirty m

            else
                ( m, Cmd.none )

        CompileNow ->
            compile m

        PickExample i ->
            case List.filter (\e -> e.id == i) m.examples of
                e :: _ ->
                    openNew e.title [ { path = "Main." ++ e.ext, source = e.source } ] "" { m | examplesKey = m.examplesKey + 1 }

                [] ->
                    ( m, Cmd.none )

        PickExt e ->
            changed True { m | project = Project.setMainExt e m.project }

        PickBackend b ->
            ( { m | backend = b, compiler = Loading 0 0, compiling = False, queued = False }
            , send "backend" [ ( "id", E.string b ) ]
            )

        Share ->
            ( m, send "share" [ ( "project", Project.encode m.project ) ] )

        Goto path r ->
            let
                p =
                    Project.setActive path m.project
            in
            ( { m
                | project = p
                , docId =
                    if p.active /= m.project.active then
                        m.docId + 1

                    else
                        m.docId
                , goto = Just ( Maybe.withDefault 0 (Maybe.map Tuple.first m.goto) + 1, r )
              }
            , Cmd.none
            )

        PickProject pid ->
            case List.filter (\p -> p.id == pid) m.others of
                p :: _ ->
                    switchTo p m

                [] ->
                    ( m, Cmd.none )

        NewProject ->
            openNew "Untitled" [ helloModule ] "" m

        StartRename ->
            ( { m | dialog = Renaming m.project.name }, Cmd.none )

        RenameInput s ->
            ( { m | dialog = Renaming s }, Cmd.none )

        RenameDone ->
            case m.dialog of
                Renaming s ->
                    if String.trim s == "" || String.trim s == m.project.name then
                        ( { m | dialog = NoDialog }, Cmd.none )

                    else
                        let
                            p =
                                m.project
                        in
                        changed False { m | dialog = NoDialog, project = { p | name = uniqueName (String.trim s) m } }

                _ ->
                    ( m, Cmd.none )

        AskDeleteProject ->
            ( { m | dialog = ConfirmDeleteProject }, Cmd.none )

        AskDeleteModule path ->
            ( { m | dialog = ConfirmDeleteModule path }, Cmd.none )

        ConfirmYes ->
            case m.dialog of
                ConfirmDeleteProject ->
                    deleteProject { m | dialog = NoDialog }

                ConfirmDeleteModule path ->
                    changed True { m | dialog = NoDialog, project = Project.removeModule path m.project, docId = m.docId + 1 }

                _ ->
                    ( { m | dialog = NoDialog }, Cmd.none )

        CloseDialog ->
            ( { m | dialog = NoDialog }, Cmd.none )

        PickTab path ->
            if path == m.project.active then
                ( m, Cmd.none )

            else
                let
                    p0 =
                        m.project

                    p =
                        if path == m.configName then
                            { p0 | active = path }

                        else
                            Project.setActive path p0
                in
                ( { m | project = p, docId = m.docId + 1, dirty = not m.locked }, send "draft" [ ( "project", Project.encode p ) ] )

        StartAddModule ->
            ( { m | dialog = AddingModule "" Nothing }, Cmd.none )

        AddModuleInput s ->
            ( { m | dialog = AddingModule s Nothing }, Cmd.none )

        AddModuleDone ->
            case m.dialog of
                AddingModule s _ ->
                    case Project.addModule s m.project of
                        Ok p ->
                            changed True { m | project = p, dialog = NoDialog, docId = m.docId + 1 }

                        Err e ->
                            ( { m | dialog = AddingModule s (Just e) }, Cmd.none )

                _ ->
                    ( m, Cmd.none )

        ToggleHistory ->
            let
                packages =
                    m.packages
            in
            case m.historyView of
                Just _ ->
                    ( { m | historyView = Nothing }, Cmd.none )

                Nothing ->
                    -- save first, so the newest snapshot is the text in the editor
                    saveIfDirty { m | historyView = Just { preview = Nothing }, packages = { packages | open = False } }
                        |> andThen (\m2 -> ( m2, listHistory m2.project.id ))

        ViewSnapshot at ->
            ( m, send "loadSnapshot" [ ( "id", E.string m.project.id ), ( "at", E.int at ) ] )

        RestoreSnapshot ->
            case m.historyView |> Maybe.andThen .preview of
                Just snap ->
                    -- the text being replaced becomes a snapshot first (labelled, so the next autosave keeps it)
                    save "before restore" { m | dirty = True, snapDirty = True }
                        |> andThen
                            (\m2 ->
                                let
                                    p =
                                        m2.project

                                    restored =
                                        { p
                                            | modules = snap.modules
                                            , active = Project.entry { p | modules = snap.modules } |> Maybe.map .path |> Maybe.withDefault p.active
                                        }
                                in
                                changed False
                                    { m2
                                        | project = restored
                                        , docId = m2.docId + 1
                                        , historyView = Nothing
                                        , notice = Just ("Restored the snapshot from " ++ Clock.dateTime m.tz m.now snap.at ++ ".")
                                    }
                            )
                        |> andThen compile

                Nothing ->
                    ( m, Cmd.none )

        Download ->
            saveIfDirty m |> andThen (\m2 -> ( m2, send "download" [ ( "project", Project.encode m2.project ), ( "config", E.string (configText m2) ) ] ))

        DismissNotice ->
            ( { m | notice = Nothing }, Cmd.none )

        DiskReload ->
            ( m, send "diskReload" [] )

        DiskKeep ->
            ( { m | diskChanged = [] }, send "diskKeep" [] )

        PickTheme c ->
            ( { m | theme = c }, send "theme" [ ( "choice", E.string c ) ] )

        EditHere ->
            ( m, send "editHere" [ ( "id", E.string m.project.id ) ] )

        TogglePackages ->
            let
                packages =
                    m.packages

                open =
                    not packages.open

                next =
                    { m | packages = { packages | open = open, message = Nothing }, historyView = Nothing }
            in
            if open && packages.catalog == Packages.init.catalog then
                ( { next | packages = Packages.loading next.packages }, send "catalog" [ ( "refresh", E.bool False ) ] )

            else
                ( next, Cmd.none )

        PkgQuery q ->
            let
                packages =
                    m.packages
            in
            ( { m | packages = { packages | query = q } }, Cmd.none )

        PkgAdd name ->
            editPackages "add" "Adding " name m

        PkgSwitch ->
            editPackages "switch" "Switching to the curated versions" "" m

        PkgRemove name ->
            editPackages "remove" "Removing " name m

        PkgRefresh ->
            ( m, send "catalog" [ ( "refresh", E.bool True ) ] )

        FromJs v ->
            case D.decodeValue (D.field "kind" D.string) v of
                Ok kind ->
                    fromGlue kind v m

                Err _ ->
                    ( m, Cmd.none )


editPackages : String -> String -> String -> Model -> ( Model, Cmd Msg )
editPackages op doing name m0 =
    if m0.locked || m0.packages.busy /= Nothing then
        ( m0, Cmd.none )

    else
        saveIfDirty m0
            |> andThen
                (\m ->
                    let
                        packages =
                            m.packages
                    in
                    ( { m | packages = { packages | busy = Just (doing ++ name ++ "…"), message = Nothing } }
                    , send "packageEdit" [ ( "op", E.string op ), ( "name", E.string name ), ( "id", E.string m.project.id ), ( "config", E.string (configText m) ) ]
                    )
                )


packageDone : D.Value -> Model -> ( Model, Cmd Msg )
packageDone v m =
    let
        field name =
            D.decodeValue (D.field name D.string) v |> Result.withDefault ""

        ok =
            D.decodeValue (D.field "ok" D.bool) v == Ok True

        packages =
            m.packages

        switched =
            field "op" == "switch"

        message =
            if not ok then
                field "text"

            else if switched then
                "Switched to the curated versions."

            else
                (if field "op" == "add" then
                    "Added "

                 else
                    "Removed "
                )
                    ++ field "name"
                    ++ "."

        done =
            { m | packages = { packages | busy = Nothing, message = Just { ok = ok, text = message } } }

        applies =
            done.folderConfig /= Nothing || done.project.id == field "id"
    in
    if ok && field "config" /= "" && applies then
        let
            next =
                setConfig (field "config") done
        in
        changed False { next | docId = next.docId + 1, offer = [] }
            |> andThen
                (if switched then
                    compile

                 else
                    \m1 -> ( m1, Cmd.none )
                )

    else
        ( done, Cmd.none )


deleteProject : Model -> ( Model, Cmd Msg )
deleteProject m =
    let
        gone =
            m.project

        -- the current project is dropped, not saved
        m1 =
            { m | dirty = False, snapDirty = False, project = noProject }
    in
    (case newestFirst m.others of
        next :: _ ->
            switchTo next m1

        [] ->
            openNew "Untitled" [ helloModule ] "" m1
    )
        |> andThen (\m2 -> ( { m2 | notice = Just ("Deleted the project " ++ gone.name ++ ".") }, send "deleteProject" [ ( "id", E.string gone.id ) ] ))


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
                    { m
                        | compiling = False
                        , outcome = outcome
                        , runtime = Nothing
                        , console = []
                        , offer = get "offer" (D.list offerDecoder) |> Result.withDefault []
                    }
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
            case D.decodeValue sharedDecoder v of
                Ok s ->
                    openNew s.name s.modules s.config m |> andThen (\m2 -> ( { m2 | notice = Just "Opened the shared program as a new project." }, Cmd.none ))

                Err _ ->
                    ( m, Cmd.none )

        "opened" ->
            case D.decodeValue sharedDecoder v of
                Ok s ->
                    openNew s.name s.modules s.config m
                        |> andThen (\m2 -> ( { m2 | notice = Just ("Opened " ++ s.name ++ " as a new project (" ++ plural (List.length s.modules) "module" ++ ").") }, Cmd.none ))

                Err _ ->
                    ( m, Cmd.none )

        "openFailed" ->
            ( { m | notice = Just ("Could not open: " ++ (get "message" D.string |> Result.withDefault "?")) }, Cmd.none )

        "flush" ->
            saveIfDirty m

        "saved" ->
            let
                s =
                    m.storage
            in
            if get "ok" D.bool == Ok True then
                ( { m | storage = { s | savedAt = Just m.now, problem = Nothing } }, Cmd.none )

            else
                ( { m
                    | storage =
                        { s
                            | problem =
                                Just
                                    (if get "full" D.bool == Ok True then
                                        "the browser's storage for this page is full"

                                     else
                                        get "error" D.string |> Result.withDefault "saving failed"
                                    )
                        }
                  }
                , Cmd.none
                )

        "storage" ->
            let
                s =
                    m.storage
            in
            ( { m | storage = { s | persist = get "state" D.string |> Result.withDefault s.persist } }, Cmd.none )

        "history" ->
            if get "id" D.string == Ok m.project.id then
                let
                    items =
                        get "items" (D.list snapDecoder) |> Result.withDefault []

                    known =
                        List.map .at items

                    merged =
                        items ++ List.filter (\s -> not (List.member s.at known)) m.history |> List.sortBy .at

                    ( kept, drop ) =
                        History.thin m.now merged
                in
                ( { m | history = kept }
                , if List.isEmpty drop then
                    Cmd.none

                  else
                    send "dropSnapshots" [ ( "id", E.string m.project.id ), ( "drop", E.list E.int drop ) ]
                )

            else
                ( m, Cmd.none )

        "diskChanged" ->
            ( { m | diskChanged = get "paths" (D.list D.string) |> Result.withDefault [] }, Cmd.none )

        "catalog" ->
            ( { m | packages = Packages.catalog v m.packages }, Cmd.none )

        "packageDone" ->
            packageDone v m

        "diskModules" ->
            let
                loaded =
                    case get "config" D.string of
                        Ok c ->
                            { m | folderConfig = Just c, docId = m.docId + 1 }

                        Err _ ->
                            m
            in
            case ( get "modules" Project.modulesDecoder, m.disk ) of
                ( Ok modules, Just d ) ->
                    if m.project.id == d.id then
                        let
                            p0 =
                                m.project

                            active =
                                if p0.active == m.configName || List.any (\md -> md.path == p0.active) modules then
                                    p0.active

                                else
                                    (Project.new { id = p0.id, name = p0.name, modules = modules, now = m.now }).active
                        in
                        changed True
                            { loaded
                                | project = { p0 | modules = modules, active = active }
                                , diskChanged = []
                                , docId = loaded.docId + 1
                                , notice = Just "Loaded the files from disk."
                            }
                            |> andThen compile

                    else
                        ( { loaded | diskChanged = [] }, Cmd.none )

                _ ->
                    ( m, Cmd.none )

        "lock" ->
            if get "id" D.string /= Ok m.project.id then
                ( m, Cmd.none )

            else if get "locked" D.bool == Ok True then
                ( { m | locked = True, dirty = False, snapDirty = False, dialog = NoDialog, diskChanged = [] }, Cmd.none )

            else
                case get "config" D.string of
                    Ok c ->
                        takeOver m.locked (get "project" Project.decoder |> Result.toMaybe) { m | locked = False, folderConfig = Just c, docId = m.docId + 1 }

                    Err _ ->
                        takeOver m.locked (get "project" Project.decoder |> Result.toMaybe) { m | locked = False }

        "snapshot" ->
            case ( get "id" D.string, get "at" D.int, get "modules" Project.modulesDecoder ) of
                ( Ok pid, Ok at, Ok modules ) ->
                    if pid == m.project.id && m.historyView /= Nothing then
                        ( { m | historyView = Just { preview = Just { at = at, modules = modules } } }, Cmd.none )

                    else
                        ( m, Cmd.none )

                _ ->
                    ( m, Cmd.none )

        _ ->
            ( m, Cmd.none )


{-| PG-4: the project is this page's: take the stored copy when another tab has written it since. After a locked time
(`wasLocked`) the stored text wins when it differs; else only a later one does, and never over unsaved typing.
-}
takeOver : Bool -> Maybe Project -> Model -> ( Model, Cmd Msg )
takeOver wasLocked stored m =
    case stored of
        Just p ->
            if not m.dirty && (p.updated > m.project.updated || (wasLocked && (p.modules /= m.project.modules || p.config /= m.project.config))) then
                compile
                    { m
                        | project = p
                        , docId = m.docId + 1
                        , history = []
                        , historyView = Nothing
                        , shareUrl = Nothing
                        , dirty = False
                        , snapDirty = False
                    }
                    |> andThen (\m2 -> ( m2, listHistory p.id ))

            else
                ( m, Cmd.none )

        Nothing ->
            ( m, Cmd.none )


snapDecoder : D.Decoder History.Snap
snapDecoder =
    D.map3 History.Snap
        (D.field "at" D.int)
        (D.field "bytes" D.int)
        (D.oneOf [ D.field "label" D.string, D.succeed "" ])


plural : Int -> String -> String
plural n w =
    String.fromInt n
        ++ " "
        ++ w
        ++ (if n == 1 then
                ""

            else
                "s"
           )



-- VIEW


view : Model -> Html Msg
view m =
    div [ class "pg" ]
        [ header [ class "bar" ]
            [ span [ class "brand" ] [ text "Ficus playground" ]
            , Keyed.node "span"
                []
                [ ( String.fromInt m.examplesKey
                  , select [ id "examples", onInput PickExample, A.title "Open an example as a new project" ]
                        (option [ value "", selected True ] [ text "Examples…" ]
                            :: List.map (\e -> option [ value e.id ] [ text e.title ]) m.examples
                        )
                  )
                ]
            , select [ id "ext", A.disabled m.locked, onInput PickExt, A.title "The entry module is src/Main.elm or src/Main.fic" ]
                (List.map (\e -> option [ value e, selected (e == Project.mainExt m.project) ] [ text ("Main." ++ e) ]) [ "elm", "fic" ])
            , button [ id "compile", onClick CompileNow, A.disabled (not (isReady m)), A.title "Ctrl+Enter" ] [ text "Compile" ]
            , button [ id "share", onClick Share, A.title "A link that carries every module of the project" ] [ text "Share" ]
            , case m.shareUrl of
                Just u ->
                    input [ id "share-url", A.readonly True, value u ] []

                Nothing ->
                    text ""
            , span [ class "spacer" ] []
            , Theme.view m.theme PickTheme
            , label [ class "backend" ]
                [ text "Compiler "
                , select [ id "backend", onInput PickBackend ]
                    (List.map (\b -> option [ value b.id, selected (b.id == m.backend) ] [ text b.title ]) m.backends)
                ]
            ]
        , bannerView m
        , Guard.banner m.locked EditHere
        , diskBanner m
        , noticeView m
        , projectBar m
        , div [ class "main" ]
            [ div [ class "left" ]
                [ tabsView m
                , node "fic-editor"
                    [ id "editor"
                    , A.attribute "data-project" m.project.id
                    , A.attribute "data-path" (shown m).path
                    , A.property "doc" (E.object [ ( "id", E.int m.docId ), ( "text", E.string (shown m).source ) ])
                    , A.property "goto" (gotoValue m.goto)
                    , A.property "locked" (E.bool (m.locked || (showsFile m && m.packages.busy /= Nothing)))
                    , on "edit" (D.map Edited (D.at [ "detail", "text" ] D.string))
                    , on "compile" (D.succeed CompileNow)
                    ]
                    []
                ]
            , div [ class "right" ]
                [ historyView m
                , packagesView m
                , iframe
                    [ id "output"
                    , A.attribute "sandbox" "allow-scripts"
                    , A.title "program output"
                    , A.style "display"
                        (if showsOutput m && not (covered m) then
                            "block"

                         else
                            "none"
                        )
                    ]
                    []
                , if not (covered m) then
                    problemsView m

                  else
                    text ""
                , runtimeView m
                ]
            ]
        , div [ class "status" ] [ span [ id "status" ] [ text (status m) ], span [ class "spacer" ] [], span [ id "storage" ] [ text (storageText m) ] ]
        ]


{-| The history or the package picker is where the output and the errors are.
-}
covered : Model -> Bool
covered m =
    m.historyView /= Nothing || m.packages.open


packagesView : Model -> Html Msg
packagesView m =
    if m.packages.open then
        Packages.view { close = TogglePackages, query = PkgQuery, add = PkgAdd, remove = PkgRemove, refresh = PkgRefresh }
            { local = m.disk /= Nothing, locked = m.locked, fileName = m.configName, file = configText m }
            m.packages

    else
        text ""


bannerView : Model -> Html Msg
bannerView m =
    case m.storage.problem of
        Just why ->
            div [ id "storage-banner", class "banner", A.title why ]
                [ text "Work is lost when this window closes: use Download. "
                , span [ class "why" ] [ text ("(" ++ why ++ ")") ]
                ]

        Nothing ->
            text ""


{-| PG-3: files of the folder changed by another program. Nothing is written over them until the user decides.
-}
diskBanner : Model -> Html Msg
diskBanner m =
    if List.isEmpty m.diskChanged then
        text ""

    else
        div [ id "disk-banner", class "banner" ]
            [ text ("Changed on disk by another program: " ++ String.join ", " m.diskChanged ++ ". ")
            , button [ id "disk-reload", onClick DiskReload, A.title "Load the files from disk into the page" ] [ text "Load from disk" ]
            , button [ id "disk-keep", onClick DiskKeep, A.title "Keep the page's text; the next save writes it to disk" ] [ text "Keep the page's" ]
            ]


noticeView : Model -> Html Msg
noticeView m =
    case m.notice of
        Just n ->
            div [ id "notice", class "notice" ] [ text n, button [ class "x", onClick DismissNotice, A.title "Dismiss" ] [ text "×" ] ]

        Nothing ->
            text ""


projectBar : Model -> Html Msg
projectBar m =
    div [ class "projbar" ]
        ([ label [] [ text "Project " ]
         , Keyed.node "select"
            [ id "project", onInput PickProject, value m.project.id ]
            (List.map
                (\p -> ( p.id, option [ value p.id, selected (p.id == m.project.id) ] [ text p.name ] ))
                (newestFirst (m.project :: m.others))
            )
         , button [ id "new-project", onClick NewProject ] [ text "New" ]
         , button [ id "rename-project", A.disabled m.locked, onClick StartRename ] [ text "Rename" ]
         , button [ id "delete-project", A.disabled m.locked, onClick AskDeleteProject ] [ text "Delete" ]
         , button [ id "history", onClick ToggleHistory, A.classList [ ( "on", m.historyView /= Nothing ) ] ] [ text "History" ]
         , button [ id "packages", onClick TogglePackages, A.classList [ ( "on", m.packages.open ) ] ] [ text "Packages" ]
         , button [ id "download", onClick Download, A.title "The project as a .zip (elm.json and src/)" ] [ text "Download" ]
         , label [ class "open", A.title "A project .zip, or .elm and .fic files, as a new project" ]
            [ text "Open…"
            , input [ id "open-file", A.type_ "file", A.multiple True, A.accept ".zip,.elm,.fic" ] []
            ]
         ]
            ++ dialogView m
        )


dialogView : Model -> List (Html Msg)
dialogView m =
    let
        enter msg =
            on "keydown"
                (D.field "key" D.string
                    |> D.andThen
                        (\k ->
                            if k == "Enter" then
                                D.succeed msg

                            else if k == "Escape" then
                                D.succeed CloseDialog

                            else
                                D.fail "other"
                        )
                )

        confirm q =
            [ span [ id "confirm", class "dialog" ]
                [ text q
                , button [ id "confirm-yes", class "danger", onClick ConfirmYes ] [ text "Delete" ]
                , button [ id "confirm-no", onClick CloseDialog ] [ text "Cancel" ]
                ]
            ]
    in
    case m.dialog of
        NoDialog ->
            []

        Renaming _ ->
            [ span [ class "dialog" ]
                [ -- not `value s`: Elm setting the value while the user types can drop keys; the attribute is the start text
                  input [ id "rename-input", A.attribute "value" m.project.name, onInput RenameInput, enter RenameDone, A.autofocus True ] []
                , button [ id "rename-ok", onClick RenameDone ] [ text "OK" ]
                , button [ onClick CloseDialog ] [ text "Cancel" ]
                ]
            ]

        AddingModule _ err ->
            [ span [ class "dialog" ]
                [ input [ id "new-module", A.placeholder "Util.elm or Util.fic", onInput AddModuleInput, enter AddModuleDone, A.autofocus True ] []
                , button [ id "add-module-ok", onClick AddModuleDone ] [ text "Add" ]
                , button [ onClick CloseDialog ] [ text "Cancel" ]
                , case err of
                    Just e ->
                        span [ id "dialog-error", class "error" ] [ text e ]

                    Nothing ->
                        text ""
                ]
            ]

        ConfirmDeleteProject ->
            confirm ("Delete the project “" ++ m.project.name ++ "” and its history? This cannot be undone. ")

        ConfirmDeleteModule path ->
            confirm ("Delete the module " ++ path ++ " from this project? ")


tabsView : Model -> Html Msg
tabsView m =
    div [ class "tabs" ]
        (List.map
            (\md ->
                span [ A.classList [ ( "tab", True ), ( "active", md.path == m.project.active ) ] ]
                    (button [ class "tab-name", A.attribute "data-path" md.path, onClick (PickTab md.path) ] [ text md.path ]
                        :: (if Project.isEntry md || List.length m.project.modules < 2 then
                                []

                            else
                                [ button [ class "tab-x", A.disabled m.locked, A.attribute "data-path" md.path, A.title ("Delete " ++ md.path), onClick (AskDeleteModule md.path) ] [ text "×" ] ]
                           )
                    )
            )
            m.project.modules
            ++ [ span [ A.classList [ ( "tab", True ), ( "tab-file", True ), ( "active", showsFile m ) ] ]
                    [ button [ class "tab-name", A.attribute "data-path" m.configName, onClick (PickTab m.configName), A.title "The project file: its packages" ] [ text m.configName ] ]
               , button [ id "add-module", class "tab-add", A.disabled m.locked, onClick StartAddModule, A.title "Add a module (.elm or .fic)" ] [ text "+" ] ]
        )


historyView : Model -> Html Msg
historyView m =
    case m.historyView of
        Nothing ->
            text ""

        Just hv ->
            div [ id "history-panel", class "history" ]
                [ div [ class "history-head" ]
                    [ text ("History of " ++ m.project.name ++ ": " ++ plural (List.length m.history) "snapshot" ++ " (at most " ++ String.fromInt History.limit ++ ")")
                    , button [ id "history-close", class "x", onClick ToggleHistory ] [ text "×" ]
                    ]
                , ul [ class "snaps" ]
                    (List.map
                        (\s ->
                            li
                                [ A.classList [ ( "snap", True ), ( "on", Maybe.map .at hv.preview == Just s.at ) ]
                                , onClick (ViewSnapshot s.at)
                                , A.attribute "data-at" (String.fromInt s.at)
                                ]
                                [ span [ class "when" ] [ text (Clock.dateTime m.tz m.now s.at) ]
                                , span [ class "ago" ] [ text (Clock.ago m.now s.at) ]
                                , span [ class "size" ] [ text (String.fromInt s.bytes ++ " chars") ]
                                , span [ class "label" ] [ text s.label ]
                                ]
                        )
                        (List.reverse m.history)
                    )
                , case hv.preview of
                    Just snap ->
                        div [ class "snap-preview" ]
                            (div [ class "snap-preview-head" ]
                                [ text ("Snapshot from " ++ Clock.dateTime m.tz m.now snap.at ++ " ")
                                , button [ id "snap-restore", A.disabled m.locked, onClick RestoreSnapshot ] [ text "Restore this snapshot" ]
                                ]
                                :: List.concatMap (\md -> [ div [ class "snap-file" ] [ text md.path ], pre [] [ text md.source ] ]) snap.modules
                            )

                    Nothing ->
                        div [ class "snap-hint" ] [ text "Pick a snapshot to see it." ]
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


offerDecoder : D.Decoder Offer
offerDecoder =
    D.map3 Offer (D.field "name" D.string) (D.field "from" D.string) (D.field "to" D.string)


offerView : Model -> List (Html Msg)
offerView m =
    if List.isEmpty m.offer then
        []

    else
        [ div [ id "version-offer", class "version-offer" ]
            [ div [] [ text "This page has other minor or patch versions of these packages:" ]
            , pre [ class "crash" ]
                [ text (String.join "\n" (List.map (\o -> o.name ++ " " ++ o.from ++ " \u{2192} " ++ o.to) m.offer)) ]
            , button [ id "version-switch", onClick PkgSwitch, A.disabled (m.locked || m.packages.busy /= Nothing) ]
                [ text "Switch to the curated versions" ]
            ]
        ]


problemsView : Model -> Html Msg
problemsView m =
    case m.outcome of
        Problems p ->
            div [ id "problems", class "problems" ]
                (List.map
                    (\pr ->
                        Report.view
                            (pr.path |> Maybe.andThen (Project.moduleOfReportPath m.project) |> Maybe.map (\md -> Goto md.path))
                            pr
                    )
                    p.problems
                )

        Crashed s ->
            div [ id "problems", class "problems" ] (pre [ class "crash" ] [ text s ] :: offerView m)

        _ ->
            text ""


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


storageText : Model -> String
storageText m =
    let
        kind =
            case m.storage.persist of
                "persistent" ->
                    "persistent storage"

                "best-effort" ->
                    "best-effort storage (the browser may clear it)"

                "asking" ->
                    "asked the browser to keep it"

                _ ->
                    "browser storage"
                        |> (\b ->
                                case m.disk of
                                    Just d ->
                                        if d.id == m.project.id then
                                            d.dir ++ " and " ++ b

                                        else
                                            b

                                    Nothing ->
                                        b
                           )
    in
    if not m.storage.available then
        "Not saved: no storage"

    else
        case m.storage.savedAt of
            Just t ->
                "Saved " ++ Clock.hhmmss m.tz t ++ " · " ++ kind

            Nothing ->
                "Autosave on · " ++ kind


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
                "Compiling " ++ entryFile m ++ "…"

            else
                case m.outcome of
                    NotYet ->
                        "Compiler ready in " ++ s readyMs ++ "."

                    Compiled c ->
                        "Compiled " ++ entryFile m ++ " in " ++ s c.ms ++ " (" ++ s c.totalMs ++ " with the round trip)."

                    Problems p ->
                        plural (List.length p.problems) "problem" ++ " in " ++ s p.ms ++ "."

                    Crashed _ ->
                        "The compiler stopped."
