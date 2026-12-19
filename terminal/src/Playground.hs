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
-- the page is never overwritten unseen. Only DIR/src/**/*.elm|fic and DIR/elm.json are ever written, and never through a symbolic
-- link. Playground.Rules decides every answer; Playground.Host is the server and the system.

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


answer :: Project -> Int -> Host.Request -> IO Serve.Response
answer project port request =
  case Rules.route (_token project) port request of
    Rules.Answer response ->
      return response

    Rules.Asset name ->
      return (maybe Rules.notFound (Rules.asset name) (Assets.lookup name))

    Rules.Manifest ->
      return (Rules.json 200 (Rules.manifest (_dir project) (FP.takeFileName (FP.dropTrailingPathSeparator (_dir project)))))

    Rules.DiskElmJson ->
      do  found <- readTarget project Rules.ElmJson
          return (maybe Rules.notFound (Rules.asset "elm.json") found)

    Rules.Health ->
      return (Rules.json 200 (Rules.object [ ("ok", "true") ]))

    Rules.Call api body ->
      callApi project api body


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
      do  decoded <- Rules.decodeCompile body
          case decoded of
            Nothing -> return (Rules.jsonError 400 "a compile is {main, modules: [{path, source}]}")
            Just (main, modules) ->
              case Rules.entryOf main of
                Just entry | all (Rules.isModulePath . fst) modules && elem entry (map fst modules) -> compile project entry modules
                _ -> return (Rules.jsonError 400 "main and every module must be paths below src/")



-- FILES


fileOf :: Project -> Rules.Target -> FilePath
fileOf project t =
  case t of
    Rules.Module path -> _dir project </> "src" </> path
    Rules.ElmJson -> _dir project </> "elm.json"


-- | No part of the path below DIR (src, its folders, the file) may be a symbolic link: a link could lead out of the project.
throughLinks :: Project -> Rules.Target -> IO Bool
throughLinks project t =
  case t of
    Rules.ElmJson -> Host.isSymlink (_dir project </> "elm.json")
    Rules.Module path ->
      fmap or (mapM Host.isSymlink (prefixes (_dir project </> "src") (FP.splitDirectories path)))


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
  do  linked <- throughLinks project t
      exists <- Dir.doesFileExist (fileOf project t)
      if linked || not exists then return Nothing else
        do  result <- E.try (BS.readFile (fileOf project t))
            return (either (\e -> const Nothing (e :: E.IOException)) Just result)


-- | The modules below DIR/src (paths, sizes, times), in order; links and names that are no module are left out.
listModules :: Project -> IO [(String, Int, Int)]
listModules project =
  do  linked <- Host.isSymlink (_dir project </> "src")
      if linked then return [] else walk (_dir project </> "src") ""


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
  do  linked <- throughLinks project t
      current <- readTarget project t
      exists <- Dir.doesFileExist (fileOf project t)
      if linked then return (Rules.jsonError 403 "a symbolic link is on the way to this file")
      else if current /= base || (base == Nothing && exists) then
        return (Rules.conflict "the file on disk is not the text that the page last had")
      else
        do  result <- E.try (writeAtomically (fileOf project t) source)
            case result of
              Left e -> return (Rules.jsonError 500 ("could not write: " ++ show (e :: E.IOException)))
              Right () ->
                do  snapshot project t source
                    info <- Host.fileInfo (fileOf project t)
                    return $ Rules.json 200 $ Rules.object $
                      ("ok", "true") : maybe [] (\(size, time) -> [ ("size", B.intDec size), ("mtime", B.intDec time) ]) info


delete :: Project -> Rules.Target -> BS.ByteString -> IO Serve.Response
delete project t base =
  do  linked <- throughLinks project t
      current <- readTarget project t
      if linked then return (Rules.jsonError 403 "a symbolic link is on the way to this file")
      else if current /= Just base then return (Rules.conflict "the file on disk is not the text that the page last had")
      else
        do  snapshot project t base
            result <- E.try (Dir.removeFile (fileOf project t))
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


-- | In DIR/.playground-build: elm.json and the page's modules (written only when they changed, so that elm-stuff stays valid), then
-- `make src/ENTRY --output=out.js --report=json` in a child.
compile :: Project -> String -> [(String, BS.ByteString)] -> IO Serve.Response
compile project entry modules =
  do  let build = _dir project </> ".playground-build"
      elmJson <- readTarget project Rules.ElmJson
      case elmJson of
        Nothing -> return (compiled False 0 Nothing Nothing "There is no elm.json in the playground's folder.")
        Just outline ->
          do  writeIfChanged (build </> "elm.json") outline
              old <- walk (build </> "src") ""
              mapM_ (\(path, _, _) -> if elem path (map fst modules) then return () else Dir.removeFile (build </> "src" </> path)) old
              mapM_ (\(path, source) -> writeIfChanged (build </> "src" </> path) source) modules
              let out = build </> "out.js"
              let outFile = build </> "child-out.txt"
              let errFile = build </> "child-err.txt"
              exists <- Dir.doesFileExist out
              if exists then Dir.removeFile out else return ()
              start <- Host.nowMillis
              outcome <- Host.runLimited (_exe project)
                [ "__playground-compile", show (_memoryMb project), "make", "src/" ++ entry, "--output=out.js", "--report=json" ]
                build outFile errFile (_limitMs project)
              end <- Host.nowMillis
              stdout <- BS.readFile outFile
              stderr <- BS.readFile errFile
              case outcome of
                Host.TimedOut ->
                  return (compiled False (end - start) Nothing Nothing
                    ("The compile took longer than " ++ show (div (_limitMs project) 1000) ++ " s and was stopped."))

                Host.Exited code ->
                  do  made <- Dir.doesFileExist out
                      if code == 0 && made
                        then
                          do  js <- BS.readFile out
                              return (compiled True (end - start) (Just js) Nothing "")
                        else
                          if BS.isPrefixOf "{" stderr
                            then return (compiled False (end - start) Nothing (Just stderr) "")
                            else return (compiled False (end - start) Nothing Nothing
                                   ("The compiler stopped (exit " ++ show code ++ ").\n" ++ BU.toString stdout ++ BU.toString stderr))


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
