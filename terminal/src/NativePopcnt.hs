module NativePopcnt
  ( flags
  )
  where

-- RT-PERF1 (part 4): the bit count of Int64 and Word64 (`popCount`) is the POPCNT instruction when the C is built with -mpopcnt (runtime/fmn_sized.h),
-- and a program built with it asks the processor once at start (runtime/fmn_rt.h). The flag exists only for x86-64 compilers that take it, so
-- the C compiler is asked, with a small program and -E, whether `-mpopcnt` gives it __x86_64__ and __POPCNT__: gcc and clang on x86-64 say yes
-- (a Windows build with llvm-mingw or `zig cc` too); a compiler for aarch64 or wasm32, which refuses the flag, TinyC, which has no such flag, and
-- every other say no, and the program is built as before. FIRMIANA_NO_POPCNT=1 asks no question and passes nothing. The compile of a program is
-- the one place that calls it per build (Native.compile, Win64.compileTo, HostReactor.compile).

import qualified Control.Exception as E
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.IO as IO
import qualified System.Process as Proc

import qualified Firmiana.DevBuild as DevBuild
import qualified NullDevice


-- | ["-mpopcnt"] when the C compiler `prog` with its words `more` takes it for an x86-64 target, else []; `probe` is a file name for the
-- small program (it is removed again)
flags :: String -> [String] -> FilePath -> IO [String]
flags prog more probeFile =
  do  off <- Env.lookupEnv "FIRMIANA_NO_POPCNT"
      dev <- DevBuild.get     -- DEV-1: a development build asks no question
      case off of
        _ | dev -> return []
        Just "1" -> return []
        _ ->
          do  written <- E.try (writeFile probeFile probeProgram) :: IO (Either E.IOException ())
              case written of
                Left _ -> return []
                Right () ->
                  do  ok <- runs prog (more ++ ["-mpopcnt", "-E", probeFile])
                      _ <- E.try (Dir.removeFile probeFile) :: IO (Either E.IOException ())
                      return (if ok then ["-mpopcnt"] else [])


-- | the compiler with `args`, its output not shown: True when it succeeded
runs :: String -> [String] -> IO Bool
runs prog args =
  do  result <- E.try $
                  do  null_ <- IO.openFile NullDevice.path IO.WriteMode
                      let p = (Proc.proc prog args) { Proc.std_in = Proc.NoStream, Proc.std_out = Proc.UseHandle null_, Proc.std_err = Proc.UseHandle null_ }
                      Proc.withCreateProcess p (\_ _ _ h -> Proc.waitForProcess h)
      return $
        case result of
          Right Exit.ExitSuccess -> True
          Right _ -> False
          Left e -> let _ = e :: E.IOException in False


-- | a program that does not preprocess unless the target is x86-64 and the flag defines __POPCNT__
probeProgram :: String
probeProgram =
  unlines
    [ "#if !defined(__x86_64__) || !defined(__POPCNT__) || !defined(__GNUC__) || defined(__TINYC__)"
    , "#error no popcnt for this target"
    , "#endif"
    ]
