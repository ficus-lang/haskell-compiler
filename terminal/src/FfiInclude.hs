module FfiInclude
  ( kitFlags
  , missingNote
  )
  where

-- FFI-inc: where a shim of the "c-ffi" settings finds fic_ffi.h without a copy of it. A released ficus has the header in
-- <bin>/../share/ficus/include (scripts/dist.sh). That folder, when it exists, is the last -I of every shim compile, after
-- "include-dirs", pkg-config's flags and "cflags", so a copy beside the shim or in one of those folders wins.

import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified System.Directory as Dir
import qualified System.FilePath as FP

import qualified GuiApp


header :: FilePath
header =
  "fic_ffi.h"


-- | <bin>/../share/ficus/include
kitDir :: IO FilePath
kitDir =
  do  share <- GuiApp.shareDir
      return (share FP.</> "include")


-- | the flags that go after every other flag of a shim compile: none when the folder does not exist
kitFlags :: IO [String]
kitFlags =
  do  dir <- kitDir
      there <- Dir.doesDirectoryExist dir
      return (if there then [ "-I" ++ dir ] else [])


-- | what to add to the report of a shim that did not compile: where ficus looked for the header, when one of the failed
-- sources names it and none of the folders has it; else nothing. The arguments: the failed sources, "include-dirs", and the
-- flags of pkg-config and "cflags". (The C compiler's own message goes to the terminal, so it cannot be read here.)
missingNote :: [FilePath] -> [FilePath] -> [String] -> IO String
missingNote sources includeDirs flags =
  do  naming <- traverse namesHeader sources
      kit <- kitDir
      kitThere <- Dir.doesDirectoryExist kit
      let places =
            unrepeated []
              ( map (\s -> (FP.takeDirectory s, "the folder of a C source")) sources
                ++ map (\d -> (d, "\"include-dirs\"")) includeDirs
                ++ map (\d -> (d, "-I of \"cflags\" or pkg-config")) (flagDirs flags)
                ++ [ (kit, if kitThere then "of this ficus" else "of this ficus; there is no such folder") ]
              )
      found <- traverse (\(d, _) -> Dir.doesFileExist (d FP.</> header)) places
      return $
        if or naming && not (or found) then
          "\n\n"
          ++ "A C source of the \"c-ffi\" settings names " ++ header ++ ", and that header is in none of the folders where I\n"
          ++ "looked:\n"
          ++ "\n"
          ++ concatMap (\(d, why) -> "    " ++ d ++ "   (" ++ why ++ ")\n") places
          ++ "\n"
          ++ "A released ficus has it in share/ficus/include, beside the folder that holds the ficus program. With a ficus\n"
          ++ "that has no share/ficus/include, copy runtime/" ++ header ++ " of its source next to your C source."
        else
          ""


namesHeader :: FilePath -> IO Bool
namesHeader path =
  do  bytes <- BS.readFile path
      return (BS.isInfixOf (BS8.pack header) bytes)


-- | the folders of the -I flags
flagDirs :: [String] -> [FilePath]
flagDirs flags =
  case flags of
    [] -> []
    "-I" : dir : rest -> dir : flagDirs rest
    ('-' : 'I' : dir) : rest -> dir : flagDirs rest
    _ : rest -> flagDirs rest


-- | the first entry of each folder
unrepeated :: [FilePath] -> [(FilePath, String)] -> [(FilePath, String)]
unrepeated seen places =
  case places of
    [] -> []
    (d, why) : rest ->
      if d `elem` seen then
        unrepeated seen rest
      else
        (d, why) : unrepeated (d : seen) rest
