{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module NativeChoice
  ( compiler
  , note
  )
  where


-- CS-2: the C compiler of a divided production program (NativeSplit). clang takes half the time of gcc for the many files of a large program, and
-- the result is as fast; clang 17 and 23 were measured (docs/notes/CS-2.md). A program of one file has the compiler that it always had.


import qualified Data.Char as Char
import qualified Data.List as List
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.FilePath as FP

import qualified Control.Exception as E
import qualified System.Process as Proc

import qualified Native


oldest :: Int
oldest =
  17


-- | the C compiler as the value of --cc, and its name for the note: --cc itself; $CC (Nothing: Native.resolve reads it); else the newest
-- `clang` on the PATH, from version 17; else gcc; else Nothing (cc)
compiler :: Maybe String -> IO (Maybe String, String)
compiler flag =
  do  (prog, more, from) <- Native.resolve flag
      if from /= "the default" then return (flag, unwords (prog : more)) else
        do  path <- Env.lookupEnv "PATH"
            clangs <- mapM versionOf [ dir FP.</> "clang" | dir <- List.nub (directories (maybe "" id path)), not (null dir) ]
            case List.foldl' newer (0, "") clangs of
              (version, file) | version >= oldest -> return (Just file, "clang " ++ show version ++ " (" ++ file ++ ")")
              _ ->
                do  gcc <- Native.findProg "gcc"
                    return $
                      case gcc of
                        Just _ -> (Just "gcc", "gcc")
                        Nothing -> (flag, prog)
  where
    newer (v1, f1) (v2, f2) = if v2 > v1 then (v2, f2) else (v1, f1)


directories :: String -> [String]
directories path =
  case break (== ':') path of
    (dir, _ : rest) -> dir : directories rest
    (dir, []) -> [dir]


-- | the major version of this clang and its file; 0: it is not there, or does not say
versionOf :: FilePath -> IO (Int, FilePath)
versionOf file =
  if any Char.isSpace file then return (0, file) else     -- the value of --cc is split into words
  do  there <- Dir.doesFileExist file
      if not there then return (0, file) else
        do  said <- E.try (Proc.readProcessWithExitCode file ["--version"] "")
            return $
              case said of
                Right (Exit.ExitSuccess, out, _) | _ : number : _ <- dropWhile (/= "version") (words out) -> (major number, file)
                Right _ -> (0, file)
                Left e -> let _ = e :: E.IOException in (0, file)
  where
    major number = List.foldl' (\n c -> n * 10 + Char.ord c - 48) 0 (takeWhile Char.isDigit number)


note :: Int -> String -> String
note count name =
  "The C is " ++ show count ++ " files, compiled by " ++ name ++ "."
