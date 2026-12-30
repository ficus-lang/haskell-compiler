module Native
  ( ccParser
  , cPathFor
  , precheck
  , compile
  , compileUnit
  , runCc
  , ccFlags
  , buildFlags
  , resolve
  , findProg
  )
  where

-- DX0: native executables. `make --output=NAME` (no extension) writes the generated C to elm-stuff/firmiana-native/NAME.c and runs
-- the system C compiler on it. The generated C carries its whole runtime (Firmiana.Mono.CRuntime embeds runtime/*.h), so no
-- include directory is needed. The compiler is `--cc=PROG`, else $CC, else `cc`; either may hold words ("ccache gcc").

import qualified Control.Exception as E
import qualified Data.List as List
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.FilePath as FP
import qualified System.Process as Proc

import Terminal (Parser(..))

import qualified CcFlags
import qualified CcMessages
import qualified Firmiana.DevBuild as DevBuild
import qualified NativePopcnt
import qualified NativeSplit
import qualified WinHost


ccParser :: Parser String
ccParser =
  Parser
    { _singular = "C compiler"
    , _plural = "C compilers"
    , _parser = Just
    , _suggest = \_ -> return []
    , _examples = \_ -> return ["gcc", "clang", "tcc"]
    }


-- | where the C of executable `exe` is written, relative to the project root: elm-stuff/firmiana-native/<file name>.c
cPathFor :: FilePath -> FilePath
cPathFor exe =
  "elm-stuff" FP.</> "firmiana-native" FP.</> (FP.takeFileName exe FP.<.> "c")


-- | the flags of the recipe of targets/run_all.py and the gates, without the warning flags (those are for the tests):
-- C99, no contraction of floating point (output must equal JavaScript's), no errno from the math functions (SMALL-1: the runtime
-- reads errno after system calls only), -O2 with CcFlags, or -O0 -g with --debug
ccFlags :: Bool -> [String]
ccFlags debug =
  ["-std=c99", "-ffp-contract=off", "-fno-math-errno"] ++ (if debug then ["-O0", "-g"] else CcFlags.optimized)


-- | DEV-1: the flags of a development build
devCcFlags :: [String]
devCcFlags =
  ["-std=c99", "-ffp-contract=off", "-fno-math-errno", "-O0"]


-- | the flags of this build: a development build (Firmiana.DevBuild), else those of `ccFlags`
buildFlags :: Bool -> IO [String]
buildFlags debug =
  do  dev <- DevBuild.get
      return (if dev then devCcFlags else ccFlags debug)


-- | the C compiler, its extra words and where the name came from
resolve :: Maybe String -> IO (String, [String], String)
resolve flag =
  case fmap words flag of
    Just (p : more) -> return (p, more, "--cc")
    _ ->
      do  env <- Env.lookupEnv "CC"
          case fmap words env of
            Just (p : more) -> return (p, more, "CC")
            _ -> return ("cc", [], "the default")


-- | Nothing when the C compiler is there, else the report (in the "@@ TITLE" form of Exit.MakeFirmiana)
precheck :: Maybe String -> FilePath -> IO (Maybe String)
precheck flag exe =
  do  (prog, _, from) <- resolve flag
      found <- findProg prog
      return $
        case found of
          Just _ -> Nothing
          Nothing -> Just (noCompiler prog from exe)


findProg :: String -> IO (Maybe FilePath)
findProg prog
  | FP.takeFileName prog /= prog =      -- a path (WIN-D: with either separator on Windows)
      do  let file = WinHost.withExe prog
          there <- Dir.doesFileExist file
          ok <- if there then Dir.executable <$> Dir.getPermissions file else return False
          return (if ok then Just file else Nothing)
  | otherwise = Dir.findExecutable prog


noCompiler :: String -> String -> FilePath -> String
noCompiler prog from exe =
  "@@ NO C COMPILER\n"
    ++ "I need a C compiler to make the executable " ++ exe ++ ", but I cannot find `" ++ prog ++ "` ("
    ++ (case from of { "--cc" -> "given with --cc"; "CC" -> "from the CC environment variable"; _ -> "the default" }) ++ ").\n"
    ++ "\n"
    ++ "Install gcc, clang or tcc, or name the compiler with --cc=PROG or CC=PROG."


-- | run the C compiler on `cFile`, writing `exe`; its own messages go to the terminal. Left = the report
-- FFI-a2: `objects` (the compiled shims) and `linkFlags` (ldflags, pkg-config --libs, -l) of the "c-ffi" settings (NativeFfi)
-- follow the C file; both are empty for a program without them, and the command is then the one of DX0.
-- CS-2: `parts`: the C files of a large program, compiled side by side (NativeSplit); [] when `cFile` is the program
compile :: Maybe String -> Bool -> [FilePath] -> FilePath -> FilePath -> [FilePath] -> [String] -> IO (Either String ())
compile flag debug parts cFile exe objects linkFlags =
  do  (prog, more, from) <- resolve flag
      popcnt <- NativePopcnt.flags prog more (cFile ++ ".popcnt.c")      -- RT-PERF1: -mpopcnt for an x86-64 gcc or clang
      flags <- buildFlags debug
      Dir.createDirectoryIfMissing True (FP.takeDirectory exe)
      compiled <- if null parts then return (Right [cFile]) else NativeSplit.compileParts prog (more ++ flags ++ popcnt) parts
      case compiled of
        Left (NativeSplit.NoCompiler _) -> return (Left (noCompiler prog from exe))
        Left (NativeSplit.Failed n args) -> return (Left (failed prog args n))
        Right files ->
          do  let args = more ++ flags ++ popcnt ++ files ++ objects ++ ["-o", exe] ++ linkFlags ++ ["-lm"]
              result <- E.try (Proc.withCreateProcess (Proc.proc prog args) (\_ _ _ p -> Proc.waitForProcess p))
              if null parts then return () else NativeSplit.removeObjects files
              return $
                case result of
                  Left e ->
                    let _ = e :: E.IOException in Left (noCompiler prog from exe)
                  Right Exit.ExitSuccess ->
                    Right ()
                  Right (Exit.ExitFailure n) ->
                    Left (failed prog args n)
  where
    failed prog args n =
                 ( "@@ C COMPILER FAILED\n"
                   ++ "The C compiler failed (exit code " ++ show n ++ ") on the generated C, so there is no executable " ++ exe ++ ".\n"
                   ++ "\n"
                   ++ "The command was:\n"
                   ++ "\n"
                   ++ "    " ++ List.unwords (prog : args) ++ "\n"
                   ++ "\n"
                   ++ "The C that Firmiana generates should always compile, so this is probably a bug in Firmiana (or a C compiler\n"
                   ++ "that does not accept C99)."
                 )


-- | FFI-a2: compile one shim of the "c-ffi" settings (`args` hold its flags, -c, the source, -o and the object). Left = the report.
-- FFI-CHECK: `messages`: the file for those of the C compiler, else they go to the terminal
compileUnit :: Maybe String -> FilePath -> Maybe FilePath -> [String] -> IO (Either String ())
compileUnit flag exe messages args0 =
  do  (prog, more, from) <- resolve flag
      let args = more ++ args0
      result <- E.try (CcMessages.run messages prog args)
      return $
        case result of
          Left e ->
            let _ = e :: E.IOException in Left (noCompiler prog from exe)
          Right Exit.ExitSuccess ->
            Right ()
          Right (Exit.ExitFailure n) ->
            Left ( "@@ C SHIM FAILED\n"
                   ++ "The C compiler failed (exit code " ++ show n ++ ") on a C source of the \"c-ffi\" settings, so there is no\n"
                   ++ "executable " ++ exe ++ ". The command was:\n"
                   ++ "\n"
                   ++ "    " ++ List.unwords (prog : args)
                 )


-- | R4b: run the C compiler with `args` for the output `exe` (HostReactor.compile). Left = the report: `title`, `why`, the command
runCc :: Maybe String -> FilePath -> String -> String -> [String] -> IO (Either String ())
runCc flag exe title why args0 =
  do  (prog, more, from) <- resolve flag
      let args = more ++ args0
      result <- E.try (Proc.withCreateProcess (Proc.proc prog args) (\_ _ _ p -> Proc.waitForProcess p))
      return $
        case result of
          Left e ->
            let _ = e :: E.IOException in Left (noCompiler prog from exe)
          Right Exit.ExitSuccess ->
            Right ()
          Right (Exit.ExitFailure n) ->
            Left (title ++ "\n" ++ why ++ "\n\nExit code " ++ show n ++ " of:\n\n    " ++ List.unwords (prog : args))
