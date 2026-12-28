{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module FirmianaTest
  ( Flags(..)
  , seedParser
  , fuzzParser
  , run
  )
  where


-- TEST-1 (docs/notes/TEST-1.md): `fmn test [files] [--seed=N] [--fuzz=N] [--target=wasm] [--report=json]`.
--
-- 1. find the test files (FirmianaTest.Find) and write `elm-stuff/firmiana-test/elm.json`, an application over the project's source
--    directories and tests/ with its dependencies and test-dependencies;
-- 2. `fmn make <files> --output=/dev/null`: the compiler's errors, and the interfaces that say which exposed values are Tests;
-- 3. write the main (a .fmn Cli.program that lists them, one `describe` per module as elm-test) and its reporter (overlay/test);
-- 4. `fmn make` it to an executable, or to a .wasm run by wasmtime, and exit with its code: 0, 2 (failures), 3 (incomplete).
--
-- EXPECT-1 (docs/notes/EXPECT-1.md): beside them, the EXPECT pragmas of src/ and tests/: a second program (FirmianaTest.Expect).
--
-- The builds are runs of this executable, so that the compiler's global state starts fresh and only their errors are shown.


import qualified Control.Exception as E
import Control.Monad (filterM, unless, when)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy as BSL
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.NonEmptyList as NE
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import System.FilePath ((</>))
import qualified System.IO as IO
import qualified System.Process as Proc
import qualified Text.Read as Read

import qualified AST.Prim.Module as Module
import qualified CommandIO
import qualified Deps.Registry as Registry
import qualified Deps.Solver as Solver
import qualified Elm.Constraint as Con
import qualified Elm.Outline as Outline
import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified Firmiana.CorePackages as CorePackages
import qualified FfiProject
import Firmiana.Mono.Embed (embedFiles)
import qualified FirmianaTest.Expect as Expect
import qualified FirmianaTest.Find as Find
import qualified Json.Encode as Encode
import qualified Make
import qualified NullDevice
import qualified Parse.Expect
import qualified Root as R
import Terminal (Parser(..))
import qualified Wasm
import qualified WinHost



-- FLAGS


data Flags =
  Flags
    { _seed :: Maybe Int
    , _fuzz :: Maybe Int
    , _target :: Maybe Wasm.Target
    , _cc :: Maybe String
    , _report :: Maybe Make.ReportType       -- --report=json: of the compiler's errors and of the expectations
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
  [ ("Report.fmn", $(embedFiles [ "overlay/test/Report.fmn" ]))
  , ("Format.elm", $(embedFiles [ "overlay/test/Format.elm" ]))
  , ("Monochrome.elm", $(embedFiles [ "overlay/test/Monochrome.elm" ]))
  , ("Highlightable.elm", $(embedFiles [ "overlay/test/Highlightable.elm" ]))
  , ("Diff.elm", $(embedFiles [ "overlay/test/Diff.elm" ]))
  ]


mainFile :: FilePath
mainFile =
  "FirmianaTestRunner.fmn"


run :: [String] -> Flags -> IO ()
run args (Flags maybeSeed maybeFuzz target cc report) =
  do  root <- maybe (failWith "`fmn test` needs an elm.json (or firmiana.json) here or above, but there is none.") return =<< R.findRoot
      let rootDir = R.toAbsolutePath root (R.Relative "")
      self <- Env.getExecutablePath
      outline <- either (const (firmianaMake self rootDir [ "--output=/dev/null" ]     -- `make` reports what is wrong with elm.json
                                 >> failWith "`fmn test` cannot read the elm.json of this project.")) return
                   =<< Outline.read root
      hasTests <- Dir.doesDirectoryExist (rootDir </> "tests")

      (projectDirs, direct, indirect) <-
        case outline of
          Outline.App (Outline.AppOutline _ dirs deps depsIndirect testDeps testIndirect) ->
            do  let (direct, indirect) = splitDirect (Map.union deps testDeps) (Map.union depsIndirect testIndirect)
                return (map (R.toAbsolutePath root) (NE.toList dirs), direct, indirect)
          Outline.Pkg (Outline.PkgOutline _ _ _ _ _ deps testDeps _) ->
            do  let constraints = Map.union deps testDeps
                -- EXPECT-1: an application needs elm/json, which a package without tests may not have; it is indirect then
                solution <- solve (Map.union constraints (Map.singleton Pkg.json (Con.untilNextMajor V.one)))
                let (direct, indirect) = splitDirect (Map.intersection solution constraints) (Map.difference solution constraints)
                return ([ rootDir </> "src" ], direct, indirect)

      sourceDirs <- fmap List.nub $ mapM Dir.canonicalizePath (projectDirs ++ [ rootDir </> "tests" | hasTests ])

      -- the files of the suites, and the files that may hold EXPECT pragmas: those named, else src/ and tests/
      found <- Find.testFiles rootDir args
      named <- mapM Dir.canonicalizePath (either (const []) id found)
      searched <-
        if null args
          then
            do  existing <- filterM Dir.doesDirectoryExist sourceDirs
                mapM Dir.canonicalizePath . concat =<< mapM Find.modulesUnder existing
          else return named
      canonicalRoot <- Dir.canonicalizePath rootDir
      plan <- orFail =<< Expect.discover canonicalRoot sourceDirs searched
      let cases = Expect._cases plan
      let skips = Expect._skips plan
      let errors = Expect._errors plan
      let hasPragmas = not (null cases && null skips && null errors)
      let adding = not (null cases && null errors)       -- the builds read the pragmas (Parse.Expect)

      files <- case found of
        Right _ -> return (filter (`notElem` Expect._broken plan) named)          -- the report says which are left out
        Left problem -> if hasPragmas && null args then return [] else failWith problem

      -- a project without elm-explorations/test can have expectations, but no suites
      let allDeps = Map.union direct indirect
      suiteFiles <-
        if any ((== "elm-explorations/test") . Pkg.toChars) (Map.keys allDeps)
          then
            do  requireElmTest allDeps
                return files
          else
            do  tests <- filterM importsTest files
                when (not hasPragmas || not (null tests)) (requireElmTest allDeps)
                return []
      _ <- orFail (mapM (Find.moduleNameOf sourceDirs) suiteFiles)

      -- the builds of a project with expectations have a folder of their own: its cached modules hold the added functions
      let genDir = rootDir </> "elm-stuff" </> (if adding then "firmiana-expect" else "firmiana-test")
      let genSrc = genDir </> "src"
      Dir.createDirectoryIfMissing True (genSrc </> "FirmianaTest")
      corePackages <- CorePackages.readSetting (R.elm_json root)
      writeBytesIfChanged (genDir </> "elm.json") (elmJson corePackages genSrc sourceDirs direct indirect)

      let reportArgs = [ "--report=json" | Just _ <- [ report ] ]
      let wasm = target == Just Wasm.TargetWasm
      let build :: IO () -> IO ()       -- a build that adds the functions of the pragmas; the programs do not see the variable
          build make =
            do  when adding (Env.setEnv Parse.Expect.variable "1")
                make
                Env.setEnv Parse.Expect.variable ""
      let checked = List.nub (suiteFiles ++ Expect._files plan)
      unless (null checked) $
        build (firmianaMake self genDir (checked ++ [ "--output=/dev/null" ] ++ reportArgs))

      genRoot <- Dir.withCurrentDirectory genDir R.pwd
      modules <- mapM (testsOf genRoot) suiteFiles
      let withTests = [ m | m@(_, _ : _) <- modules ]
      when (null withTests && not hasPragmas) (failWith (noTestsFound args))

      let buildProgram main program =
            build $ FfiProject.building root rootDir $ firmianaMake self genDir $
              [ "src" </> main, "--output=" ++ program ]
              ++ [ "--target=wasm" | wasm ]
              ++ [ "--cc=" ++ c | Just c <- [ cc ] ]
              ++ reportArgs

      suiteCode <-
        if null withTests
          then return Exit.ExitSuccess
          else
            do  seed <- maybe CommandIO.randomSeed return maybeSeed
                let fuzz = maybe 100 id maybeFuzz
                listAll <- (== Just "1") <$> Env.lookupEnv "FIRMIANA_TEST_LIST"
                let command =
                      unwords $ [ "fmn test --fuzz=" ++ show fuzz, "--seed=" ++ show seed ] ++ [ "--target=wasm" | wasm ] ++ args

                mapM_ (\(name, source) -> CommandIO.writeIfChanged (genSrc </> "FirmianaTest" </> name) source) reporterSources
                CommandIO.writeIfChanged (genSrc </> mainFile) (mainModule seed fuzz command listAll withTests)

                let program = genDir </> (if wasm then "runner.wasm" else WinHost.withExe "runner")
                buildProgram mainFile program

                IO.hFlush IO.stdout
                -- with --report=json, stdout holds the report of the expectations alone
                let quiet process = case report of
                      Just _ -> process { Proc.std_out = Proc.UseHandle IO.stderr }
                      Nothing -> process
                if wasm
                  then
                    do  wasmtime <- wasmtimeProgram
                        started <- E.try (runProgram (quiet (Proc.proc wasmtime [ "run", program ])))
                        either (noWasmtime wasmtime) return started
                  else runProgram (quiet (Proc.proc program []))

      suiteExit <-
        case suiteCode of
          Exit.ExitSuccess -> return 0
          Exit.ExitFailure n | n == 2 || n == 3 -> return n
          Exit.ExitFailure n ->
            do  IO.hPutStrLn IO.stderr $
                  "\nfirmiana test: the test program stopped before its summary (" ++ WinHost.exitText n
                  ++ ").\nA crash in a test (Debug.todo, a runtime error, no more stack or memory) ends the run: there is nothing to catch it."
                return 1

      expectExit <-
        if not hasPragmas
          then return 0
          else
            do  (results, logs) <-
                  if null cases
                    then return ([], [])
                    else
                      do  CommandIO.writeIfChanged (genSrc </> Expect.mainFile) (Expect.mainModule cases)
                          let program = genDir </> (if wasm then "expect.wasm" else WinHost.withExe "expect")
                          buildProgram Expect.mainFile program
                          if wasm
                            then
                              do  wasmtime <- wasmtimeProgram
                                  started <- E.try (Expect.execute genDir wasmtime [ "run", program ] cases)
                                  either (noWasmtime wasmtime) return started
                            else Expect.execute genDir program [] cases
                case report of
                  Nothing ->
                    do  IO.hFlush IO.stdout
                        B.hPutBuilder IO.stdout (B.stringUtf8 (unlines logs ++ Expect.humanReport results skips errors))
                  Just _ ->
                    do  B.hPutBuilder IO.stderr (B.stringUtf8 (unlines logs))
                        B.hPutBuilder IO.stdout (Encode.encode (Expect.jsonReport results skips errors) <> B.char7 '\n')
                IO.hFlush IO.stdout
                return (if all Expect.passed results && null errors then 0 else 2)

      let code = if suiteExit == 1 then 1 else if expectExit /= 0 then expectExit else suiteExit
      if code == 0 then Exit.exitSuccess else Exit.exitWith (Exit.ExitFailure code)


wasmtimeProgram :: IO FilePath
wasmtimeProgram =
  maybe "wasmtime" id <$> Env.lookupEnv "WASMTIME"


noWasmtime :: FilePath -> E.IOException -> IO a
noWasmtime wasmtime e =
  failWith ("cannot run `" ++ wasmtime ++ "` (set WASMTIME): " ++ show e)


importsTest :: FilePath -> IO Bool
importsTest file =
  do  source <- BS.readFile file
      let isTestImport line =
            line == BS8.pack "import Test" || BS.isPrefixOf (BS8.pack "import Test ") line
            || BS.isPrefixOf (BS8.pack "import Test.") line
      return (any isTestImport (BS8.lines source))


testsOf :: R.Root -> FilePath -> IO (String, [String])
testsOf genRoot file =
  do  parsed <- Find.exposedValues file
      case parsed of
        Nothing -> failWith ("fmn test: cannot parse " ++ file)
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
    [ "module FirmianaTestRunner exposing (main)", "", "import Cli", "import FirmianaTest.Report", "import Test" ]
    ++ [ "import " ++ name | (name, _) <- modules ]
    ++ [ "", "", "main : Cli.Program", "main =", "    FirmianaTest.Report.run"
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
    Just ('{', more) | not corePackages -> BS8.pack "{\n    \"firmiana-core-packages\": false," <> more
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
        failWith ("`fmn test` needs version 2 of elm-explorations/test, but elm.json has " ++ V.toChars version ++ ".")
    [] ->
      failWith "You must have \"elm-explorations/test\" in your \"test-dependencies\" or \"dependencies\" to run `fmn test`."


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
                Left _ -> failWith "fmn test: cannot get the package registry to choose the versions of the dependencies."
                Right (Solver.Env cache' _ connection registry) ->
                  maybe (failWith "fmn test: no versions satisfy the dependencies and test-dependencies of elm.json.") return
                    . solved =<< Solver.verify cache' connection registry constraints
  where
    solved result =
      case result of
        Solver.Ok details -> Just (Map.map (\(Solver.Details version _) -> version) details)
        _ -> Nothing



-- HELPERS


-- | `fmn make` in `dir`; its progress (stdout) is dropped, its errors (stderr) are shown; a failure ends `fmn test`
firmianaMake :: FilePath -> FilePath -> [String] -> IO ()
firmianaMake self dir args =
  do  IO.hFlush IO.stdout
      quiet <- IO.openFile NullDevice.path IO.WriteMode      -- withCreateProcess closes it
      code <- Proc.withCreateProcess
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


orFail :: Either Find.Problem a -> IO a
orFail =
  either failWith return


failWith :: String -> IO a
failWith message =
  do  IO.hPutStrLn IO.stderr message
      Exit.exitWith (Exit.ExitFailure 1)
