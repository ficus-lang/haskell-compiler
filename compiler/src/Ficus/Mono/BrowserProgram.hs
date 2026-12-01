{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.BrowserProgram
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


-- Ficus DOM-b (docs/DOM-DESIGN.md section 6): `Browser.sandbox` and `Browser.element` on the C path.
--
-- The specializer redirects both to overlay/FicOverlayBrowser.elm (Ficus.Mono.Overlay), where each is a function whose body is
-- `browserProgram { init = \flags -> ..., view = \model -> impl.view model, update = ..., subscriptions = ... }`. A call of
-- `browserProgram` is specialized as `Platform.worker` is (Spec.specWorker: the init lambda a clone of its own, update and
-- subscriptions cloned by workerPhase), and the view becomes a clone too, named in `main`'s worker call by the kernel
-- `ficus:Browser.view` (after update and subscriptions, before the managers; it is not a bare global, so Program.programShape is
-- unchanged). `main = Browser.sandbox r` is then `main = sandbox' r`: Ficus.Mono.CliProgram.unfoldMain makes it the worker call
-- and puts `r` for the parameter in init'. The update, subscriptions and view clones are made after that (workerPhase) and also
-- use the parameter (`impl.update msg model`), so `substLifted` puts `r` in them too, and turns `r.update` of a record literal into
-- the field's expression: `update msg model` is a direct call of the program's update again (the typed stepper's guarantee).


import qualified Data.List as List
import qualified Data.Map.Strict as Map

import Ficus.Mono.CliProgram (freeLocals, mapChildren, substLocals)
import Ficus.Mono.Ir


-- | the overlay's function that stands for Elm.Kernel.Browser.element
browserProgramId :: String
browserProgramId = "author/project:FicOverlayBrowser.browserProgram"


-- | `ficus:Browser.view v` in main's worker call: v is the view clone
browserViewId :: String
browserViewId = "ficus:Browser.view"


-- | DOM-d: the overlay's functions that stand for Elm.Kernel.Browser.document and application (their views give the title too)
isBrowserProgram :: String -> Bool
isBrowserProgram cid =
  cid `elem` [browserProgramId, "author/project:FicOverlayBrowser.browserDocument", "author/project:FicOverlayBrowser.browserApplication"]


-- | DOM-d: `ficus:Browser.urlChange c` and `ficus:Browser.urlRequest c` in an application's worker call: c the clone of the field
-- (`\() -> onUrlChange (current url)`, `\href -> onUrlRequest (...)`, overlay/FicOverlayBrowser.elm)
urlChangeId, urlRequestId :: String
urlChangeId = "ficus:Browser.urlChange"
urlRequestId = "ficus:Browser.urlRequest"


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
      [ "A browser program (main is Browser.sandbox or Browser.element) uses " ++ List.intercalate ", " [ "`" ++ n ++ "`" | n <- names ]
        ++ ":\na page has no command line, environment, process exit, file system or standard input. `" ++ m
        ++ "` is for command line programs (Cli.program); in a page use ports, or elm/file and elm/http."
      | (m, marker) <- [("Cli", "ficCliBuiltin"), ("FileSystem", "ficFileSystemBuiltin")]
      , hasDef ("author/project:" ++ m ++ "." ++ marker)
      , let names = List.sort (List.nub [ drop (length "author/project:") (mdName d) | d <- Map.elems done
                                        , ("author/project:" ++ m ++ ".") `List.isPrefixOf` mdName d
                                        , mdName d /= "author/project:" ++ m ++ "." ++ marker ])
      , not (null names)
      ]


-- | DOM-c: main must apply Browser.sandbox or Browser.element itself (CliProgram.unfoldMain unfolds one level: the overlay's
-- function). A program whose main reaches them through a function of its own compiles to the overlay's worker call inside that
-- function, which the C generator cannot take as the program: say so, naming the function and the supported forms.
wrapperErrors :: Map.Map CloneId MDef -> CloneId -> [String]
wrapperErrors done root =
  case viewOf done root of
    Just _ -> []
    Nothing
      | null used -> []
      | otherwise ->
          [ "`main` reaches " ++ List.intercalate " and " [ "`Browser." ++ u ++ "`" | u <- used ] ++ via
            ++ ", which is not supported: main must apply it itself, as in\n\n"
            ++ "    main =\n        Browser.sandbox { init = init, view = view, update = update }\n\n"
            ++ "    main =\n        Browser.element { init = init, view = view, update = update, subscriptions = subscriptions }\n\n"
            ++ "where the record may also be a top-level value. A function that wraps Browser.sandbox or Browser.element is not unfolded:"
            ++ " call it in main directly." ]
  where
    used = List.nub [ u | d <- Map.elems done, u <- ["sandbox", "element", "document", "application"], mdName d == "author/project:FicOverlayBrowser." ++ u ]
    via =
      case Map.lookup root done >>= mdBody of
        Just (MExpr _ (MCall (MExpr _ (MGlobal p)) _)) | Just pd <- Map.lookup p done, not ("author/project:FicOverlayBrowser." `List.isPrefixOf` mdName pd) ->
          " through `" ++ shortName (mdName pd) ++ "`"
        _ -> ""
    shortName n = case break (== ':') n of { (_, ':' : r) -> r; _ -> n }
