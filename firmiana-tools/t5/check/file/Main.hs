-- The program for Kernel.IO and File (T5-K2): what the compiler asks the system for, where it works and where it fails. It is
-- translated completely and runs with the real kernel in the same fresh directory as the Haskell program (files.py makes it).
module Main (main) where

import Control.Exception (IOException, try)
import Control.Monad (forM_)
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.List as List
import qualified Firmiana.JsonMode as JsonMode
import qualified System.Directory as Dir
import qualified System.Environment as Env
import System.Exit (ExitCode(..))
import qualified System.FileLock as Lock
import qualified System.IO as IO
import System.IO.Error (ioeGetFileName, isDoesNotExistError, isPermissionError)
import qualified System.Info as Info
import qualified System.Process as Proc

import qualified File


main :: IO ()
main =
  do  args <- Env.getArgs
      case args of
        ["read"] -> forM_ places reading
        ["write"] -> forM_ targets writing
        ["full"] -> full
        ["directories"] -> directories
        ["paths"] -> paths
        ["program"] -> program
        ["processes"] -> processes
        ["module"] -> file
        ["copy", from, to] -> BS.readFile from >>= BS.writeFile to
        ["copyText", from, to] -> readFile from >>= writeFile to
        ["size", path] -> BS.readFile path >>= \bytes -> print' (BS.length bytes, BS.foldr (\b n -> (n * 31 + fromIntegral b) `mod` 1000003) (7 :: Int) (BS.take 100000 bytes))
        ["lock", path, name, count] -> forM_ [1 .. length count] (\_ -> locked path name)
        ["gone"] -> gone
        ["uncaught", path] -> readFile path >>= putStr
        ["line"] -> getLine >>= putStrLn >> getLine >>= putStrLn
        ["streams"] -> streams
        _ -> putStrLn ("usage " ++ show args)
  where
    print' (n, h) = putStrLn (show (n :: Int) ++ " " ++ show (h :: Int))


-- the result, or everything that the compiler looks at in a failure
attempt :: String -> (a -> String) -> IO a -> IO ()
attempt name say action =
  do  result <- try action
      putStrLn $ name ++ ": " ++
        case result of
          Right value -> say value
          Left e ->
            "FAILED " ++ show (e :: IOException) ++ " | " ++ show (ioeGetFileName e)
            ++ (if isDoesNotExistError e then " missing" else "") ++ (if isPermissionError e then " permission" else "")


done :: () -> String
done () = "done"


bytes :: BS.ByteString -> String
bytes b = show (BS.length b) ++ " bytes"


status :: ExitCode -> String
status c =
  case c of
    ExitSuccess -> "success "
    ExitFailure n -> "failure " ++ show n ++ " "


captured :: (ExitCode, String, String) -> String
captured (c, out, err) = status c ++ show (out, err)


places :: [FilePath]
places =
  [ "hi.txt", "empty", "bad.txt", "cut.txt", "surrogate.txt", "missing", "missing/x", "dir", "secret", "closed", "closed/x", "hi.txt/x"
  , "locked/y", "locked/x", "", ".", "dir/", "naïve λ.txt", "日本語/ファイル.txt", "日本語", "link", "dangling", "link-dir", "a\0b", List.replicate 300 'a' ]


reading :: FilePath -> IO ()
reading path =
  do  putStrLn ("--- " ++ path)
      attempt "BS.readFile" bytes (BS.readFile path)
      attempt "elem" show (return (map (\x -> (BS.drop 3 x `elem` [BS.take 1 (BS.drop 1 x)], BS.drop 2 x `notElem` [x, BS.drop 2 (BS.concat [x, x]), BS.take 2 (BS.drop 2 x)])) [BS.pack [1, 2, 3, 2]]))     -- pieces of one text at different places
      attempt "readFile" show (readFile path >>= \s -> length s `seq` return s)
      attempt "File.readUtf8" bytes (File.readUtf8 path)
      attempt "doesFileExist" show (Dir.doesFileExist path)
      attempt "doesDirectoryExist" show (Dir.doesDirectoryExist path)
      attempt "File.exists" show (File.exists path)
      attempt "File.getTime" (\time -> if time == File.zeroTime then "zero" else "a time") (File.getTime path)
      attempt "listDirectory" (show . List.sort) (Dir.listDirectory path)
      attempt "getDirectoryContents" (show . List.sort) (Dir.getDirectoryContents path)
      attempt "getPermissions" (\p -> show (Dir.writable p, Dir.executable p)) (Dir.getPermissions path)
      attempt "canonicalizePath" show (Dir.canonicalizePath path)
      attempt "makeAbsolute" show (Dir.makeAbsolute path)
      attempt "withCurrentDirectory" show (Dir.withCurrentDirectory path Dir.getCurrentDirectory)


