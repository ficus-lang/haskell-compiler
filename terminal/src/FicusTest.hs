{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module FicusTest
  ( Flags(..)
  , seedParser
  , fuzzParser
  , run
  )
  where


-- TEST-1 (docs/notes/TEST-1.md): `ficus test [files] [--seed=N] [--fuzz=N] [--target=wasm]`.
--
-- 1. find the test files (FicusTest.Find) and write `elm-stuff/ficus-test/elm.json`, an application over the project's source
--    directories and tests/ with its dependencies and test-dependencies;
-- 2. `ficus make <files> --output=/dev/null`: the compiler's errors, and the interfaces that say which exposed values are Tests;
-- 3. write the main (a .fic Cli.program that lists them, one `describe` per module as elm-test) and its reporter (overlay/test);
-- 4. `ficus make` it to an executable, or to a .wasm run by wasmtime, and exit with its code: 0, 2 (failures), 3 (incomplete).
--
-- The builds are runs of this executable, so that the compiler's global state starts fresh and only their errors are shown.


import qualified Control.Exception as E
import Control.Monad (unless, when)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy as BSL
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.NonEmptyList as NE
import qualified Data.Time.Clock.POSIX as Time
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import System.FilePath ((</>))
import qualified System.IO as IO
import qualified System.Process as Proc
import qualified Text.Read as Read

import qualified AST.Prim.Module as Module
import qualified Deps.Registry as Registry
import qualified Deps.Solver as Solver
import qualified Elm.Constraint as Con
import qualified Elm.Outline as Outline
import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified Ficus.CorePackages as CorePackages
import qualified FfiProject
import Ficus.Mono.Embed (embedFiles)
import qualified FicusTest.Find as Find
import qualified Json.Encode as Encode
import qualified NullDevice
import qualified Root as R
import Terminal (Parser(..))
import qualified Wasm



-- FLAGS


data Flags =
  Flags
    { _seed :: Maybe Int
    , _fuzz :: Maybe Int
    , _target :: Maybe Wasm.Target
    , _cc :: Maybe String
    }


seedParser :: Parser Int
seedParser =
  numberParser "seed" 0


fuzzParser :: Parser Int
fuzzParser =
  numberParser "number of runs" 1


numberParser :: String -> Int -> Parser Int
numberParser name least =
  Parser
    { _singular = name
    , _plural = name ++ "s"
    , _parser = \text -> case Read.readMaybe text of
        Just n | all (`elem` ['0'..'9']) text, n >= toInteger least, n <= toInteger (maxBound :: Int) -> Just (fromInteger n)
        _ -> Nothing
    , _suggest = \_ -> return []
    , _examples = \_ -> return ["100","12345"]
    }



-- RUN


reporterSources :: [(FilePath, String)]
reporterSources =
  [ ("Report.fic", $(embedFiles [ "overlay/test/Report.fic" ]))
  , ("Format.elm", $(embedFiles [ "overlay/test/Format.elm" ]))
  , ("Monochrome.elm", $(embedFiles [ "overlay/test/Monochrome.elm" ]))
  , ("Highlightable.elm", $(embedFiles [ "overlay/test/Highlightable.elm" ]))
  , ("Diff.elm", $(embedFiles [ "overlay/test/Diff.elm" ]))
  ]


mainFile :: FilePath
mainFile =
  "FicusTestRunner.fic"


run :: [String] -> Flags -> IO ()
run args (Flags maybeSeed maybeFuzz target cc) =
  do  root <- maybe (failWith "`ficus test` needs an elm.json (or ficus.json) here or above, but there is none.") return =<< R.findRoot
      let rootDir = R.toAbsolutePath root (R.Relative "")
      self <- Env.getExecutablePath
      outline <- either (const (ficusMake self rootDir [ "--output=/dev/null" ]     -- `make` reports what is wrong with elm.json
                                 >> failWith "`ficus test` cannot read the elm.json of this project.")) return
                   =<< Outline.read root
      let genDir = rootDir </> "elm-stuff" </> "ficus-test"
      let genSrc = genDir </> "src"
      hasTests <- Dir.doesDirectoryExist (rootDir </> "tests")

      (projectDirs, direct, indirect) <-
        case outline of
          Outline.App (Outline.AppOutline _ dirs deps depsIndirect testDeps testIndirect) ->
            do  let (direct, indirect) = splitDirect (Map.union deps testDeps) (Map.union depsIndirect testIndirect)
                requireElmTest (Map.union direct indirect)
                return (map (R.toAbsolutePath root) (NE.toList dirs), direct, indirect)
          Outline.Pkg (Outline.PkgOutline _ _ _ _ _ deps testDeps _) ->
            do  let constraints = Map.union deps testDeps
                solution <- solve constraints
                requireElmTest solution
                let (direct, indirect) = splitDirect (Map.intersection solution constraints) (Map.difference solution constraints)
                return ([ rootDir </> "src" ], direct, indirect)

      sourceDirs <- fmap List.nub $ mapM Dir.canonicalizePath (projectDirs ++ [ rootDir </> "tests" | hasTests ])
      files <- mapM Dir.canonicalizePath =<< orFail =<< Find.testFiles rootDir args
      _ <- orFail (mapM (Find.moduleNameOf sourceDirs) files)

      Dir.createDirectoryIfMissing True (genSrc </> "FicusTest")
      corePackages <- CorePackages.readSetting (R.elm_json root)
      writeBytesIfChanged (genDir </> "elm.json") (elmJson corePackages genSrc sourceDirs direct indirect)

      ficusMake self genDir (files ++ [ "--output=/dev/null" ])

      genRoot <- Dir.withCurrentDirectory genDir R.pwd
      modules <- mapM (testsOf genRoot) files
      let withTests = [ m | m@(_, _ : _) <- modules ]
      when (null withTests) (failWith (noTestsFound args))

      seed <- maybe randomSeed return maybeSeed
      let fuzz = maybe 100 id maybeFuzz
      let wasm = target == Just Wasm.TargetWasm
      listAll <- (== Just "1") <$> Env.lookupEnv "FICUS_TEST_LIST"
      let command =
            unwords $ [ "ficus test --fuzz=" ++ show fuzz, "--seed=" ++ show seed ] ++ [ "--target=wasm" | wasm ] ++ args

      mapM_ (\(name, source) -> writeIfChanged (genSrc </> "FicusTest" </> name) source) reporterSources
      writeIfChanged (genSrc </> mainFile) (mainModule seed fuzz command listAll withTests)

      let program = genDir </> (if wasm then "runner.wasm" else "runner")
      FfiProject.building root rootDir $ ficusMake self genDir $
        [ "src" </> mainFile, "--output=" ++ program ]
        ++ [ "--target=wasm" | wasm ]
        ++ [ "--cc=" ++ c | Just c <- [ cc ] ]

      IO.hFlush IO.stdout
      code <-
        if wasm
          then do  wasmtime <- maybe "wasmtime" id <$> Env.lookupEnv "WASMTIME"
                   started <- E.try (runProgram (Proc.proc wasmtime [ "run", program ]))
                   either (\e -> failWith ("cannot run `" ++ wasmtime ++ "` (set WASMTIME): " ++ show (e :: E.IOException))) return started
          else runProgram (Proc.proc program [])
      case code of
        Exit.ExitSuccess -> Exit.exitSuccess
        Exit.ExitFailure n | n == 2 || n == 3 -> Exit.exitWith code
        Exit.ExitFailure n ->
          do  IO.hPutStrLn IO.stderr $
                "\nficus test: the test program stopped before its summary (" ++ (if n < 0 then "signal " ++ show (-n) else "exit code " ++ show n)
                ++ ").\nA crash in a test (Debug.todo, a runtime error, no more stack or memory) ends the run: there is nothing to catch it."
              Exit.exitWith (Exit.ExitFailure 1)


testsOf :: R.Root -> FilePath -> IO (String, [String])
testsOf genRoot file =
  do  parsed <- Find.exposedValues file
      case parsed of
        Nothing -> failWith ("ficus test: cannot parse " ++ file)
        Just (name, candidates) ->
          do  tests <- orFail =<< Find.testsIn genRoot name candidates
              return (Module.toChars name, tests)


noTestsFound :: [String] -> String
noTestsFound args =
  if null args
    then "No exposed values of type Test found in the tests/ directory.\n\nAre there tests in any .elm file in the tests/ directory?\n"
         ++ "If not - add some!\nIf there are - are they exposed?"
    else "No exposed values of type Test found in files matching:\n\n" ++ unlines args



-- GENERATED PROJECT


mainModule :: Int -> Int -> String -> Bool -> [(String, [String])] -> String
mainModule seed fuzz command listAll modules =
  unlines $
    [ "module FicusTestRunner exposing (main)", "", "import Cli", "import FicusTest.Report", "import Test" ]
    ++ [ "import " ++ name | (name, _) <- modules ]
    ++ [ "", "", "main : Cli.Program", "main =", "    FicusTest.Report.run"
       , "        { seed = " ++ show seed, "        , runs = " ++ show fuzz, "        , command = " ++ elmString command
       , "        , listAll = " ++ (if listAll then "True" else "False"), "        }" ]
    ++ list "        " [ describe name tests | (name, tests) <- modules ]
  where
    describe name tests =
      "Test.describe " ++ elmString name ++ " [ " ++ List.intercalate ", " [ name ++ "." ++ t | t <- tests ] ++ " ]"

    list pad items =
      case items of
        [] -> [ pad ++ "[]" ]
        first : rest -> (pad ++ "[ " ++ first) : map (\i -> pad ++ ", " ++ i) rest ++ [ pad ++ "]" ]


elmString :: String -> String
elmString text =
  "\"" ++ concatMap escape text ++ "\""
  where
    escape c =
      case c of
        '"' -> "\\\""
        '\\' -> "\\\\"
        '\n' -> "\\n"
        '\r' -> "\\r"
        _ -> [c]


elmJson :: Bool -> FilePath -> [FilePath] -> Map.Map Pkg.Name V.Version -> Map.Map Pkg.Name V.Version -> BS.ByteString
elmJson corePackages genSrc dirs direct indirect =
  let app = Outline.AppOutline V.compiler (NE.List (R.Absolute genSrc) (map R.Absolute dirs)) direct indirect Map.empty Map.empty
      text = BSL.toStrict (B.toLazyByteString (Encode.encode (Outline.encode (Outline.App app))))
  in
  case BS8.uncons text of
    Just ('{', more) | not corePackages -> BS8.pack "{\n    \"ficus-core-packages\": false," <> more
    _ -> text


-- | as elm-test: the project's direct and test dependencies and the packages the runner imports are direct, the rest indirect
splitDirect :: Map.Map Pkg.Name V.Version -> Map.Map Pkg.Name V.Version -> (Map.Map Pkg.Name V.Version, Map.Map Pkg.Name V.Version)
splitDirect direct indirect =
  let runnerNeeds name _ = Pkg.toChars name `elem` [ "elm/core", "elm/json", "elm/random", "elm/time", "elm-explorations/test" ]
      (more, rest) = Map.partitionWithKey runnerNeeds indirect
  in
  (Map.union direct more, Map.difference rest direct)


requireElmTest :: Map.Map Pkg.Name V.Version -> IO ()
requireElmTest deps =
  case [ v | (name, v) <- Map.toList deps, Pkg.toChars name == "elm-explorations/test" ] of
    version : _ ->
      unless ("2." `List.isPrefixOf` V.toChars version) $
        failWith ("`ficus test` needs version 2 of elm-explorations/test, but elm.json has " ++ V.toChars version ++ ".")
    [] ->
      failWith "You must have \"elm-explorations/test\" in your \"test-dependencies\" or \"dependencies\" to run `ficus test`."


-- | the versions of a package project's dependencies and test-dependencies: from the cached packages if they will do, else online
solve :: Map.Map Pkg.Name Con.Constraint -> IO (Map.Map Pkg.Name V.Version)
solve constraints =
  do  cache <- R.getPackageCache
      cached <- Registry.read cache
      offline <- maybe (return Nothing) (\registry -> solved <$> Solver.verify cache Solver.Offline registry constraints) cached
      case offline of
        Just versions -> return versions
        Nothing ->
          do  env <- Solver.initEnv
              case env of
                Left _ -> failWith "ficus test: cannot get the package registry to choose the versions of the dependencies."
                Right (Solver.Env cache' _ connection registry) ->
                  maybe (failWith "ficus test: no versions satisfy the dependencies and test-dependencies of elm.json.") return
                    . solved =<< Solver.verify cache' connection registry constraints
  where
    solved result =
      case result of
        Solver.Ok details -> Just (Map.map (\(Solver.Details version _) -> version) details)
        _ -> Nothing



-- HELPERS


randomSeed :: IO Int
randomSeed =
  do  now <- Time.getPOSIXTime
      let micros = floor (now * 1000000) :: Integer
      return (fromInteger (1000 + (micros * 2654435761) `mod` 407199254740991))


-- | `ficus make` in `dir`; its progress (stdout) is dropped, its errors (stderr) are shown; a failure ends `ficus test`
ficusMake :: FilePath -> FilePath -> [String] -> IO ()
ficusMake self dir args =
  do  IO.hFlush IO.stdout
      code <- IO.withFile NullDevice.path IO.WriteMode $ \quiet ->
                Proc.withCreateProcess
                  ((Proc.proc self ("make" : args)) { Proc.cwd = Just dir, Proc.std_out = Proc.UseHandle quiet, Proc.delegate_ctlc = True })
                  (\_ _ _ p -> Proc.waitForProcess p)
      unless (code == Exit.ExitSuccess) (Exit.exitWith (Exit.ExitFailure 1))


runProgram :: Proc.CreateProcess -> IO Exit.ExitCode
runProgram process =
  Proc.withCreateProcess process { Proc.delegate_ctlc = True } (\_ _ _ p -> Proc.waitForProcess p)


writeBytesIfChanged :: FilePath -> BS.ByteString -> IO ()
writeBytesIfChanged file bytes =
  do  exists <- Dir.doesFileExist file
      same <- if exists then (== bytes) <$> BS.readFile file else return False
      unless same (BS.writeFile file bytes)


writeIfChanged :: FilePath -> String -> IO ()
writeIfChanged file text =
  do  exists <- Dir.doesFileExist file
      same <- if exists then (== text) <$> readUtf8 file else return False
      unless same $
        IO.withFile file IO.WriteMode $ \h ->
          do  IO.hSetEncoding h IO.utf8
              IO.hPutStr h text
  where
    readUtf8 path =
      IO.withFile path IO.ReadMode $ \h ->
        do  IO.hSetEncoding h IO.utf8
            content <- IO.hGetContents h
            _ <- E.evaluate (length content)
            return content


orFail :: Either Find.Problem a -> IO a
orFail =
  either failWith return


failWith :: String -> IO a
failWith message =
  do  IO.hPutStrLn IO.stderr message
      Exit.exitWith (Exit.ExitFailure 1)
