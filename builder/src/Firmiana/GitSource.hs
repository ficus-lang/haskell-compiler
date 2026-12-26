{-# OPTIONS_GHC -Wall #-}
-- | REG-R1 (docs/notes/REGISTRY.md §2): a package from git. Every git process has its three streams on files (as PublishGit: a pipe
-- that nobody reads fills at about 64 KB and both processes wait for ever): stdin a file or the null device, stdout and stderr
-- temporary files that are read when git has ended. The files of a commit come from `git ls-tree` and `git cat-file --batch`, not
-- from `git archive`, which applies the repository's .gitattributes (line ends, export-subst with dates, export-ignore).
module Firmiana.GitSource
  ( Git
  , findGit
  , Tag(..)
  , remoteTags
  , versionTags
  , findTag
  , ensureMirror
  , fetchTag
  , hasCommit
  , readTree
  , TreeProblem(..)
  , Failure(..)
  )
  where


import qualified Control.Exception as E
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified Data.Char as Char
import qualified Data.List as List
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.FilePath as FP
import qualified System.Info as Info
import qualified System.IO as IO
import qualified System.Process as Process

import qualified Elm.Version as V
import qualified Firmiana.TreeHash as TreeHash


newtype Git = Git FilePath


-- | a failed git command: its arguments and what it wrote to stderr
data Failure =
  Failure [String] String


-- | git on PATH (on Windows git.exe: Kernel.IO's findExecutable is t5_win_which there). It never asks for a password: a missing or
-- private repository fails instead of waiting at a terminal, or at a window of Git Credential Manager (with `run`'s -c).
findGit :: IO (Maybe Git)
findGit =
  do  found <- Dir.findExecutable "git"
      Env.setEnv "GIT_TERMINAL_PROMPT" "0"
      Env.setEnv "GCM_INTERACTIVE" "never"
      return (fmap Git found)


-- | run git: (exit code, stdout, stderr); `input` is written to a file that becomes git's stdin
run :: Git -> FilePath -> [String] -> Maybe BS.ByteString -> IO (Exit.ExitCode, BS.ByteString, BS.ByteString)
run (Git git) scratch args input =
  do  Dir.createDirectoryIfMissing True scratch
      (outPath, out) <- IO.openBinaryTempFile scratch "git-out"
      (errPath, err) <- IO.openBinaryTempFile scratch "git-err"
      inPath <-
        case input of
          Nothing -> return Nothing
          Just bytes ->
            do  (path, h) <- IO.openBinaryTempFile scratch "git-in"
                IO.hClose h
                BS.writeFile path bytes
                return (Just path)
      inHandle <- IO.openFile (maybe nullDevice id inPath) IO.ReadMode
      let process =
            (Process.proc git ("-c" : "credential.interactive=never" : args))
              { Process.std_in = Process.UseHandle inHandle
              , Process.std_out = Process.UseHandle out
              , Process.std_err = Process.UseHandle err
              }
      code <- Process.withCreateProcess process $ \_ _ _ handle -> Process.waitForProcess handle
      outBytes <- BS.readFile outPath
      errBytes <- BS.readFile errPath
      mapM_ remove (outPath : errPath : maybe [] (: []) inPath)
      return (code, outBytes, errBytes)


nullDevice :: FilePath
nullDevice =
  if Info.os == "mingw32" then "NUL" else "/dev/null"


remove :: FilePath -> IO ()
remove path =
  E.catch (Dir.removeFile path) (\e -> const (return ()) (e :: E.IOException))


-- | run git, stdout when it ends with 0
runOk :: Git -> FilePath -> [String] -> Maybe BS.ByteString -> IO (Either Failure BS.ByteString)
runOk git scratch args input =
  do  (code, out, err) <- run git scratch args input
      case code of
        Exit.ExitSuccess -> return (Right out)
        Exit.ExitFailure _ -> return (Left (Failure args (BS8.unpack err)))



-- TAGS


-- | a tag of a repository: its name and the commit it names (the peeled commit of an annotated tag)
data Tag =
  Tag
    { _name :: String
    , _commit :: String
    }


-- | the tags of a repository (a URL, or the path of the mirror when offline)
remoteTags :: Git -> FilePath -> String -> IO (Either Failure [Tag])
remoteTags git scratch url =
  fmap (fmap parseTags) (runOk git scratch [ "ls-remote", "--tags", "--end-of-options", url ] Nothing)


parseTags :: BS.ByteString -> [Tag]
parseTags out =
  let
    refs = [ (name, commit) | l <- lines (BS8.unpack out), [commit, ref] <- [words l], Just name <- [List.stripPrefix "refs/tags/" ref] ]
    peeled = [ (n, c) | (name, c) <- refs, Just n <- [stripSuffix "^{}" name] ]
    plain = [ (n, c) | (n, c) <- refs, not (List.isSuffixOf "^{}" n) ]
  in
  [ Tag n (maybe c id (lookup n peeled)) | (n, c) <- plain ]


stripSuffix :: String -> String -> Maybe String
stripSuffix suffix text =
  fmap reverse (List.stripPrefix (reverse suffix) (reverse text))


-- | the versions that the tags name (X.Y.Z, or vX.Y.Z), newest first
versionTags :: [Tag] -> [V.Version]
versionTags tags =
  List.reverse (List.sort (List.nub [ v | Tag name _ <- tags, Just v <- [tagVersion name] ]))


tagVersion :: String -> Maybe V.Version
tagVersion name =
  case name of
    'v' : rest -> exact rest
    _ -> exact name
  where
    exact text = case V.fromChars text of
      Just v -> if V.toChars v == text then Just v else Nothing
      Nothing -> Nothing


-- | the tag of a version: X.Y.Z, else vX.Y.Z
findTag :: [Tag] -> V.Version -> Maybe Tag
findTag tags vsn =
  case [ t | t <- tags, _name t == V.toChars vsn ] ++ [ t | t <- tags, _name t == 'v' : V.toChars vsn ] of
    t : _ -> Just t
    [] -> Nothing



-- THE MIRROR


-- | a bare repository at this path (made when missing)
ensureMirror :: Git -> FilePath -> FilePath -> IO (Either Failure ())
ensureMirror git scratch mirror =
  do  there <- Dir.doesFileExist (mirror FP.</> "HEAD")
      if there then return (Right ()) else
        do  Dir.createDirectoryIfMissing True mirror
            fmap (fmap (const ())) (runOk git scratch [ "init", "--bare", "--quiet", mirror ] Nothing)


-- | fetch one tag into the mirror (replacing the mirror's tag of that name)
fetchTag :: Git -> FilePath -> FilePath -> String -> String -> IO (Either Failure ())
fetchTag git scratch mirror url tag =
  fmap (fmap (const ()))
    (runOk git scratch [ "--git-dir", mirror, "fetch", "--quiet", "--force", "--no-write-fetch-head", "--end-of-options", url, "+refs/tags/" ++ tag ++ ":refs/tags/" ++ tag ] Nothing)


-- | is this commit in the mirror?
hasCommit :: Git -> FilePath -> FilePath -> String -> IO Bool
hasCommit git scratch mirror commit =
  do  there <- Dir.doesFileExist (mirror FP.</> "HEAD")
      if not there then return False else
        do  result <- runOk git scratch [ "--git-dir", mirror, "cat-file", "-e", commit ++ "^{commit}" ] Nothing
            return (either (const False) (const True) result)



-- THE FILES OF A COMMIT


data TreeProblem
  = TreeGit Failure
  | TreeSymlink String
  | TreeMode String String
  | TreePath String String
  | TreeCorrupt


-- | the files of a commit of the mirror (TreeHash: modes, submodules, paths)
readTree :: Git -> FilePath -> FilePath -> String -> IO (Either TreeProblem [TreeHash.Entry])
readTree git scratch mirror commit =
  do  listing <- runOk git scratch [ "--git-dir", mirror, "ls-tree", "-r", "-z", "--full-tree", "--end-of-options", commit ] Nothing
      case listing of
        Left failure -> return (Left (TreeGit failure))
        Right out ->
          case classify (records out) of
            Left problem -> return (Left problem)
            Right files ->
              case TreeHash.checkPaths (map snd files) of
                Just (path, why) -> return (Left (TreePath path why))
                Nothing ->
                  do  blobs <- runOk git scratch [ "--git-dir", mirror, "cat-file", "--batch" ] (Just (BS8.pack (concatMap ((++ "\n") . fst) files)))
                      case blobs of
                        Left failure -> return (Left (TreeGit failure))
                        Right bytes ->
                          case contents bytes of
                            Just bodies ->
                              return $ if length bodies == length files
                                then Right (zipWith (\(_, path) body -> TreeHash.Entry path body) files bodies)
                                else Left TreeCorrupt
                            Nothing ->
                              return (Left TreeCorrupt)


-- | the NUL ended records of ls-tree -z
records :: BS.ByteString -> [BS.ByteString]
records bytes
  | BS.null bytes = []
  | otherwise =
      let (record, rest) = BS8.break (== '\0') bytes
      in record : records (BS.drop 1 rest)


-- | (blob id, path) of each file; a submodule is left out
classify :: [BS.ByteString] -> Either TreeProblem [(String, String)]
classify recs =
  case recs of
    [] -> Right []
    record : more ->
      let
        (info, pathTab) = BS8.break (== '\t') record
        path = BS8.unpack (BS.drop 1 pathTab)
      in
      case words (BS8.unpack info) of
        [ mode, kind, blob ] ->
          if kind == "blob" && (mode == "100644" || mode == "100755") then fmap ((blob, path) :) (classify more)
          else if mode == "120000" then Left (TreeSymlink path)
          else if mode == "160000" && kind == "commit" then classify more
          else Left (TreeMode path mode)
        mode : _ -> Left (TreeMode path mode)
        [] -> Left TreeCorrupt


-- | the bodies of `cat-file --batch`: "ID blob SIZE\n" BODY "\n" for each
contents :: BS.ByteString -> Maybe [BS.ByteString]
contents bytes
  | BS.null bytes = Just []
  | otherwise =
      let (header, rest) = BS8.break (== '\n') bytes
      in
      case words (BS8.unpack header) of
        [ _, kind, size ] ->
          let n = foldl (\acc d -> acc * 10 + Char.digitToInt d) 0 size
              body = BS.take n (BS.drop 1 rest)
          in
          if kind == "blob" && all Char.isDigit size && not (null size) && BS.length body == n
            then fmap (body :) (contents (BS.drop (n + 2) rest))
            else Nothing
        _ ->
          Nothing