targets :: [FilePath]
targets =
  [ "new.txt", "hi.txt", "dir", "missing/x", "secret", "closed/x", "hi.txt/x", "locked/y", "", "neü/λ.txt", "a\0b", List.replicate 300 'a' ]


writing :: FilePath -> IO ()
writing path =
  do  putStrLn ("--- " ++ path)
      attempt "BS.writeFile" done (BS.writeFile path (BS.pack [0, 255, 10, 13, 128]))
      attempt "read" bytes (BS.readFile path)
      attempt "B.writeFile" done (B.writeFile path (B.string7 "one " <> B.stringUtf8 "zwölf"))
      attempt "read" show (readFile path >>= \s -> length s `seq` return s)
      attempt "writeFile" done (writeFile path "λ\r\n\0end")
      attempt "appendFile" done (appendFile path "\128512\n")
      attempt "read" show (readFile path >>= \s -> length s `seq` return s)
      attempt "File.writeUtf8" done (File.withWriter (\w -> File.writeUtf8 w path (BS.pack [65, 66])))
      attempt "withFileLock" done (Lock.withFileLock path Lock.Exclusive (\_ -> return ()))
      attempt "openFile" done (IO.openFile path IO.WriteMode >>= \h -> IO.hPutStr h "x" >> IO.hPutStrLn h "λ" >> B.hPutBuilder h (B.string7 "abc") >> IO.hClose h)
      attempt "append" done (IO.openFile path IO.AppendMode >>= \h -> IO.hPutStr h "more" >> IO.hClose h)
      attempt "read" show (readFile path >>= \s -> length s `seq` return s)
      attempt "createDirectory" done (Dir.createDirectoryIfMissing False path)
      attempt "createDirectories" done (Dir.createDirectoryIfMissing True (path ++ "/p/q"))
      attempt "removeFile" done (Dir.removeFile path)
      attempt "File.writeBuilder" done (File.withWriter (\w -> File.writeBuilder w path (B.string7 "abc")))
      attempt "File.remove" done (File.remove path)
      attempt "File.removeDir" done (File.removeDir path)
      attempt "exists" show (Dir.doesFileExist path)


-- every write to /dev/full fails with "no space left on device"
full :: IO ()
full =
  forM_ [0, 1, 8191, 8192, 100000] $ \n ->
    do  putStrLn ("--- " ++ show n)
        let content = BS.replicate n 65
        attempt "BS.writeFile" done (BS.writeFile "/dev/full" content)
        attempt "B.writeFile" done (B.writeFile "/dev/full" (mconcat (List.replicate n (B.char7 'a'))))
        attempt "writeFile" done (writeFile "/dev/full" (List.replicate n 'λ'))
        attempt "appendFile" done (appendFile "/dev/full" (List.replicate n 'λ'))
        attempt "File.writeUtf8" done (File.withWriter (\w -> File.writeUtf8 w "/dev/full" content))
        attempt "File.writeBuilder_" done (File.withWriter (\w -> File.writeBuilder_ w "/dev/full" (mconcat (List.replicate n (B.char7 'a')))))


