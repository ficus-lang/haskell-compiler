{-# OPTIONS_GHC -Wall #-}
-- | REG-R1 (docs/notes/REGISTRY.md §2, §8): the tree hash of a package, the security boundary of git installs. It is the same on
-- every system because it is defined over the commit's git objects, never over a checkout:
--
-- * Files are the entries of `git ls-tree -r -z --full-tree COMMIT` of mode 100644 or 100755 (the mode itself is not hashed). A
--   submodule (mode 160000) is left out: not hashed, not written. A symbolic link (120000) or any other mode refuses the tree.
-- * Content is the blob's bytes as stored (`git cat-file`): no line end conversion, no `.gitattributes` (eol, export-subst,
--   export-ignore), no filters. A file with CRLF is hashed and written with its CR.
-- * A path is refused unless: printable ASCII (0x20 to 0x7E) without \ : * ? " < > |; every part not empty, not . or .., not
--   ending in a dot or a space, not .git (any case), not a Windows device name (CON, PRN, AUX, NUL, COM1-9, LPT1-9, CONIN$,
--   CONOUT$, with any extension, any case); no two paths, and no path and folder, equal apart from ASCII case; and not one of
--   the names the compiler writes at the package root (`compilerFiles`, any case). So the files on disk are the same everywhere.
-- * The hash is SHA-256 over one line per file, `PATH NUL SIZE NUL HEX LF` (SIZE in decimal, HEX the lowercase SHA-256 of the
--   content), in bytewise order of PATH, written `sha256:` and 64 lowercase hex digits.
--
-- `hashFolder` gives the same value for the extracted folder: every regular file below it, except `compilerFiles` at its root
-- (docs.json only when the tree had none). The caller refuses a folder with a symbolic link first (`hasLink`).
module Firmiana.TreeHash
  ( Entry(..)
  , checkPath
  , checkPaths
  , hash
  , hashLines
  , compilerFiles
  , hashFolder
  , hasLink
  , isLink
  , hashText
  )
  where


import qualified Control.Exception as E
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified Data.ByteString.Lazy as BL
import qualified Data.Char as Char
import qualified Data.Digest.Pure.SHA as SHA
import qualified Data.List as List
import qualified Data.Map as Map
import qualified System.Directory as Dir
import System.FilePath ((</>))


-- | a file of the tree: its path with `/` separators, and its bytes
data Entry =
  Entry
    { _path :: String
    , _bytes :: BS.ByteString
    }


-- | what the compiler writes into a package's folder (Details: docs.json, artifacts-firmiana.dat; Elm's artifacts.dat) and the
-- mark of a git package (Firmiana.GitPackages)
compilerFiles :: [String]
compilerFiles =
  [ "artifacts.dat", "artifacts-firmiana.dat", "docs.json", ".firmiana-tree" ]


-- | Nothing for a good path, else why it is refused
checkPath :: String -> Maybe String
checkPath path
  | null path = Just "the path is empty"
  | any badChar path = Just "it has a character that is not printable ASCII, or one of \\ : * ? \" < > |"
  | otherwise = firstJust (map checkPart (splitParts path))


-- | the first refused path of the list, with why (each path, then the clashes of case)
checkPaths :: [String] -> Maybe (String, String)
checkPaths paths =
  case [ (p, why) | p <- paths, Just why <- [checkPath p] ] of
    found : _ -> Just found
    [] ->
      case [ p | p <- paths, '/' `notElem` p, asciiLower p `elem` map asciiLower (filter (/= "docs.json") compilerFiles) ] of
        p : _ -> Just (p, "the compiler writes a file of this name in the package's folder")
        [] -> clashes paths


clashes :: [String] -> Maybe (String, String)
clashes paths =
  let
    folders = List.nub (concatMap prefixes paths)
    named = Map.fromListWith (++) [ (asciiLower p, [p]) | p <- paths ++ folders ]
  in
  case [ ps | ps <- Map.elems named, length ps > 1 ] of
    (p : q : _) : _ -> Just (p, "it differs only in upper and lower case from " ++ q ++ ", which Windows and macOS cannot keep apart")
    _ -> Nothing


