{-# LANGUAGE PatternGuards #-}
module NativeSplit
  ( Failure(..)
  , write
  , writeBeside
  , headerName
  , partsDir
  , compileParts
  , removeObjects
  )
  where

-- CS-2 (docs/notes/CS-2.md): the C of a large program as N files (Firmiana.Mono.CGen.Split), compiled side by side. The files are in
-- elm-stuff/firmiana-native/NAME.parts/: program.h, part00.c, part01.c, ...
--
-- The C compilers are started here and waited for in their order: no thread is needed, so the self-hosted compiler, which has none, does
-- the same on every system. What a compiler says goes to a file and is shown when it ends, so messages are not mixed.
--
--   FIRMIANA_SPLIT_LIMIT=N   the bytes of the program's own C from which it is divided (0: every program), instead of `sizeLimit`
--   FIRMIANA_CC_JOBS=N       the number of C compilers at a time, instead of `jobs`
--   FIRMIANA_SPLIT_C=1       `--output=x.c` writes x.parts/ beside x.c (writeBeside)

import qualified Control.Exception as E
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.Char as Char
import qualified Data.List as List
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.FilePath as FP
import qualified System.IO as IO
import qualified System.Info as Info
import qualified System.Process as Proc
import Text.Read (readMaybe)

import qualified File
import qualified Firmiana.Mono.CGen.Split as Split
import Firmiana.Mono.CGen.Pieces (CText)
import qualified Firmiana.Timings as Timings
import qualified WinHost


-- | below this many bytes of its own C a program is one file: its speed does not change, and it is compiled in at most about 15 s
-- (gcc) or 8 s (clang)
sizeLimit :: Int
sizeLimit =
  4000000


-- | the bytes for each file, and the most files
partSize, mostParts :: Int
partSize = 1500000
mostParts = 32


-- | a function of the runtime with a longer body (bytes) has one copy (Split)
longFunction :: Int
longFunction =
  600


partsDir :: FilePath -> FilePath
partsDir cFile =
  FP.dropExtension cFile ++ ".parts"


headerName :: String
headerName =
  "program.h"


-- | write the C for `cFile` as several files: their names; or [] when the program is to be one file, which the caller writes. `cc`: the
-- name of the C compiler (TinyC takes no longer for one file than this takes)
write :: File.Writer t -> String -> FilePath -> CText -> IO [FilePath]
write writer cc cFile ctext =
  do  limit <- maybe sizeLimit id <$> number "FIRMIANA_SPLIT_LIMIT"
      let size = Split.bodySize ctext
          count = max 2 (min mostParts (size `div` partSize))
          divided = if size < limit || "tcc" `List.isInfixOf` FP.takeFileName cc then Nothing else Split.split headerName longFunction count ctext
          dir = partsDir cFile
      stale <- Dir.doesDirectoryExist dir
      if stale then quietly (Dir.removeDirectoryRecursive dir) else return ()
      case divided of
        Nothing -> return []
        Just files ->
          do  quietly (Dir.removeFile cFile)
              Dir.createDirectoryIfMissing True dir
              File.writeBuilder writer (dir FP.</> headerName) (Split.fiHeader files)
              names <- mapM (writePart dir) (zip [0 ..] (Split.fiParts files))
              Timings.lap "C divided" ()
              return names
  where
    writePart dir (i, text) =
      do  let file = dir FP.</> partName i
          File.writeBuilder writer file text
          return file


-- | KNOWN-OWN: for `--output=x.c`, which stays one file: with FIRMIANA_SPLIT_C=1 the same C also as x.parts/, for a build that links C of
-- its own to it (firmiana-tests/t5/e1build.py). Before x.c is written: `write` removes a stale one
writeBeside :: File.Writer t -> FilePath -> CText -> IO ()
writeBeside writer cFile ctext =
  do  wanted <- Env.lookupEnv "FIRMIANA_SPLIT_C"
      case wanted of
        Just "1" -> write writer "cc" cFile ctext >> return ()
        _ -> return ()


partName :: Int -> String
partName i =
  "part" ++ (if i < 10 then "0" else "") ++ show i ++ ".c"



-- COMPILE


data Failure
  = Failed Int [String]           -- the exit code, and the arguments
  | NoCompiler E.IOException


-- | `prog args -c part -o object` for each part, some at a time: the objects
compileParts :: String -> [String] -> [FilePath] -> IO (Either Failure [FilePath])
compileParts prog args parts =
  do  most <- jobs
      result <- E.try (start (max 1 most) parts [])
      let objects = map objectOf parts
      case result of
        Left e -> removeObjects objects >> return (Left (NoCompiler e))
        Right (Just failure) -> removeObjects objects >> return (Left failure)
        Right Nothing -> return (Right objects)
  where
    argsFor part = args ++ ["-c", part, "-o", objectOf part]

    -- `running`: started and not yet waited for, the oldest first. A process is in scope until all have ended, or one has failed: the
    -- others are then stopped
    start most todo running =
      case (todo, running) of
        ([], []) -> return Nothing
        (part : rest, _) | length running < most ->
          do  said <- IO.openFile (messagesOf part) IO.WriteMode
              Proc.withCreateProcess ((Proc.proc prog (argsFor part)) { Proc.std_err = Proc.UseHandle said })
                (\_ _ _ h -> start most rest (running ++ [(part, h)]))
        (_, (part, h) : others) ->
          do  code <- Proc.waitForProcess h
              messages <- BS.readFile (messagesOf part)
              if BS.null messages then return () else B.hPutBuilder IO.stderr (B.byteString messages)
              quietly (Dir.removeFile (messagesOf part))
              case code of
                Exit.ExitSuccess -> start most todo others
                Exit.ExitFailure n -> return (Just (Failed n (argsFor part)))
        (_, []) -> return Nothing     -- not reached: `most` is at least 1


objectOf, messagesOf :: FilePath -> FilePath
objectOf part = FP.replaceExtension part "o"
messagesOf part = FP.replaceExtension part "err"


-- | after the link
removeObjects :: [FilePath] -> IO ()
removeObjects objects =
  mapM_ (\o -> quietly (Dir.removeFile o) >> quietly (Dir.removeFile (FP.replaceExtension o "err"))) objects


quietly :: IO () -> IO ()
quietly action =
  do  _ <- E.try action :: IO (Either E.IOException ())
      return ()



-- HOW MANY AT A TIME


-- | one for each processor, as far as the memory that is free now goes: 1 GB is left, and a C compiler takes up to `memoryEach`. At most
-- 4 where the memory is not known (Windows)
jobs :: IO Int
jobs =
  do  given <- number "FIRMIANA_CC_JOBS"
      case given of
        Just n -> return n
        Nothing ->
          do  (processors, free) <- machine
              return (max 1 (maybe (min 4 processors) (\mb -> min processors ((mb - 1000) `div` memoryEach)) free))


memoryEach :: Int
memoryEach =
  500


-- | the processors and the free memory in MB
machine :: IO (Int, Maybe Int)
machine
  | WinHost.onWindows =
      do  n <- number "NUMBER_OF_PROCESSORS"
          return (maybe 2 id n, Nothing)
  | Info.os == "darwin" =
      do  said <- E.try (Proc.readProcessWithExitCode "/usr/sbin/sysctl" ["-n", "hw.logicalcpu", "hw.memsize"] "")
          return $
            case said of
              Right (Exit.ExitSuccess, out, _) | [Just n, Just bytes] <- map readMaybe (words out) -> (n, Just (bytes `div` 2000000))      -- half of all: what is free is not told
              Right _ -> (2, Nothing)
              Left e -> let _ = e :: E.IOException in (2, Nothing)
  | otherwise =
      do  cpus <- linesOf "/proc/cpuinfo"
          memory <- linesOf "/proc/meminfo"
          let free = [ kb `div` 1000 | l <- memory, "MemAvailable:" `List.isPrefixOf` l, Just kb <- [readMaybe (filter Char.isDigit l)] ]
          return (max 1 (length (filter ("processor" `List.isPrefixOf`) cpus)), case free of { mb : _ -> Just mb; [] -> Nothing })


linesOf :: FilePath -> IO [String]
linesOf file =
  do  result <- E.try (IO.readFile file >>= \text -> E.evaluate (length text) >> return (lines text))
      return (either (\e -> let _ = e :: E.IOException in []) id result)


number :: String -> IO (Maybe Int)
number name =
  do  value <- Env.lookupEnv name
      return (value >>= readMaybe)
