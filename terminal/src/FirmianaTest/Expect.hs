{-# OPTIONS_GHC -Wall #-}
module FirmianaTest.Expect
  ( Plan(..)
  , Case(..)
  , Skip(..)
  , Error(..)
  , Result(..)
  , Status(..)
  , discover
  , mainFile
  , mainModule
  , execute
  , passed
  , humanReport
  , jsonReport
  )
  where


-- EXPECT-1 (docs/notes/EXPECT-1.md): the EXPECT pragmas of `fmn test`. The functions they become are added by the builds
-- (Parse.Expect); here: which files have pragmas, the program that calls the functions, running it and the report.
--
-- The program prints one line per function, from the index given as its argument. A crash ends the program; the lines it wrote
-- tell which function crashed, and the program starts again after it, so every other expectation is still run.


import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.UTF8 as BU
import qualified Data.List as List
import qualified Data.Maybe as Maybe
import qualified System.Exit as Exit
import System.FilePath ((</>))
import qualified System.FilePath as FP
import qualified System.IO as IO
import qualified System.Process as Proc

import qualified File
import qualified Firmiana.ElmStrict as ElmStrict
import qualified FirmianaTest.Find as Find
import qualified Json.Encode as Encode
import qualified Json.String as Json
import qualified Parse.Expect as Parse
import qualified Parse.Module
import qualified WinHost



-- PLAN


data Plan =
  Plan
    { _files :: [FilePath]          -- the files of the modules with a case
    , _cases :: [Case]
    , _skips :: [Skip]
    , _errors :: [Error]
    , _broken :: [FilePath]         -- the files that are left out because they do not parse
    }


data Case =
  Case
    { _path :: String               -- as the report names the file
    , _line :: Int
    , _expression :: String
    , _module :: String
    , _function :: String
    }


-- | a pragma that is not run: file, line, why
data Skip =
  Skip String Int String


-- | a pragma that is not well formed, or a module that does not parse: file, line, what is wrong
data Error =
  Error String Int String


-- | the pragmas of the files; `rootDir` and `sourceDirs` and `files` are canonical
discover :: FilePath -> [FilePath] -> [FilePath] -> IO (Either Find.Problem Plan)
discover rootDir sourceDirs files =
  do  sources <- mapM readSource (List.sort (List.nub files))
      plans <- mapM (planFile rootDir sourceDirs) sources
      return (fmap merge (sequence plans))
  where
    merge plans =
      Plan (concatMap _files plans) (concatMap _cases plans) (concatMap _skips plans) (concatMap _errors plans)
        (concatMap _broken plans)

    readSource file =
      do  source <- File.readUtf8 file
          return (file, source)


-- | a module that does not parse is left out, and said to be, when it mentions expectations and either has no case (nothing
-- would compile it) or has a pragma that is not well formed (the tests of the other modules are to run)
planFile :: FilePath -> [FilePath] -> (FilePath, BS.ByteString) -> IO (Either Find.Problem Plan)
planFile rootDir sourceDirs (file, source) =
  do  broken <-
        case Parse.mentions source of
          Just first | not effect && (null cases || not (null bad)) ->
            do  let fmn = FP.takeExtension file == ".fmn"
                parsed <- ElmStrict.parse fmn (ElmStrict.isElmModule fmn) Parse.Module.Application (Parse.repair source)
                let line = maybe first fst (Maybe.listToMaybe bad)
                return (either (const (Just line)) (const Nothing) parsed)

          _ ->
            return Nothing

      return (plan broken)
  where
    pragmas = Parse.find source
    bad = Parse.issues source
    errors = [ Error path line why | (line, why) <- bad ]
    path = map slash (FP.makeRelative rootDir file)
    slash c = if c == '\\' then '/' else c

    skips why chosen =
      [ Skip path (Parse._line p) (why p) | p <- chosen ]

    notYet p =
      case Parse._kind p of
        Parse.ExpectCrash -> "EXPECT_CRASH is not run yet"
        _ -> "EXPECT_OUTPUT is not run yet"

    isCase p =
      case Parse._kind p of
        Parse.Expect -> True
        _ -> False

    (cases, others) = List.partition isCase pragmas
    skipped = skips notYet others
    effect = any (BS.isPrefixOf (BU.fromString "effect module ")) (BS8.lines source)

    plan broken =
      case broken of
        Just line ->
          let why = "this module does not parse, so its tests are not run; `fmn make " ++ path ++ "` shows why"
          in Right (Plan [] [] skipped (errors ++ [ Error path line why ]) [ file ])

        Nothing | null cases ->
          Right (Plan [] [] skipped errors [])

        Nothing | effect ->
          Right (Plan [] [] (skips (\_ -> "EXPECT is not run: `fmn test` cannot build an effect module") cases ++ skipped) errors [])

        Nothing ->
          do  name <- Find.moduleNameOf sourceDirs file
              let make n p =
                    Case path (Parse._line p) (BU.toString (Parse._text p)) name (name ++ "." ++ Parse.valueName source n)
              return (Plan [ file ] (zipWith make [ 1 .. length cases ] cases) skipped errors [])



-- THE PROGRAM


mainFile :: FilePath
mainFile =
  "FirmianaExpectRunner.fmn"


mainModule :: [Case] -> String
mainModule cases =
  unlines $
    [ "module FirmianaExpectRunner exposing (main)", "", "import Cli", "import Console", "import Task exposing (Task)" ]
    ++ [ "import " ++ name | name <- List.nub (map _module cases) ]
    ++ [ "", "", "expectations : List (() -> List String)", "expectations =" ]
    ++ functions (map _function cases)
    ++
    [ "", "", "step : List (() -> List String) -> Task x Int"
    , "step left ="
    , "    case left of"
    , "        [] ->"
    , "            Task.succeed 0"
    , ""
    , "        expectation :: rest ->"
    , "            Console.printLine (\"\\u{0001}\" ++ String.concat (List.map (\\side -> \"\\t\" ++ side) (expectation ())))"
    , "                |> Task.andThen (\\_ -> Console.flush)"
    , "                |> Task.andThen (\\_ -> step rest)"
    , "", "", "from : List String -> Int"
    , "from arguments ="
    , "    Maybe.withDefault 0 (Maybe.andThen String.toInt (List.head arguments))"
    , "", "", "main : Cli.Program"
    , "main ="
    , "    Cli.program never (Cli.arguments |> Task.andThen (\\arguments -> step (List.drop (from arguments) expectations)))"
    ]
  where
    functions names =
      case names of
        [] -> [ "    []" ]
        first : rest -> ("    [ " ++ first) : map ("    , " ++) rest ++ [ "    ]" ]



-- RUNNING


data Status
  = Passed
  | Differs String String           -- the two sides of a comparison
  | False_
  | Crashed String


data Result =
  Result Case Status


passed :: Result -> Bool
passed (Result _ status) =
  case status of
    Passed -> True
    _ -> False


-- | runs `program arguments FROM` until every case has a result; also the other lines of its standard output (Debug.log).
-- `dir` holds the two files the output goes to
execute :: FilePath -> FilePath -> [String] -> [Case] -> IO ([Result], [String])
execute dir program arguments =
  go 0
  where
    go from cases =
      case cases of
        [] -> return ([], [])
        _ ->
          do  (code, out, err) <- start from
              let (logs, results) = readOutput cases out
              let got = length results
              case drop got cases of
                [] ->
                  return (results, logs)

                culprit : rest ->
                  do  (more, moreLogs) <- go (from + got + 1) rest
                      return (results ++ Result culprit (Crashed (crashText code err)) : more, logs ++ moreLogs)

    start :: Int -> IO (Exit.ExitCode, BS.ByteString, BS.ByteString)
    start from =
      do  let outFile = dir </> "expect.out"
          let errFile = dir </> "expect.err"
          out <- IO.openFile outFile IO.WriteMode          -- withCreateProcess closes both
          err <- IO.openFile errFile IO.WriteMode
          code <- Proc.withCreateProcess
                    ((Proc.proc program (arguments ++ [ show from ]))
                      { Proc.std_out = Proc.UseHandle out, Proc.std_err = Proc.UseHandle err, Proc.delegate_ctlc = True })
                    (\_ _ _ p -> Proc.waitForProcess p)
          outBytes <- BS.readFile outFile
          errBytes <- BS.readFile errFile
          return (code, outBytes, errBytes)


readOutput :: [Case] -> BS.ByteString -> ([String], [Result])
readOutput cases out =
  go cases (map (strip . BU.toString) (BS8.lines out))
  where
    strip text = if not (null text) && last text == '\r' then init text else text

    go left rows =
      case rows of
        [] -> ([], [])
        ('\1' : sides) : more ->
          case left of
            [] -> go left more
            c : rest ->
              let (logs, results) = go rest more
              in (logs, Result c (statusOf (splitTabs sides)) : results)

        row : more ->
          let (logs, results) = go left more
          in (row : logs, results)

    statusOf sides =
      case sides of
        [] -> Passed
        [ _ ] -> False_
        a : b : _ -> Differs a b

    splitTabs text =
      case text of
        '\t' : more ->
          let (side, rest) = break (== '\t') more
          in side : splitTabs rest

        _ -> []


crashText :: Exit.ExitCode -> BS.ByteString -> String
crashText code err =
  let
    text = take 20 (dropWhile null (lines (BU.toString err)))
  in
  if not (null text)
    then List.intercalate "\n" (map (filter (\c -> c >= ' ' || c == '\t')) text)
    else
      case code of
        Exit.ExitSuccess -> "the program ended without a result"
        Exit.ExitFailure n -> "the program stopped: " ++ WinHost.exitText n



-- REPORT


humanReport :: [Result] -> [Skip] -> [Error] -> String
humanReport results skips errors =
  unlines $
    concatMap one results
    ++ [ "ERROR " ++ path ++ ":" ++ show line ++ ": " ++ why | Error path line why <- errors ]
    ++ [ path ++ ":" ++ show line ++ ": " ++ why | Skip path line why <- skips ]
    ++ [ "expect: " ++ show (count isPassed) ++ " passed, " ++ show (count isFailed) ++ " failed, "
         ++ show (count isCrashed) ++ " crashed" ++ errorCount ]
  where
    errorCount =
      case length errors of
        0 -> ""
        1 -> ", 1 error"
        n -> ", " ++ show n ++ " errors"

    count which = length [ () | Result _ status <- results, which status ]

    one (Result c status) =
      let
        block word rest =
          [ word ++ " " ++ _path c ++ ":" ++ show (_line c) ] ++ indent (lines (_expression c)) ++ rest ++ [ "" ]
      in
      case status of
        Passed -> []
        Differs left right -> block "FAIL" [ "    left:  " ++ left, "    right: " ++ right ]
        False_ -> block "FAIL" []
        Crashed message -> block "CRASH" (indent (lines message))

    indent = map ("    " ++)


isPassed :: Status -> Bool
isPassed status =
  case status of
    Passed -> True
    _ -> False


isFailed :: Status -> Bool
isFailed status =
  case status of
    Differs _ _ -> True
    False_ -> True
    _ -> False


isCrashed :: Status -> Bool
isCrashed status =
  case status of
    Crashed _ -> True
    _ -> False


jsonReport :: [Result] -> [Skip] -> [Error] -> Encode.Value
jsonReport results skips errors =
  let
    count which = Encode.int (length [ () | Result _ status <- results, which status ])
    key text = Json.fromChars text
    text_ = Encode.chars

    at path line status more =
      Encode.object $
        [ (key "path", text_ path), (key "line", Encode.int line), (key "status", text_ status) ] ++ more

    one (Result c status) =
      let
        with word more =
          at (_path c) (_line c) word ((key "module", text_ (_module c)) : (key "expression", text_ (_expression c)) : more)
      in
      case status of
        Passed -> with "pass" []
        Differs left right -> with "fail" [ (key "left", text_ left), (key "right", text_ right) ]
        False_ -> with "fail" []
        Crashed message -> with "crash" [ (key "message", text_ message) ]

    skip (Skip path line why) =
      at path line "skipped" [ (key "message", text_ why) ]

    wrong (Error path line why) =
      at path line "error" [ (key "message", text_ why) ]
  in
  Encode.object
    [ (key "type", text_ "expect")
    , (key "passed", count isPassed)
    , (key "failed", count isFailed)
    , (key "crashed", count isCrashed)
    , (key "skipped", Encode.int (length skips))
    , (key "errors", Encode.int (length errors))
    , (key "results", Encode.array (map one results ++ map skip skips ++ map wrong errors))
    ]