-- | the folders above a path: "a/b/c" gives ["a", "a/b"]
prefixes :: String -> [String]
prefixes path =
  let parts = splitParts path
  in [ List.intercalate "/" (take n parts) | n <- [1 .. length parts - 1] ]


checkPart :: String -> Maybe String
checkPart part
  | null part = Just "it has an empty part (two slashes)"
  | part == "." || part == ".." = Just "it has a part . or .."
  | List.last part == '.' || List.last part == ' ' = Just "a part ends with a dot or a space, which Windows drops"
  | asciiLower part == ".git" = Just "it has a part .git"
  | isDevice part = Just "a part is a device name on Windows"
  | otherwise = Nothing


isDevice :: String -> Bool
isDevice part =
  let base = asciiUpper (takeWhile (/= '.') part)
  in base `elem` ([ "CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$" ] ++ [ d ++ [n] | d <- [ "COM", "LPT" ], n <- "123456789" ])


badChar :: Char -> Bool
badChar c =
  Char.ord c < 0x20 || Char.ord c > 0x7E || c `elem` "\\:*?\"<>|"


splitParts :: String -> [String]
splitParts path =
  case break (== '/') path of
    (part, []) -> [part]
    (part, _ : rest) -> part : splitParts rest


firstJust :: [Maybe a] -> Maybe a
firstJust ms =
  case [ m | Just m <- ms ] of
    m : _ -> Just m
    [] -> Nothing


asciiLower :: String -> String
asciiLower =
  map (\c -> if Char.isAsciiUpper c then Char.chr (Char.ord c + 32) else c)


asciiUpper :: String -> String
asciiUpper =
  map (\c -> if Char.isAsciiLower c then Char.chr (Char.ord c - 32) else c)



-- HASH


-- | `sha256:` and the hex digest of the lines of the entries (the paths must have passed checkPaths)
hash :: [Entry] -> String
hash entries =
  "sha256:" ++ hexSha (hashLines entries)


-- | the bytes that are hashed, for the tests: one line per file in bytewise order of the paths
hashLines :: [Entry] -> BS.ByteString
hashLines entries =
  BS.concat (map line (List.sortBy (\a b -> compare (_path a) (_path b)) entries))


line :: Entry -> BS.ByteString
line (Entry path bytes) =
  BS.concat [ BS8.pack path, BS8.pack "\0", BS8.pack (show (BS.length bytes)), BS8.pack "\0", BS8.pack (hexSha bytes), BS8.pack "\n" ]


hexSha :: BS.ByteString -> String
hexSha bytes =
  SHA.showDigest (SHA.sha256 (BL.fromStrict bytes))



-- THE FOLDER


-- | is there a symbolic link at this path or anywhere below it? By lstat: a link is never followed, so none can loop.
hasLink :: FilePath -> IO Bool
hasLink path =
  do  link <- isLink path
      if link then return True else
        do  folder <- Dir.doesDirectoryExist path
            if not folder then return False else
              do  names <- Dir.listDirectory path
                  found <- mapM (\name -> hasLink (path </> name)) names
                  return (or found)


-- | False also when nothing is there
isLink :: FilePath -> IO Bool
isLink path =
  E.catch (Dir.pathIsSymbolicLink path) (\e -> const (return False) (e :: E.IOException))


-- | SHA-256 of an ASCII text, in hex (the folder of a mirror, by its URL)
hashText :: String -> String
hashText text =
  hexSha (BS8.pack text)


-- | the hash of an extracted package; `hadDocs`: the tree itself has a docs.json at its root
hashFolder :: FilePath -> Bool -> IO String
hashFolder dir hadDocs =
  do  files <- listFiles dir ""
      let keep path = path `notElem` compilerFiles || (hadDocs && path == "docs.json")
      entries <- mapM (\path -> Entry path <$> BS.readFile (dir </> path)) (filter keep files)
      return (hash entries)


-- | the regular files below a folder, as paths with `/` separators relative to it
listFiles :: FilePath -> String -> IO [String]
listFiles dir relative =
  do  names <- Dir.listDirectory (if null relative then dir else dir </> relative)
      fmap concat $ mapM (one . (\name -> if null relative then name else relative ++ "/" ++ name)) (List.sort names)
  where
    one path =
      do  isDir <- Dir.doesDirectoryExist (dir </> path)
          if isDir then listFiles dir path else return [path]