directories :: IO ()
directories =
  do  forM_ ["deep", "deep/a/b/../c/./d/", "./deep/e", "deep//f", "hi.txt/g", "locked/h/i", "deep/a", "/", ".", "λ/μ", "dangling", "loop", "dangling/p"] $ \path ->
        attempt ("create " ++ path) done (Dir.createDirectoryIfMissing True path)
      forM_ ["deep", "other/x", "other", "dangling", "loop", "hi.txt"] $ \path ->
        attempt ("create one " ++ path) done (Dir.createDirectoryIfMissing False path)
      forM_ ["deep", "deep/a", "deep/a/c", "λ"] $ \path -> attempt ("list " ++ path) (show . List.sort) (Dir.listDirectory path)
      writeFile "deep/a/file" "x"
      writeFile "m1" "1"
      writeFile "m2" "2"
      forM_ [("m1", "m2"), ("m2", "deep/m2"), ("deep/m2", "dir"), ("dir", "dir2"), ("none", "x"), ("hi.txt", "none/x"), ("locked/x", "x"), ("hi.txt", "locked/z"), ("hi.txt", "hi.txt"), ("link", "link2"), ("a\0b", "c"), ("", "c")] $ \(from, to) ->
        attempt ("rename " ++ from ++ " " ++ to) done (Dir.renameFile from to)
      forM_ ["none", "dir", "locked/x", "closed/x", "link2", "", "dangling"] $ \path ->
        attempt ("remove " ++ path) done (Dir.removeFile path)
      forM_ ["deep", "hi.txt", "none", "closed", "locked", "link-dir", "", "λ"] $ \path ->
        attempt ("remove all " ++ path) done (Dir.removeDirectoryRecursive path)
      attempt "left" (show . List.sort) (Dir.listDirectory ".")


paths :: IO ()
paths =
  forM_ ["dir/../dir/./", "missing/../dir", "/", "..", "dir//sub/..", "link-dir/sub", "link-dir/..", "link-dir/none/x", "dangling", "dangling/x", "loop", "loop/x", "chain", "chain/y", "hi.txt/..", "hi.txt/../zz/.", "./", "/a/./b//", "~", "dir/sub/../../link"] $ \path ->
    do  attempt ("canonicalizePath " ++ path) id (Dir.canonicalizePath path)
        attempt ("makeAbsolute " ++ path) id (Dir.makeAbsolute path)


program :: IO ()
program =
  do  putStrLn Info.os
      forM_ ["T5_SET", "T5_EMPTY", "T5_UNSET", "T5_TEXT", "", "A=B"] $ \name -> attempt ("lookupEnv " ++ name) show (Env.lookupEnv name)
      forM_ [("T5_NEW", "λ x"), ("T5_SET", "changed"), ("T5_SET", ""), ("", "x"), ("A=B", "x")] $ \(name, value) ->
        do  attempt ("setEnv " ++ name) done (Env.setEnv name value)
            attempt "then" show (Env.lookupEnv name)
      Env.setEnv "T5_CHILD" "given"
      attempt "child" captured (Proc.readProcessWithExitCode "sh" ["-c", "echo $T5_CHILD"] "")
      forM_ ["sh", "no-such-program", "", "/bin/sh", "/bin", "./tool", "tool", "dir", "hi.txt"] $ \name ->
        attempt ("findExecutable " ++ name) show (Dir.findExecutable name)
      here <- Dir.getCurrentDirectory
      Env.setEnv "PATH" (":" ++ here ++ "/missing:" ++ here ++ "/bin::/usr/bin")
      forM_ ["tool", "bintool", "plain"] $ \name -> attempt ("findExecutable " ++ name) show (Dir.findExecutable name)
      attempt "data" id (Dir.getAppUserDataDirectory "elm")
      Env.setEnv "HOME" "/some/where"
      attempt "data" id (Dir.getAppUserDataDirectory "elm")
      attempt "temporary" id Dir.getTemporaryDirectory
      exe <- Env.getExecutablePath
      attempt "executable" show (Dir.doesFileExist exe)
      mapM_ (\h -> attempt "terminal" show (IO.hIsTerminalDevice h)) [IO.stdout, IO.stderr]


