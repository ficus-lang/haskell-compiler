{-# LANGUAGE DoAndIfThenElse, OverloadedStrings #-}
module Playground
  ( Flags(..)
  , run
  , child
  )
  where

-- PG-3 (docs/notes/PG-3.md): `ficus playground [DIR]`, in both compilers. The page of PG-2 and PG-2b (embedded: Playground.Assets)
-- with its compiler on this server: each compile is a child of this program (`__playground-compile`), killed after 60 s, with at most
-- 4 GB of data. The work is the folder DIR (default ~/ficus-playground): the page lists DIR/src, saves each module about 1 s after
-- typing stops, and keeps 20 thinned snapshots of each in DIR/.playground-history. A save names the text it replaces (its base);
-- when the file on disk is no longer that text the save is refused (409) and the page offers to reload, so a change made outside
-- the page is never overwritten unseen. Only modules below the source directories inside DIR (Playground.Dirs: elm.json's, PG-3b;
-- a new module goes to the first) and DIR/elm.json are ever written, and never through a symbolic link. Playground.Rules decides
-- every answer; Playground.Host is the server and the system. A compile runs while other requests are answered (PG-3b); a newer
-- compile stops it.

import qualified Control.Exception as E
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.UTF8 as BU
import qualified Data.List as List
import qualified Data.Maybe as Maybe
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import System.FilePath ((</>))
import qualified System.FilePath as FP
import qualified System.IO as IO

import qualified Develop.Serve as Serve
import qualified Playground.Assets as Assets
import qualified Playground.Dirs as Dirs
import qualified Playground.Host as Host
import qualified Playground.Rules as Rules



-- FLAGS


data Flags =
  Flags
    { _port :: Maybe Int
    , _noBrowser :: Bool
    }


data Project =
  Project
    { _dir :: FilePath
    , _token :: String
    , _exe :: FilePath
    , _limitMs :: Int
    , _memoryMb :: Int
    }



-- RUN


run :: Maybe FilePath -> Flags -> IO ()
run maybeDir (Flags maybePort noBrowser) =
  do  home <- Host.homeDirectory
      dir <- Dir.makeAbsolute (Maybe.fromMaybe (home </> "ficus-playground") maybeDir)
      prepared <- E.try (prepare dir)
      case prepared of
        Left e ->
          failWith ("The playground cannot use the folder " ++ dir ++ ": " ++ show (e :: E.IOException))

        Right () ->
          do  token <- Host.token
              exe <- Env.getExecutablePath
              limit <- Env.lookupEnv "FICUS_PLAYGROUND_TIMEOUT_MS"
              memory <- Env.lookupEnv "FICUS_PLAYGROUND_MEMORY_MB"
              keepHomeForChildren
              let project = Project dir token exe (Rules.timeLimitMs limit) (Rules.memoryMb memory)
              let port = Maybe.fromMaybe 0 maybePort
              failure <- Host.serve port (ready project noBrowser) (answer project)
              case failure of
                Serve.PortInUse ->
                  failWith ("The port " ++ show port ++ " is in use on 127.0.0.1. Give another one, or none: --port=0 takes a free one.")

                Serve.Unavailable why ->
                  failWith ("The playground cannot listen on 127.0.0.1, port " ++ show port ++ ": " ++ why)


failWith :: String -> IO ()
failWith message =
  do  IO.hPutStrLn IO.stderr message
      Exit.exitWith (Exit.ExitFailure 1)


ready :: Project -> Bool -> Int -> IO ()
ready project noBrowser port =
  do  let url = "http://127.0.0.1:" ++ show port ++ "/" ++ _token project ++ "/"
      putStrLn ("The playground of " ++ _dir project ++ " is at")
      putStrLn ""
      putStrLn ("    " ++ url)
      putStrLn ""
      putStrLn "Only this computer can open it, and only with that address. Ctrl+C stops it."
      IO.hFlush IO.stdout
      if noBrowser then return () else
        do  opened <- Host.openBrowser url
            if opened then return () else
              do  putStrLn "(No browser was opened: open the address yourself.)"
                  IO.hFlush IO.stdout


-- | As Develop's: the children read the same package home without saying that ELM_HOME is deprecated.
keepHomeForChildren :: IO ()
keepHomeForChildren =
  do  ficusHome <- Env.lookupEnv "FICUS_HOME"
      elmHome <- Env.lookupEnv "ELM_HOME"
      case (ficusHome, elmHome) of
        (Nothing, Just home@(_:_)) -> Env.setEnv "FICUS_HOME" home
        (Just "", Just home@(_:_)) -> Env.setEnv "FICUS_HOME" home
        _ -> return ()


-- | A folder that is missing or empty gets an elm.json and src/Main.elm; an existing project is left alone.
prepare :: FilePath -> IO ()
prepare dir =
  do  Dir.createDirectoryIfMissing True dir
      items <- Dir.listDirectory dir
      if not (null items) then return () else
        do  Dir.createDirectoryIfMissing True (dir </> "src")
            BS.writeFile (dir </> "elm.json") Rules.starterElmJson
            BS.writeFile (dir </> "src" </> "Main.elm") (Maybe.fromMaybe "" (Assets.lookup "examples/counter.elm"))



-- ANSWERS


answer :: Project -> Int -> Host.Request -> IO Host.Reply
answer project port request =
  case Rules.route (_token project) port request of
    Rules.Answer response ->
      return (Host.Now response)

    Rules.Asset name ->
      return (Host.Now (maybe Rules.notFound (Rules.asset name) (Assets.lookup name)))

    Rules.Manifest ->
      return (Host.Now (Rules.json 200 (Rules.manifest (_dir project) (FP.takeFileName (FP.dropTrailingPathSeparator (_dir project))))))

    Rules.DiskElmJson ->
      do  found <- readTarget project Rules.ElmJson
          return (Host.Now (maybe Rules.notFound (Rules.asset "elm.json") found))

    Rules.Health ->
      return (Host.Now (Rules.json 200 (Rules.object [ ("ok", "true") ])))

    Rules.Call Rules.ApiCompile body ->
      do  decoded <- Rules.decodeCompile body
          case decoded of
            Nothing -> return (Host.Now (Rules.jsonError 400 "a compile is {main, modules: [{path, source}]}"))
            Just (main, modules) ->
              case Rules.entryOf main of
                Just entry | all (Rules.isModulePath . fst) modules && elem entry (map fst modules) ->
                  return (Host.Child (prepareCompile project entry modules) (finishCompile project))
                _ -> return (Host.Now (Rules.jsonError 400 "main and every module must be paths below src/"))

    Rules.Call api body ->
      fmap Host.Now (callApi project api body)


callApi :: Project -> Rules.Api -> BS.ByteString -> IO Serve.Response
callApi project api body =
  case api of
    Rules.ApiProject ->
      do  modules <- listModules project
          sources <- mapM (\(path, size, time) -> fmap (\s -> (path, s, size, time)) (readTarget project (Rules.Module path))) modules
          return $ Rules.json 200 $ Rules.object
            [ ("dir", Rules.jsonString (_dir project))
            , ("modules", Rules.list (Maybe.mapMaybe withSource sources))
            ]

    Rules.ApiList ->
      do  modules <- listModules project
          return $ Rules.json 200 $ Rules.object
            [ ("modules", Rules.list (map (\(path, size, time) -> Rules.object [ ("path", Rules.jsonString path), ("size", B.intDec size), ("mtime", B.intDec time) ]) modules))
            ]

    Rules.ApiRead ->
      do  decoded <- Rules.decodePath body
          case decoded >>= Rules.target of
            Nothing -> return (Rules.jsonError 400 "not a module path")
            Just t ->
              do  found <- readTarget project t
                  return $ case found of
                    Nothing -> Rules.jsonError 404 "no such file"
                    Just source -> Rules.json 200 (Rules.object [ ("ok", "true"), ("source", Rules.jsonBytes source) ])

    Rules.ApiSave ->
      do  decoded <- Rules.decodeSave body
          case decoded of
            Nothing -> return (Rules.jsonError 400 "a save is {path, source, base}")
            Just (Rules.Save path source base) ->
              case Rules.target path of
                Nothing -> return (Rules.jsonError 400 ("not a module path: " ++ path))
                Just t -> save project t source base

    Rules.ApiDelete ->
      do  decoded <- Rules.decodeDelete body
          case decoded of
            Nothing -> return (Rules.jsonError 400 "a delete is {path, base}")
            Just (path, base) ->
              case Rules.target path of
                Just (Rules.Module p) -> delete project (Rules.Module p) base
                _ -> return (Rules.jsonError 400 ("not a module path: " ++ path))

    Rules.ApiCompile ->
      return (Rules.jsonError 400 "a compile is answered by answer")



-- FILES


-- | The source directories inside DIR (parts below it), as its elm.json says now.
dirsOf :: Project -> IO [[String]]
dirsOf project =
  fmap Dirs.inside (allDirsOf project)


allDirsOf :: Project -> IO [Dirs.SourceDir]
allDirsOf project =
  do  found <- readTarget project Rules.ElmJson
      Dirs.sourceDirs (Maybe.fromMaybe "" found)


-- | Where a target is: elm.json, or the module in the first source directory that has it (a file that is no link), else in the first
-- one (Nothing: there is none inside DIR).
placeOf :: Project -> Rules.Target -> IO (Maybe FilePath)
placeOf project t =
  case t of
    Rules.ElmJson -> return (Just (_dir project </> "elm.json"))
    Rules.Module path ->
      do  dirs <- dirsOf project
          found <- firstWith project path dirs
          return $ case (found, dirs) of
            (Just parts, _) -> Just (Dirs.path (_dir project) parts </> path)
            (Nothing, parts : _) -> Just (Dirs.path (_dir project) parts </> path)
            (Nothing, []) -> Nothing


-- | The first source directory that has the module as a file.
firstWith :: Project -> String -> [[String]] -> IO (Maybe [String])
firstWith project path dirs =
  case dirs of
    [] -> return Nothing
    parts : others ->
      do  let file = Dirs.path (_dir project) parts </> path
          linked <- throughLinks project file
          exists <- Dir.doesFileExist file
          if exists && not linked then return (Just parts) else firstWith project path others


-- | No part of the path below DIR (the source directory, its folders, the file) may be a symbolic link: a link could lead out of the
-- project.
throughLinks :: Project -> FilePath -> IO Bool
throughLinks project file =
  fmap or (mapM Host.isSymlink (drop 1 (prefixes (_dir project) (FP.splitDirectories (FP.makeRelative (_dir project) file)))))


-- | The folder, and each path from it to the end: `prefixes "d" ["a", "b"]` is ["d", "d/a", "d/a/b"].
prefixes :: FilePath -> [String] -> [FilePath]
prefixes start parts =
  case parts of
    [] -> [start]
    first : rest -> start : prefixes (start </> first) rest


withSource :: (String, Maybe BS.ByteString, Int, Int) -> Maybe B.Builder
withSource (path, found, size, time) =
  case found of
    Nothing -> Nothing
    Just source ->
      Just (Rules.object [ ("path", Rules.jsonString path), ("source", Rules.jsonBytes source), ("size", B.intDec size), ("mtime", B.intDec time) ])


readTarget :: Project -> Rules.Target -> IO (Maybe BS.ByteString)
readTarget project t =
  case t of
    Rules.ElmJson -> readFile_ project (_dir project </> "elm.json")
    Rules.Module _ ->
      do  place <- placeOf project t
          maybe (return Nothing) (readFile_ project) place


readFile_ :: Project -> FilePath -> IO (Maybe BS.ByteString)
readFile_ project file =
  do  linked <- throughLinks project file
      exists <- Dir.doesFileExist file
      if linked || not exists then return Nothing else
        do  result <- E.try (BS.readFile file)
            return (either (\e -> const Nothing (e :: E.IOException)) Just result)


-- | The modules below the source directories inside DIR (paths, sizes, times), in order; a module in two of them is the first one's;
-- links and names that are no module are left out.
listModules :: Project -> IO [(String, Int, Int)]
listModules project =
  do  dirs <- dirsOf project
      lists <- mapM (\parts -> walkDir (Dirs.path (_dir project) parts)) dirs
      return (List.nubBy (\(a, _, _) (b, _, _) -> a == b) (concat lists))


walkDir :: FilePath -> IO [(String, Int, Int)]
walkDir folder =
  do  linked <- Host.isSymlink folder
      if linked then return [] else walk folder ""


walk :: FilePath -> String -> IO [(String, Int, Int)]
walk root below =
  do  let here = if null below then root else root </> below
      result <- E.try (Dir.listDirectory here)
      case result of
        Left e -> const (return []) (e :: E.IOException)
        Right names ->
          fmap concat $ mapM (one here) (List.sort names)
  where
    one here name =
      do  let rel = if null below then name else below ++ "/" ++ name
          linked <- Host.isSymlink (here </> name)
          isDir <- Dir.doesDirectoryExist (here </> name)
          if linked then return []
          else if isDir then (if Rules.isModulePath (rel ++ "/X.elm") then walk root rel else return [])
          else if Rules.isModulePath rel then
            do  info <- Host.fileInfo (here </> name)
                return (maybe [] (\(size, time) -> [(rel, size, time)]) info)
          else return []


save :: Project -> Rules.Target -> BS.ByteString -> Maybe BS.ByteString -> IO Serve.Response
save project t source base =
  do  place <- placeOf project t
      case place of
        Nothing -> return (Rules.jsonError 403 "elm.json has no source directory inside the playground's folder")
        Just file ->
          do  linked <- throughLinks project file
              current <- readFile_ project file
              exists <- Dir.doesFileExist file
              if linked then return (Rules.jsonError 403 "a symbolic link is on the way to this file")
              else if current == Just source then saved file   -- PG-3b: already there (the page's closing save, then its sync)
              else if current /= base || (base == Nothing && exists) then
                return (Rules.conflict "the file on disk is not the text that the page last had")
              else
                do  result <- E.try (writeAtomically file source)
                    case result of
                      Left e -> return (Rules.jsonError 500 ("could not write: " ++ show (e :: E.IOException)))
                      Right () ->
                        do  snapshot project t source
                            saved file


saved :: FilePath -> IO Serve.Response
saved file =
  do  info <- Host.fileInfo file
      return $ Rules.json 200 $ Rules.object $
        ("ok", "true") : maybe [] (\(size, time) -> [ ("size", B.intDec size), ("mtime", B.intDec time) ]) info


delete :: Project -> Rules.Target -> BS.ByteString -> IO Serve.Response
delete project t base =
  do  place <- placeOf project t
      let file = Maybe.fromMaybe (_dir project </> "elm.json") place
      linked <- throughLinks project file
      current <- readFile_ project file
      if linked then return (Rules.jsonError 403 "a symbolic link is on the way to this file")
      else if place == Nothing || current /= Just base then return (Rules.conflict "the file on disk is not the text that the page last had")
      else
        do  snapshot project t base
            result <- E.try (Dir.removeFile file)
            return $ case result of
              Left e -> Rules.jsonError 500 ("could not delete: " ++ show (e :: E.IOException))
              Right () -> Rules.json 200 (Rules.object [ ("ok", "true") ])


-- | Into a file next to it, then renamed over it: a reader sees the old text or the new one, never half.
writeAtomically :: FilePath -> BS.ByteString -> IO ()
writeAtomically path bytes =
  do  Dir.createDirectoryIfMissing True (FP.takeDirectory path)
      let temporary = FP.takeDirectory path </> ("." ++ FP.takeFileName path ++ ".playground-tmp")
      BS.writeFile temporary bytes
      Dir.renameFile temporary path


snapshot :: Project -> Rules.Target -> BS.ByteString -> IO ()
snapshot project t bytes =
  do  let folder = _dir project </> ".playground-history" </> Rules.historyName t
      result <- E.try $
        do  Dir.createDirectoryIfMissing True folder
            names <- Dir.listDirectory folder
            now <- Host.nowMillis
            let (at, drop_) = Rules.historyStep now (Maybe.mapMaybe Rules.snapshotTime names)
            BS.writeFile (folder </> Rules.snapshotName at) bytes
            mapM_ (\old -> Dir.removeFile (folder </> Rules.snapshotName old)) drop_
      either (\e -> const (return ()) (e :: E.IOException)) return result



-- COMPILE


-- | In DIR/.playground-build: elm.json and the page's modules, each in the source directory that has it on disk (else the first), and
-- written only when they changed, so that elm-stuff stays valid; then the child `make DIR/ENTRY --output=out.js --report=json`.
-- Host runs this after it stopped the compile that ran.
prepareCompile :: Project -> String -> [(String, BS.ByteString)] -> IO (Either Serve.Response Host.Spec)
prepareCompile project entry modules =
  do  let build = _dir project </> ".playground-build"
      elmJson <- readTarget project Rules.ElmJson
      case elmJson of
        Nothing -> return (Left (compiled False 0 Nothing Nothing "There is no elm.json in the playground's folder."))
        Just outline ->
          do  all_ <- Dirs.sourceDirs outline
              let dirs = Dirs.inside all_
              case dirs of
                [] -> return (Left (compiled False 0 Nothing Nothing "elm.json has no source directory inside the playground's folder."))
                first : _ ->
                  do  writeIfChanged (build </> "elm.json") =<< Dirs.buildOutline (_dir project) all_ outline
                      placed <- mapM (\(path, source) -> fmap (\found -> (Maybe.fromMaybe first found, path, source)) (firstWith project path dirs)) modules
                      let wanted = map (\(parts, path, _) -> Dirs.path build parts </> path) placed
                      mapM_ (\parts -> removeOthers (Dirs.path build parts) wanted) dirs
                      mapM_ (\(parts, path, source) -> writeIfChanged (Dirs.path build parts </> path) source) placed
                      let entryParts = case [ parts | (parts, path, _) <- placed, path == entry ] of { parts : _ -> parts; [] -> first }
                      let out = build </> "out.js"
                      exists <- Dir.doesFileExist out
                      if exists then Dir.removeFile out else return ()
                      return $ Right $ Host.Spec (_exe project)
                        [ "__playground-compile", show (_memoryMb project), "make", List.intercalate "/" (entryParts ++ [entry]), "--output=out.js", "--report=json" ]
                        build (build </> "child-out.txt") (build </> "child-err.txt") (_limitMs project)


-- | The modules below the folder that are not wanted (paths below build).
removeOthers :: FilePath -> [FilePath] -> IO ()
removeOthers folder wanted =
  do  old <- walk folder ""
      mapM_ (\(path, _, _) -> if elem (folder </> path) wanted then return () else Dir.removeFile (folder </> path)) old


-- | The answer to a compile that took `ms` milliseconds.
finishCompile :: Project -> Int -> Host.Outcome -> IO Serve.Response
finishCompile project ms outcome =
  do  let build = _dir project </> ".playground-build"
      let out = build </> "out.js"
      case outcome of
        Host.Cancelled ->
          return (cancelled "The compile was stopped: a newer compile of this project started.")

        Host.TimedOut ->
          return (compiled False ms Nothing Nothing
            ("The compile took longer than " ++ show (div (_limitMs project) 1000) ++ " s and was stopped."))

        Host.Exited code ->
          do  made <- Dir.doesFileExist out
              stdout <- BS.readFile (build </> "child-out.txt")
              stderr <- BS.readFile (build </> "child-err.txt")
              if code == 0 && made
                then
                  do  js <- BS.readFile out
                      return (compiled True ms (Just js) Nothing "")
                else
                  if BS.isPrefixOf "{" stderr
                    then return (compiled False ms Nothing (Just stderr) "")
                    else return (compiled False ms Nothing Nothing
                           ("The compiler stopped (exit " ++ show code ++ ").\n" ++ BU.toString stdout ++ BU.toString stderr))


cancelled :: String -> Serve.Response
cancelled text =
  Rules.json 200 $ Rules.object
    [ ("ok", "false"), ("cancelled", "true"), ("ms", "0"), ("js", "null"), ("report", "null"), ("text", Rules.jsonString text) ]


compiled :: Bool -> Int -> Maybe BS.ByteString -> Maybe BS.ByteString -> String -> Serve.Response
compiled ok ms js report text =
  Rules.json 200 $ Rules.object
    [ ("ok", if ok then "true" else "false")
    , ("ms", B.intDec ms)
    , ("js", maybe "null" Rules.jsonBytes js)
    , ("report", maybe "null" B.byteString report)
    , ("text", Rules.jsonString text)
    ]


writeIfChanged :: FilePath -> BS.ByteString -> IO ()
writeIfChanged path bytes =
  do  exists <- Dir.doesFileExist path
      same <- if exists then fmap (== bytes) (BS.readFile path) else return False
      if same then return () else
        do  Dir.createDirectoryIfMissing True (FP.takeDirectory path)
            BS.writeFile path bytes



-- THE CHILD


-- | `__playground-compile MB COMMAND...`: limits its own memory, then runs the command (the caller runs the commands of the program).
child :: ([String] -> IO ()) -> [String] -> IO ()
child commands args =
  case args of
    mb : rest | not (null mb) && all (\c -> c >= '0' && c <= '9') mb ->
      do  Host.limitChild (Rules.toInt mb)
          commands rest

    _ ->
      do  IO.hPutStrLn IO.stderr "__playground-compile: this hidden command of playground takes megabytes and a command"
          Exit.exitWith (Exit.ExitFailure 2)
