module CommandIO
  ( toStderr
  , exitAsProgram
  , randomSeed
  , writeIfChanged
  )
  where

-- WIN-D3: what `ficus run` and `ficus test` ask the system for beyond `make`. The translated compiler has this module by hand
-- (ficus-tools/t5/kernel/Terminal/CommandIO.fic): duplicated handles, times and text with a given encoding have no rule in t5.

import qualified Control.Exception as E
import qualified Data.Time.Clock.POSIX as Time
import qualified GHC.IO.Handle as Handle
import qualified System.Directory as Dir
import qualified System.Exit as Exit
import qualified System.IO as IO


-- | while `work` runs, what it writes to stdout goes to stderr
toStderr :: IO a -> IO a
toStderr work =
  do  IO.hFlush IO.stdout
      saved <- Handle.hDuplicate IO.stdout
      Handle.hDuplicateTo IO.stderr IO.stdout
      work `E.finally` (IO.hFlush IO.stdout >> Handle.hDuplicateTo saved IO.stdout >> IO.hClose saved)


-- | end as the program that ended with `code`; killed by signal -n: the shell's 128+n. (Windows: the code as it is, also that of a
-- crash, 0xC0000005, which has more than 8 bits)
exitAsProgram :: Exit.ExitCode -> IO a
exitAsProgram code =
  case code of
    Exit.ExitFailure n | n < 0 -> Exit.exitWith (Exit.ExitFailure (128 - n))
    _ -> Exit.exitWith code


randomSeed :: IO Int
randomSeed =
  do  now <- Time.getPOSIXTime
      let micros = floor (now * 1000000) :: Integer
      return (fromInteger (1000 + (micros * 2654435761) `mod` 407199254740991))


-- | a text file, UTF-8
writeIfChanged :: FilePath -> String -> IO ()
writeIfChanged file text =
  do  exists <- Dir.doesFileExist file
      same <- if exists then (== text) <$> readUtf8 file else return False
      if same then return () else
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