processes :: IO ()
processes =
  do  forM_ [("sh", ["-c", "exit 3"]), ("true", []), ("sh", ["-c", "kill -9 $$"]), ("sh", ["-c", "kill -15 $$"]), ("no-such-program", []), ("./hi.txt", []), ("./none", []), ("./dir", []), ("", []), ("./tool", ["a b", "", "λ", "$X", "\"q\" 'r'", "\n"])] $ \(name, args) ->
        do  IO.hFlush IO.stdout
            attempt ("run " ++ name) status (Proc.withCreateProcess (Proc.proc name args) (\_ _ _ p -> Proc.waitForProcess p))
      attempt "twice" (\(x, y) -> status x ++ status y) (Proc.withCreateProcess (Proc.proc "sh" ["-c", "exit 4"]) (\_ _ _ p -> (,) <$> Proc.waitForProcess p <*> Proc.waitForProcess p))
      -- it is stopped when nobody waits for it
      attempt "stopped" show (Proc.withCreateProcess (Proc.proc "sleep" ["1000"]) (\_ _ _ _ -> return 'x'))
      attempt "elsewhere" status (Proc.withCreateProcess ((Proc.proc "sh" ["-c", "echo here > made"]) { Proc.cwd = Just "dir" }) (\_ _ _ p -> Proc.waitForProcess p))
      attempt "made" show (readFile "dir/made" >>= \s -> length s `seq` return s)
      attempt "no directory" status (Proc.withCreateProcess ((Proc.proc "true" []) { Proc.cwd = Just "none" }) (\_ _ _ p -> Proc.waitForProcess p))
      out <- IO.openFile "log" IO.WriteMode
      IO.hPutStr out "first "
      IO.hFlush out
      attempt "to a file" status (Proc.withCreateProcess (Proc.proc "sh" ["-c", "cat; echo out; echo err >&2"]) { Proc.std_in = Proc.NoStream, Proc.std_out = Proc.UseHandle out, Proc.std_err = Proc.UseHandle out } (\_ _ _ p -> Proc.waitForProcess p))
      attempt "log" (show . take 10) (readFile "log" >>= \s -> length s `seq` return s)
      forM_ ["", "λ in\nput", List.replicate 300000 'x'] $ \input ->
        do  attempt "cat" (\(c, o, e) -> status c ++ show (length o, take 20 o, e)) (Proc.readProcessWithExitCode "cat" [] input)
            attempt "both" (\(c, o, e) -> status c ++ show (length o, length e)) (Proc.readProcessWithExitCode "sh" ["-c", "tee /dev/stderr; exit 7"] input)
            attempt "unread" captured (Proc.readProcessWithExitCode "true" [] input)
      attempt "much" (\(c, o, e) -> status c ++ show (length o, length e)) (Proc.readProcessWithExitCode "sh" ["-c", "head -c 3000000 /dev/zero >&2; head -c 2000000 /dev/zero"] "")
      attempt "missing" captured (Proc.readProcessWithExitCode "no-such-program" ["a"] "")


