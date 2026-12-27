module NativeHarden
  ( Harden(..)
  , none
  , flags
  , note
  )
  where

-- GUI-R4h (GUI planner rev 580; gui-host docs/SECURITY-REVIEW.md): the hardening flags of a native .gui, whose program runs in the
-- GUI host's UI process on input from the web process. Release builds: -fPIE -fstack-protector-strong -fstack-clash-protection
-- -D_FORTIFY_SOURCE=2 on every compile (the reactor unit and the FFI's shims), -pie -Wl,-z,relro,-z,now on the link; --debug builds
-- the same without FORTIFY (it needs optimization). Linux only. The C compiler is asked once per build, with a small program, which
-- of them it takes (-Werror, so a flag it would only warn about counts as refused, e.g. glibc's FORTIFY warning under tcc); the
-- others are left out and named in _skipped. A compiler that defines _FORTIFY_SOURCE itself (Ubuntu's gcc: 3) keeps its own level,
-- as gui-host's Makefile does. Plain native executables (--output=NAME) are not changed.

import qualified Control.Exception as E
import qualified System.Directory as Dir
import qualified System.Exit as Exit
import qualified System.FilePath as FP
import qualified System.Info as Info
import qualified System.IO as IO
import qualified System.Process as Proc

import qualified Native
import qualified NullDevice


data Harden =
  Harden
    { _compile :: [String]     -- after Native.ccFlags, before the -I, -c and the source
    , _link :: [String]        -- after the objects and libraries
    , _skipped :: [String]     -- the flags the compiler refused (empty off Linux: nothing is asked)
    }


none :: Harden
none = Harden [] [] []


-- | the hardening of a native .gui for the C compiler of `ccFlag` (as Native: --cc, $CC, cc); `debug` leaves FORTIFY out.
-- `scratch` is a directory for the probe (elm-stuff); nothing is left there
flags :: Maybe String -> Bool -> FilePath -> IO Harden
flags ccFlag debug scratch
  | Info.os /= "linux" = return none
  | otherwise =
      do  (prog, more, _) <- Native.resolve ccFlag
          Dir.createDirectoryIfMissing True scratch
          let src = scratch FP.</> "firmiana-harden.c"
              exe = scratch FP.</> "firmiana-harden"
              base = more ++ Native.ccFlags debug ++ ["-Werror"]
              try args = probe prog (base ++ args ++ [src, "-o", exe])
          writeFile src probeProgram
          predefined <- not <$> try ["-DFIRMIANA_NO_FORTIFY_GIVEN"]
          let fortify = if debug || predefined then [] else [["-U_FORTIFY_SOURCE", "-D_FORTIFY_SOURCE=2"]]
              compileGroups = [["-fPIE"], ["-fstack-protector-strong"], ["-fstack-clash-protection"]] ++ fortify
              linkGroups = [["-pie"], ["-Wl,-z,relro,-z,now"]]
          allOk <- try (concat compileGroups ++ concat linkGroups)
          (cOk, cNo) <- if allOk then return (concat compileGroups, []) else pick try [] compileGroups
          (lOk, lNo) <- if allOk then return (concat linkGroups, []) else pick try cOk linkGroups
          mapM_ (\f -> E.try (Dir.removeFile f) :: IO (Either E.IOException ())) [src, exe]
          return (Harden cOk lOk (cNo ++ lNo))


-- | the flags left out, on stderr (nothing when none was)
note :: Harden -> IO ()
note h =
  case _skipped h of
    [] -> return ()
    skipped -> IO.hFlush IO.stdout >> IO.hPutStrLn IO.stderr ("Note: the C compiler does not take " ++ unwords skipped ++ ", so the app is built without them.")


-- | each group alone (with `with`, the accepted compile flags, for the link groups): the accepted ones and the refused ones
pick :: ([String] -> IO Bool) -> [String] -> [[String]] -> IO ([String], [String])
pick try with groups =
  do  results <- mapM (\g -> (,) g <$> try (with ++ g)) groups
      return (concat [g | (g, True) <- results], concat [g | (g, False) <- results])


-- | the compiler with `args`, its output not shown: True when it succeeded
probe :: String -> [String] -> IO Bool
probe prog args =
  do  result <- E.try $
                  do  null_ <- IO.openFile NullDevice.path IO.WriteMode
                      let p = (Proc.proc prog args) { Proc.std_in = Proc.NoStream, Proc.std_out = Proc.UseHandle null_, Proc.std_err = Proc.UseHandle null_ }
                      Proc.withCreateProcess p (\_ _ _ h -> Proc.waitForProcess h)
      return $
        case result of
          Right Exit.ExitSuccess -> True
          Right _ -> False
          Left e -> let _ = e :: E.IOException in False


-- | a program that uses a buffer and a fortified call (so FORTIFY's warnings, if any, appear); with -DFIRMIANA_NO_FORTIFY_GIVEN it
-- fails to compile when the compiler defines _FORTIFY_SOURCE itself
probeProgram :: String
probeProgram =
  unlines
    [ "#include <stdio.h>"
    , "#include <string.h>"
    , "#if defined(FIRMIANA_NO_FORTIFY_GIVEN) && defined(_FORTIFY_SOURCE)"
    , "#error the compiler defines _FORTIFY_SOURCE"
    , "#endif"
    , "int main(int argc, char **argv) {"
    , "  char b[64];"
    , "  memset(b, 0, sizeof b);"
    , "  strncpy(b, argc > 0 ? argv[0] : \"x\", sizeof b - 1);"
    , "  return printf(\"%s\", argc > 9 ? b : \"\") < 0;"
    , "}"
    ]
