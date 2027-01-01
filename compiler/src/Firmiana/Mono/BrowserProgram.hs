{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.BrowserProgram
  ( browserProgramId
  , browserViewId
  , urlChangeId
  , urlRequestId
  , extraFields
  , extraFieldName
  , extraOf
  , isBrowserProgram
  , Captured
  , capture
  , substLifted
  , viewOf
  , refusals
  , wrapperErrors
  )
  where


-- Firmiana DOM-b (docs/DOM-DESIGN.md section 6): `Browser.sandbox` and `Browser.element` on the C path.
--
-- The specializer redirects both to overlay/FmnOverlayBrowser.elm (Firmiana.Mono.Overlay), where each is a function whose body is
-- `browserProgram { init = \flags -> ..., view = \model -> impl.view model, update = ..., subscriptions = ... }`. A call of
-- `browserProgram` is specialized as `Platform.worker` is (Spec.specWorker: the init lambda a clone of its own, update and
-- subscriptions cloned by workerPhase), and the view becomes a clone too, named in `main`'s worker call by the kernel
-- `firmiana:Browser.view` (after update and subscriptions, before the managers; it is not a bare global, so Program.programShape is
-- unchanged). `main = Browser.sandbox r` is then `main = sandbox' r`: Firmiana.Mono.CliProgram.unfoldMain makes it the worker call
-- and puts `r` for the parameter in init'. The update, subscriptions and view clones are made after that (workerPhase) and also
-- use the parameter (`impl.update msg model`), so `substLifted` puts `r` in them too, and turns `r.update` of a record literal into
-- the field's expression: `update msg model` is a direct call of the program's update again (the typed stepper's guarantee).


import qualified Data.List as List
import qualified Data.Map.Strict as Map

import qualified Firmiana.Mono.BrowserTable as BrowserTable
import Firmiana.Mono.CliProgram (freeLocals, mapChildren, substLocals)
import Firmiana.Mono.Ir


-- | the overlay's function that stands for Elm.Kernel.Browser.element
browserProgramId :: String
browserProgramId = "author/project:FmnOverlayBrowser.browserProgram"


-- | `firmiana:Browser.view v` in main's worker call: v is the view clone
browserViewId :: String
browserViewId = "firmiana:Browser.view"


-- | DOM-d: the overlay's functions that stand for Elm.Kernel.Browser.document and application (their views give the title too)
isBrowserProgram :: String -> Bool
isBrowserProgram cid =
  cid `elem` [browserProgramId, "author/project:FmnOverlayBrowser.browserDocument", "author/project:FmnOverlayBrowser.browserApplication"]


-- | DOM-d: `firmiana:Browser.urlChange c` and `firmiana:Browser.urlRequest c` in an application's worker call: c the clone of the field
-- (`\() -> onUrlChange (current url)`, `\href -> onUrlRequest (...)`, overlay/FmnOverlayBrowser.elm)
urlChangeId, urlRequestId :: String
urlChangeId = "firmiana:Browser.urlChange"
urlRequestId = "firmiana:Browser.urlRequest"


-- | the fields of a browser program's record that become clones named in main's worker call, by their kernels (in this order)
extraFields :: [(String, String)]
extraFields = [(browserViewId, "view"), (urlChangeId, "urlChange"), (urlRequestId, "urlRequest")]


extraFieldName :: String -> String
extraFieldName k = maybe "view" id (lookup k extraFields)


-- | the clone named by kernel k in main's worker call
extraOf :: String -> Map.Map CloneId MDef -> CloneId -> Maybe MDef
extraOf k byId root =
  case Map.lookup root byId >>= mdBody of
    Just (MExpr _ (MCall (MExpr _ (MKernel "elm/core:Platform.worker" _)) args)) ->
      case [ v | MExpr _ (MCall (MExpr _ (MKernel k' _)) [MExpr _ (MGlobal v)]) <- args, k' == k ] of
        v : _ -> Map.lookup v byId
        [] -> Nothing
    _ -> Nothing


-- | (the program function's clone, its parameters with main's arguments)
type Captured = Maybe (CloneId, Map.Map String MExpr)


-- | before CliProgram.unfoldMain: `main = p a..` where p's body is a worker call (only for browser programs: `browser`)
capture :: Bool -> CloneId -> Map.Map CloneId MDef -> Captured
capture browser root done =
  case Map.lookup root done >>= mdBody of
    Just (MExpr _ (MCall (MExpr _ (MGlobal p)) args))
      | browser
      , Just pd <- Map.lookup p done
      , Just (MExpr _ (MCall (MExpr _ (MKernel "elm/core:Platform.worker" _)) _)) <- mdBody pd
      , length args == length (mdParams pd)
      , all (null . freeLocals) args ->
          Just (p, Map.fromList (zip (map fst (mdParams pd)) args))
    _ -> Nothing


-- | after workerPhase: the clones made inside p (update, subscriptions, view) get main's arguments; init' (already substituted)
-- and they lose the field accesses of record literals
substLifted :: CloneId -> Captured -> Map.Map CloneId MDef -> Map.Map CloneId MDef
substLifted root cap done =
  case cap of
    Nothing -> done
    Just (p, sub) ->
      let inits = case Map.lookup root done >>= mdBody of
                    Just (MExpr _ (MCall _ (MExpr _ (MGlobal i) : _))) -> [i]
                    _ -> []
          fix d
            | mdLifted d == Just p = d { mdBody = fmap (simplify . substLocals sub) (mdBody d) }
            | mdClone d `elem` inits = d { mdBody = fmap simplify (mdBody d) }
            | otherwise = d
      in Map.map fix done


-- `{ f = e, .. }.f` is e (the other fields are closed and pure: main's own expressions)
simplify :: MExpr -> MExpr
simplify e =
  case mNode e of
    MAccess r n _ | MRecord fs <- mNode (simplify r), Just v <- lookup n fs -> v
    _ -> mapChildren simplify e


-- | the view clone of a browser program
viewOf :: Map.Map CloneId MDef -> CloneId -> Maybe MDef
viewOf = extraOf browserViewId


-- | WEB-misc's deferred refusals (docs/WEB-KERNELS-AUDIT.md section 5, WASM-DESIGN section 9): a browser program that uses the
-- runtime's `Cli` (argv, environment, exit) or `FileSystem` (and, once it exists, a stdin read of `Console`) does not compile: a page has
-- none of them. A module is the runtime's when its marker is defined (`hasDef`), so a project's own module `Cli` is not refused.
refusals :: (String -> Bool) -> Map.Map CloneId MDef -> CloneId -> [String]
refusals hasDef done root =
  case viewOf done root of
    Nothing -> []
    Just _ ->
      [ "A browser program (main is " ++ kind ++ ") uses " ++ List.intercalate ", " [ "`" ++ n ++ "`" | n <- names ]
        ++ ":\na page has no command line, environment, process exit, file system or standard input. `" ++ m
        ++ "` is for command line programs (Cli.program); in a page use ports, or elm/file and elm/http."
      | (m, marker) <- [("Cli", "fmnCliBuiltin"), ("FileSystem", "fmnFileSystemBuiltin")]
      , hasDef ("author/project:" ++ m ++ "." ++ marker)
      , let names = List.sort (List.nub [ drop (length "author/project:") (mdName d) | d <- Map.elems done
                                        , ("author/project:" ++ m ++ ".") `List.isPrefixOf` mdName d
                                        , mdName d /= "author/project:" ++ m ++ "." ++ marker ])
      , not (null names)
      ]
  where
    -- INTEG-43: the one that the program uses, else all of them
    kind = case usedPrograms done of { [u] -> "Browser." ++ u; _ -> orList (map ("Browser." ++) BrowserTable.programNames) }
    orList xs = List.intercalate ", " (init xs) ++ " or " ++ last xs


-- | the functions of elm/browser that the program uses (names of BrowserTable.programNames)
usedPrograms :: Map.Map CloneId MDef -> [String]
usedPrograms done =
  List.nub [ u | d <- Map.elems done, u <- BrowserTable.programNames, mdName d == BrowserTable.programOverlayId u ]


-- | DOM-c: main must reach its browser program by calls and `let`s alone (Firmiana.Mono.CliProgram, Firmiana.Mono.WrapperMain). One that
-- chooses it with an `if` or a `case` compiles to the overlay's worker call inside a function, which the C generator cannot take as
-- the program: say so, naming the function and the supported forms.
wrapperErrors :: Map.Map CloneId MDef -> CloneId -> [String]
wrapperErrors done root =
  case viewOf done root of
    Just _ -> []
    Nothing
      | null used -> []
      | otherwise ->
          [ "`main` reaches " ++ List.intercalate " and " [ "`Browser." ++ u ++ "`" | u <- used ] ++ via
            ++ " in a way that is not supported: main must reach it through function calls and `let`s only (no `if` or `case`\n"
            ++ "choosing it), as in\n\n"
            ++ "    main =\n        Browser.sandbox { init = init, view = view, update = update }\n\n"
            ++ "    main =\n        Browser.element { init = init, view = view, update = update, subscriptions = subscriptions }\n\n"
            ++ "where the record may also be a top-level value." ]
  where
    used = usedPrograms done
    via =
      case Map.lookup root done >>= mdBody of
        Just (MExpr _ (MCall (MExpr _ (MGlobal p)) _)) | Just pd <- Map.lookup p done, not ("author/project:FmnOverlayBrowser." `List.isPrefixOf` mdName pd) ->
          " through `" ++ shortName (mdName pd) ++ "`"
        _ -> ""
    shortName n = case break (== ':') n of { (_, ':' : r) -> r; _ -> n }