file :: IO ()
file =
  do  attempt "withWriter" show (File.withWriter (\w -> File.writeBytes w "made/by/writer" File.ePath "naïve/λ" >> File.writeBytes_ w "made/back/ground" File.eTime File.zeroTime >> return 'x'))
      attempt "readBytes" show (File.readBytes File.dPath "made/by/writer")
      attempt "readBytes" (show . fmap (== File.zeroTime)) (File.readBytes File.dTime "made/back/ground")
      time <- File.getTime "dated"
      attempt "time" done (File.withWriter (\w -> File.writeBytes w "time" File.eTime time))
      attempt "same" (show . fmap (== time)) (File.readBytes File.dTime "time")
      attempt "order" show (return (File.zeroTime < time, time < File.zeroTime, compare time time))
      -- a file that is not what it should be: the report on stderr, and Nothing
      attempt "short" (show . fmap (== time)) (File.readBytes File.dTime "made/by/writer")
      attempt "long" show (File.readBytes File.dPath "made/back/ground")
      attempt "none" show (File.readBytes File.dPath "none")
      attempt "directory" show (File.readBytes File.dPath "made")
      attempt "secret" show (File.readBytes File.dPath "secret")
      before <- JsonMode.enabled
      JsonMode.enable
      after <- JsonMode.enabled
      putStrLn (show (before, after))
      attempt "quiet" show (File.readBytes File.dPath "made/back/ground")
      -- a write in the background that fails is raised at the end, the first one first
      attempt "background" show $ File.withWriter $ \w ->
        do  File.writeBuilder_ w "locked/b1" (B.string7 "1")
            File.writeBuilder_ w "fine" (B.string7 "2")
            File.writeBuilder_ w "hi.txt/b3" (B.string7 "3")
            putStrLn "after the writes"
            return 'x'
      attempt "fine" show (readFile "fine")
      attempt "inner" show $ File.withWriter $ \w ->
        do  File.writeBuilder_ w "locked/outer" (B.string7 "1")
            attempt "nested" done (File.withWriter (\v -> File.writeBuilder_ v "hi.txt/nested" (B.string7 "1")))
            attempt "nested well" done (File.withWriter (\v -> File.writeBuilder_ v "fine" (B.string7 "1")))
            return 'x'
      attempt "after" done (File.withWriter (\_ -> return ()))
      attempt "failed inside" show (File.withWriter (\w -> File.writeBuilder_ w "locked/c" (B.string7 "1") >> readFile "none"))
      attempt "modules" show (File.existingModuleFiles "dir/Both")
      attempt "modules" show (File.existingModuleFiles "dir/One")
      attempt "modules" show (File.existingModuleFiles "dir/None")
      putStrLn (show (File.sourceExtensions, map File.isSourceExtension [".elm", "elm", ".fmn", ""]))
      attempt "remove" done (File.remove "fine" >> File.remove "fine" >> File.remove "dir")
      attempt "removeDir" done (File.removeDir "made" >> File.removeDir "made" >> File.removeDir "hi.txt")
      attempt "temp" (\(path, _) -> show (take 7 path, List.isSuffixOf ".tmp" path)) temp
      attempt "temp" (\(path, _) -> show (take 4 path)) (IO.openTempFile "." "ab")
      attempt "temp" (\_ -> "made") (IO.openTempFile "none" "ab")
      attempt "temp" (\_ -> "made") (IO.openBinaryTempFile "locked" "ab.tmp")
  where
    temp =
      do  (path, h) <- IO.openBinaryTempFile "dir" "a.b.tmp"
          B.hPutBuilder h (B.string7 "content")
          IO.hClose h
          readFile path >>= putStrLn
          Dir.renameFile path "dir/kept"
          return (path, h)


-- N processes do this at the same time: no "in" may follow an "in" in the log
locked :: FilePath -> String -> IO ()
locked path name =
  Lock.withFileLock path Lock.Exclusive $ \_ ->
    do  appendFile (path ++ ".log") ("in " ++ name ++ "\n")
        _ <- Proc.withCreateProcess (Proc.proc "sleep" ["0.02"]) (\_ _ _ p -> Proc.waitForProcess p)
        appendFile (path ++ ".log") ("out " ++ name ++ "\n")


-- in a directory that has been removed
gone :: IO ()
gone =
  Dir.withCurrentDirectory "dir" $
    do  Dir.createDirectoryIfMissing True "gone"
        here <- Dir.getCurrentDirectory
        _ <- Dir.withCurrentDirectory "gone" $
          do  Dir.removeDirectoryRecursive (here ++ "/gone")
              attempt "current" id Dir.getCurrentDirectory
              attempt "absolute" id (Dir.makeAbsolute "x")
              attempt "canonical" id (Dir.canonicalizePath "x")
              attempt "with" id (Dir.withCurrentDirectory "/" Dir.getCurrentDirectory)
        putStrLn "back"


streams :: IO ()
streams =
  do  putStr "a"
      IO.hPutStr IO.stdout "b"
      B.hPutBuilder IO.stdout (B.stringUtf8 "λ\n" <> B.word8 255)
      IO.hPutStrLn IO.stdout ""
      IO.hPutStr IO.stderr "one "
      B.hPutBuilder IO.stderr (B.stringUtf8 "λ")
      IO.hPutStrLn IO.stderr " two"
      IO.hFlush IO.stdout
      putStr "no newline"
