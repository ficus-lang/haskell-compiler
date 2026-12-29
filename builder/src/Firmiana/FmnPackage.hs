{-# OPTIONS_GHC -Wall #-}
-- | PKG-FMN (docs/notes/PKG-FMN.md): a package with .fmn modules (a Firmiana package), as a dependency and as the project itself.
--
-- As a dependency (`build`, called by Elm.Details): its modules are found, parsed and compiled in the modes that Build gives the modules
-- of an application: a .fmn module is Firmiana code and may import the modules that only Firmiana has (Firmiana.JsOverlay's table); a
-- .elm module beside it follows Elm 0.19.3 and may not. The errors are kept for the report (Reporting.Exit.FmnPackage).
--
-- The text of such a module comes from the compiler, not from the application's overlay directory: what `FileSystem`, `Console` and
-- the wrappers of `Firmiana.Host` contain depends on the packages that the package itself lists, so its artifacts are the same
-- for every application that uses them, and `install`, `diff` and `lsp` need no overlay directory to build it. It is compiled under the
-- name of an application's package (author/project), as FIX2 does for `Vector`: its types are those of the module that the application
-- imports.
--
-- `extern` declarations are refused in a dependency (packages carrying C come later).
--
-- As the project (`isProject`): Build and Make give it the overlay directory that an application has.
--
-- A package without a .fmn module never comes here: Elm.Details compiles it as before.
module Firmiana.FmnPackage
  ( hasFmn
  , isProject
  , Request(..)
  , Built(..)
  , build
  )
  where


import qualified Data.ByteString as B
import qualified Data.ByteString.UTF8 as BU
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified Data.NonEmptyList as NE
import qualified Data.Set as Set
import qualified System.Directory as Dir
import qualified System.FilePath as FP
import System.FilePath ((</>))

import qualified AST.Canonical as Can
import qualified AST.Extern as Extern
import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Source as Src
import qualified Canonicalize.Environment.PreludeBits as PreludeBits
import qualified Canonicalize.Environment.PreludeVector as PreludeVector
import qualified Canonicalize.Mode as Mode
import qualified Compile
import qualified Elm.Docs as Docs
import qualified Elm.Interface as I
import qualified Elm.Outline as Outline
import qualified Elm.Package as Pkg
import qualified File
import qualified Firmiana.ElmStrict as ElmStrict
import qualified Firmiana.IterOverlay as IterOverlay
import qualified Firmiana.JsOverlay as JsOverlay
import qualified Firmiana.Mono.FileSystem as FileSystem
import qualified Firmiana.Mono.HostServices as HostServices
import qualified Firmiana.Mono.Overlay as Overlay
import qualified Firmiana.Mono.Stdin as Stdin
import qualified Firmiana.Mono.VecView as VecView
import qualified Parse.Module as Parse
import qualified Reporting.Annotation as A
import qualified Reporting.Error as Error
import qualified Reporting.Error.Import as Import
import qualified Reporting.Error.Syntax as Syntax
import qualified Reporting.Exit.FmnPackage as Problem
import qualified Root as R
import qualified String as S
import qualified Type.Readout as Typed



-- IS IT ONE


-- | has the source directory a .fmn module? Only folders that can be a part of a module name are searched
hasFmn :: FilePath -> IO Bool
hasFmn src =
  hasFmnBelow 20 src


hasFmnBelow :: Int -> FilePath -> IO Bool
hasFmnBelow depth dir =
  do  there <- Dir.doesDirectoryExist dir
      if not there || depth <= 0 then return False else
        do  names <- List.sort <$> Dir.listDirectory dir
            let modular = filter (any (`elem` ['A' .. 'Z']) . take 1) names
            if any ((== ".fmn") . FP.takeExtension) modular
              then return True
              else anyBelow (depth - 1) [ dir </> name | name <- modular, null (FP.takeExtension name) ]


anyBelow :: Int -> [FilePath] -> IO Bool
anyBelow depth dirs =
  case dirs of
    [] -> return False
    dir : rest ->
      do  found <- hasFmnBelow depth dir
          if found then return True else anyBelow depth rest


-- | is the project a package with .fmn modules?
isProject :: R.Root -> IO Bool
isProject root =
  do  outline <- Outline.read root
      case outline of
        Right (Outline.Pkg _) -> hasFmn (R.toAbsolutePath root (R.Relative "src"))
        _ -> return False



-- THE MODULES THAT ONLY FIRMIANA HAS


-- | the file name and the text of a module of the overlay, as Make.writeOverlay (a build to C) and Make.writeJsOverlays write it for an
-- application with these packages; Nothing for any other name. `ownVector`: another module `Vector` wins over the overlay's
overlaySource :: Bool -> (String -> Bool) -> Bool -> String -> Maybe (FilePath, String)
overlaySource toC hasPackage ownVector name =
  case List.find ((== name) . JsOverlay.joModule) JsOverlay.jsOverlays of
    Nothing ->
      Nothing

    Just row ->
      let
        file = JsOverlay.joFile row
        plain = if toC then Maybe.fromMaybe (JsOverlay.joSource row) (lookup file cSources) else JsOverlay.joSource row
      in
      case name of
        "FileSystem" -> Just (file, FileSystem.fileSystemSource (hasPackage "elm/bytes") (hasPackage "elm/time"))
        "Console" -> Just (file, Stdin.consoleSource (hasPackage "elm/bytes"))
        "Iter" | ownVector -> Just (file, IterOverlay.iterNoVectorSource)
        _ | name `elem` HostServices.wrapperModuleNames && not (hasPackage "elm/json") -> Nothing
        _ -> Just (file, plain)


-- | the modules whose text for JavaScript is another one than for C
cSources :: [(FilePath, String)]
cSources =
  [ (Overlay.vectorFileName, Overlay.vectorSource)
  , (VecView.wordsFileName, VecView.wordsSource)
  , (Overlay.bitwise64FileName, Overlay.bitwise64Source)
  ]
  ++ Overlay.bitsSources
  ++ Overlay.sizedSources



-- BUILD


data Request =
  Request
    { _package :: Pkg.Name
    , _root :: R.Root
    , _src :: FilePath
    , _packages :: [Pkg.Name]                                   -- the packages that it lists
    , _foreigns :: Map.Map Module.Name [(Pkg.Name, I.Interface)]  -- what they expose
    , _exposed :: [Module.Name]
    , _docs :: Bool
    , _toC :: Bool                                              -- the overlay's texts are those of a build to C
    , _typed :: Maybe (Module.Name -> Can.Module -> Typed.Typed -> IO ())   -- a build with types: what to do with them
    }


data Built =
  Built
    { _iface :: I.Interface
    , _objects :: Opt.LocalGraph
    , _documentation :: Maybe Docs.Module
    }


-- | the modules of the package that its exposed modules reach, those of the overlay included
build :: Request -> IO (Either Problem.Problem (Map.Map Module.Name Built))
build request =
  do  found <- crawl request Map.empty (_exposed request)
      let locals = Map.mapMaybe toLocal found
      let missing = [ name | name <- _exposed request, not (Map.member name locals), not (isBroken (Map.lookup name found)) ]
      case (missing, concatMap externsOf (Map.elems locals), order found (_exposed request)) of
        (name : _, _, _) ->
          return (Left (Problem.MissingExposed name))

        (_, externs@(_ : _), _) ->
          return (Left (Problem.HasExterns externs))

        (_, _, Left names) ->
          return (Left (Problem.ImportCycle names))

        (_, _, Right ordered) ->
          do  (built, errors) <- compileAll request found Map.empty [] ordered
              return $
                case [ e | Broken e <- Map.elems found ] ++ reverse errors of
                  e : es -> Left (Problem.BadModules (_root request) e es)
                  [] -> Right built



-- CRAWL


data Found
  = Own Local
  | Foreign I.Interface
  | Missing Import.Problem
  | Broken Error.Module


data Local =
  Local
    { _name :: Module.Name
    , _path :: FilePath
    , _time :: File.Time
    , _source :: B.ByteString
    , _kind :: Kind
    , _module :: Src.Module
    }


data Kind
  = FmnModule
  | ElmModule
  | OverlayModule


toLocal :: Found -> Maybe Local
toLocal found =
  case found of
    Own local -> Just local
    _ -> Nothing


isBroken :: Maybe Found -> Bool
isBroken found =
  case found of
    Just (Broken _) -> True
    _ -> False


isOverlay :: Local -> Bool
isOverlay local =
  case _kind local of
    OverlayModule -> True
    _ -> False


isElm :: Local -> Bool
isElm local =
  case _kind local of
    ElmModule -> True
    _ -> False


importsOf :: Local -> [Module.Name]
importsOf local =
  List.nub (map Src.getImportName (sourceImports local))


sourceImports :: Local -> [Src.Import]
sourceImports local =
  case _module local of
    Src.Module _ _ _ imports _ _ _ _ _ -> imports


crawl :: Request -> Map.Map Module.Name Found -> [Module.Name] -> IO (Map.Map Module.Name Found)
crawl request found names =
  case names of
    [] ->
      return found

    name : rest ->
      if Map.member name found then crawl request found rest else
        do  one <- find request name
            crawl request (Map.insert name one found) (maybe [] importsOf (toLocal one) ++ rest)


find :: Request -> Module.Name -> IO Found
find request name =
  do  files <- ownFiles request name
      let relative = R.toRelativePath (_root request)
      case (files, Map.findWithDefault [] name (_foreigns request)) of
        ([path], []) ->
          do  source <- File.readUtf8 path
              time <- File.getTime path
              let kind = if FP.takeExtension path == ".fmn" then FmnModule else ElmModule
              read_ name path time source kind (Parse.Package (_package request))

        ([path], (pkg, _) : others) ->
          return (Missing (Import.Ambiguous (relative path) [] pkg (map fst others)))

        (path1 : path2 : paths, _) ->
          return (Missing (Import.AmbiguousLocal (relative path1) (relative path2) (map relative paths)))

        ([], [(_, iface)]) ->
          return (Foreign iface)

        ([], (pkg1, _) : (pkg2, _) : others) ->
          return (Missing (Import.AmbiguousForeign pkg1 pkg2 (map fst others)))

        ([], []) ->
          findOverlay request name


ownFiles :: Request -> Module.Name -> IO [FilePath]
ownFiles request name =
  File.existingModuleFiles (_src request </> Module.toFilePath name)


findOverlay :: Request -> Module.Name -> IO Found
findOverlay request name =
  do  let vector = Module.fromString (S.fromChars "Vector")
      vectorFiles <- ownFiles request vector
      let ownVector = not (null vectorFiles) || Map.member vector (_foreigns request)
      let hasPackage pkg = pkg `elem` map Pkg.toChars (_packages request)
      case overlaySource (_toC request) hasPackage ownVector (Module.toChars name) of
        Nothing ->
          return (Missing Import.NotFound)

        Just (file, text) ->
          -- Concurrent (an effect module) and Bits (operators) are parsed as a module of a kernel package (Build.parsedAs)
          read_ name file File.zeroTime (BU.fromString text) OverlayModule $
            if Module.toChars name `elem` ["Concurrent", "Bits"] then Parse.Package Pkg.kernel else Parse.Application


-- | parse a module as Build.parseFor and Build.crawlFile do
read_ :: Module.Name -> FilePath -> File.Time -> B.ByteString -> Kind -> Parse.ProjectType -> IO Found
read_ name path time source kind projectType =
  do  let fmn = FP.takeExtension path == ".fmn"
      let elm = case kind of { ElmModule -> True; _ -> False }
      let broken err = Broken (Error.Module name path time source (Error.BadSyntax err))
      result <- ElmStrict.parse fmn elm projectType source
      return $
        case result of
          Left err ->
            broken err

          Right parsed ->
            let modul = if fmn then PreludeBits.addSoftImport source (PreludeVector.addSoftImport source parsed) else parsed in
            case modul of
              Src.Module Nothing _ _ _ _ _ _ _ _ ->
                broken (Syntax.ModuleNameUnspecified name)

              Src.Module (Just actual@(A.At _ actualName)) _ _ _ _ _ _ _ _ ->
                if actualName == name
                  then Own (Local name path time source kind modul)
                  else broken (Syntax.ModuleNameMismatch name actual)


externsOf :: Local -> [(Module.Name, N.Name)]
externsOf local =
  if isOverlay local then [] else
    case _module local of
      Src.Module _ _ _ _ values _ _ _ _ ->
        [ (_name local, name) | A.At _ (Src.Value (A.At _ name) _ (A.At _ (Src.VarQual _ prefix body)) _) <- values, Extern.isExternRef prefix body ]



-- ORDER


-- | the modules, each after those that it imports; Left: the modules of a cycle
order :: Map.Map Module.Name Found -> [Module.Name] -> Either [Module.Name] [Local]
order found names =
  fmap (reverse . snd) (visitAll found [] (Set.empty, []) names)


visitAll :: Map.Map Module.Name Found -> [Module.Name] -> (Set.Set Module.Name, [Local]) -> [Module.Name] -> Either [Module.Name] (Set.Set Module.Name, [Local])
visitAll found path state names =
  case names of
    [] ->
      Right state

    name : rest ->
      case visit found path state name of
        Left names_ -> Left names_
        Right state1 -> visitAll found path state1 rest


visit :: Map.Map Module.Name Found -> [Module.Name] -> (Set.Set Module.Name, [Local]) -> Module.Name -> Either [Module.Name] (Set.Set Module.Name, [Local])
visit found path state@(done, _) name =
  if Set.member name done then Right state
  else if name `elem` path then Left (reverse (name : takeWhile (/= name) path))
  else
    case Map.lookup name found of
      Just (Own local) ->
        case visitAll found (name : path) state (importsOf local) of
          Left names_ -> Left names_
          Right (done1, locals) -> Right (Set.insert name done1, local : locals)

      _ ->
        Right state



-- COMPILE


-- | the modules that compiled, and the errors (last first). A module that imports one with an error is left out without a word, as in Elm
compileAll :: Request -> Map.Map Module.Name Found -> Map.Map Module.Name Built -> [Error.Module] -> [Local] -> IO (Map.Map Module.Name Built, [Error.Module])
compileAll request found built errors locals =
  case locals of
    [] ->
      return (built, errors)

    local : rest ->
      let
        failed err = compileAll request found built (Error.Module (_name local) (_path local) (_time local) (_source local) err : errors) rest
      in
      case [ (name, problem) | name <- importsOf local, Just problem <- [importProblem found local name] ] of
        p : ps ->
          failed (Error.BadImports (fmap (importError request found local) (NE.List p ps)))

        [] ->
          case traverse (interfaceOf found built) (Map.fromList [ (name, name) | name <- importsOf local ]) of
            Nothing ->
              compileAll request found built errors rest

            Just ifaces ->
              do  result <- compile request ifaces local
                  case result of
                    Left err -> failed err
                    Right one -> compileAll request found (Map.insert (_name local) one built) errors rest


interfaceOf :: Map.Map Module.Name Found -> Map.Map Module.Name Built -> Module.Name -> Maybe I.Interface
interfaceOf found built name =
  case Map.lookup name found of
    Just (Foreign iface) -> Just iface
    _ -> fmap _iface (Map.lookup name built)


-- | why this module cannot have that import. The overlay is not there for a .elm module, as in an application
importProblem :: Map.Map Module.Name Found -> Local -> Module.Name -> Maybe Import.Problem
importProblem found local name =
  case Map.lookup name found of
    Just (Missing problem) -> Just problem
    Just (Own other) | isElm local && isOverlay other -> Just Import.NotFound
    _ -> Nothing


importError :: Request -> Map.Map Module.Name Found -> Local -> (Module.Name, Import.Problem) -> Import.Error
importError request found local (name, problem) =
  let
    known = [ n | (n, Own other) <- Map.toList found, not (isOverlay other && isElm local) ] ++ Map.keys (_foreigns request)
    region = Maybe.fromMaybe A.zero (Maybe.listToMaybe [ r | Src.Import (A.At r n) _ _ <- sourceImports local, n == name ])
  in
  Import.Error region name (Set.difference (Set.fromList known) (Set.fromList (importsOf local))) problem


-- | compile a module in the mode that Build.compile gives a module of an application
compile :: Request -> Map.Map Module.Name I.Interface -> Local -> IO (Either Error.Error Built)
compile request ifaces local =
  let
    pkg = if isOverlay local then Pkg.dummyName else _package request
    fmnCode = not (isElm local)
    fmnFile = FP.takeExtension (_path local) == ".fmn"
    finish canonical annotations objects =
      do  documentation <-
            if _docs request && _name local `elem` _exposed request
              then either (const Nothing) Just <$> Docs.fromModule canonical
              else return Nothing
          return (Right (Built (I.fromModule pkg canonical annotations) objects documentation))
  in
  case _typed request of
    Nothing ->
      case Compile.compileJs (Mode.Mode fmnCode False fmnFile) pkg ifaces (_module local) of
        Left err -> return (Left err)
        Right (Compile.Artifacts canonical annotations objects) -> finish canonical annotations objects

    Just write ->
      case Compile.compileTypedWith (Mode.Mode fmnCode fmnCode False) pkg ifaces (_module local) of
        Left err -> return (Left err)
        Right (Compile.Artifacts canonical annotations objects, types) ->
          do  write (_name local) canonical types
              finish canonical annotations objects
