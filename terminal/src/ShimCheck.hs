module ShimCheck
  ( Checks
  , none
  , locate
  , write
  , compile
  )
  where

-- FFI-CHECK: a C function of the "c-ffi" sources whose signature differs from its `extern` declaration is an error of `make`.
--
-- * Beside the objects of the shims (NativeFfi) goes externs.h, one prototype for each extern that the program calls
--   (Firmiana.Mono.ExternCheck.header). A source c/shim.c is compiled as before, with its messages on the terminal. Then the C compiler
--   reads the unit
--
--       #include "/the/project/c/shim.c"
--       #include "externs.h"
--
--   and compares the two; it makes no object. The shim comes first: a `#define _GNU_SOURCE` at its top must come before the first
--   system header. The unit is not the compile itself, because clang leaves out warnings of a file that is included.
-- * A program that calls none of its externs, and a source that is not C, C++ or Objective-C by its name (assembler), have no check.

import qualified Data.ByteString as BS
import qualified Data.ByteString.UTF8 as BU
import qualified Data.Char as Char
import qualified Data.List as List
import qualified Data.NonEmptyList as NE
import qualified System.Directory as Dir
import qualified System.FilePath as FP

import qualified Elm.Details as Details
import qualified Firmiana.Mono.ExternCheck as ExternCheck
import qualified Root as R


-- | each check with the path of the .fmn file of its declaration, as the messages show it
type Checks =
  [(FilePath, ExternCheck.Check)]


none :: Checks
none =
  []



-- THE .fmn FILES


-- | `roots`: the modules named on the command line, with their files (they need not be in a source directory). `project`: the folder
-- that the paths are relative to (of `fmn test`: the tested project, not the generated one whose details these are)
locate :: R.Root -> Details.Details -> [(String, FilePath)] -> [ExternCheck.Check] -> R.Root -> IO Checks
locate root details roots checks project =
  if null checks then return none else
    do  base <- Dir.canonicalizePath (R.toAbsolutePath project (R.Relative "."))
        traverse (\check -> (\file -> (file, check)) <$> fileOf base (ExternCheck._module check)) checks
  where
    folders =
      case Details._outline details of
        Details.ValidApp dirs -> map (R.toAbsolutePath root) (NE.toList dirs)
        Details.ValidPkg _ _ _ -> [ R.toAbsolutePath root (R.Relative "src") ]

    fileOf base name =
      case lookup name roots of
        Just file -> return file
        Nothing -> search base (pathOf name) [ folder FP.</> pathOf name | folder <- folders ]

    search base name places =
      case places of
        [] -> return name
        place : rest ->
          do  there <- Dir.doesFileExist place
              if there then FP.makeRelative base <$> Dir.canonicalizePath place else search base name rest

    -- an extern is in a .fmn file
    pathOf name = map (\c -> if c == '.' then '/' else c) name ++ ".fmn"



-- COMPILE


-- | the header, in the folder of the objects
write :: FilePath -> Checks -> IO ()
write folder checks =
  if null checks then return () else writeText (folder FP.</> headerName) (ExternCheck.header checks)


headerName :: FilePath
headerName =
  "externs.h"


-- | compile the source to the object, then check it. `run` is the C compiler with its arguments; its messages go to the given file,
-- else to the terminal. `flags`: all but the source and the object
compile :: (Maybe FilePath -> [String] -> IO (Either String ())) -> [String] -> Checks -> (FilePath, FilePath) -> FilePath -> IO (Either String ())
compile run flags checks (shown, source) object =
  do  compiled <- run Nothing (flags ++ ["-c", source, "-o", object])
      case compiled of
        Right () | not (null checks) && isCSource source ->
          do  writeText unit (concatMap (\file -> "#include \"" ++ file ++ "\"\n") [source, headerName])
              checked <- run (Just messages) (flags ++ ["-w", "-fsyntax-only", "-c", unit, "-o", unit ++ ".o"])
              case checked of
                Right () -> return (Right ())
                Left _ ->
                  do  text <- BS.readFile messages
                      return (Left (mismatch shown checks (withoutFolder (FP.takeDirectory object) checks (BU.toString text))))

        _ -> return compiled
  where
    -- the unit has the extension of the source, which chooses the language; tcc has no -fsyntax-only and writes an object
    unit = FP.dropExtension object ++ "-check" ++ FP.takeExtension source
    messages = unit ++ ".txt"


-- | by the extensions of gcc and clang; an #include cannot name a path with a double quote
isCSource :: FilePath -> Bool
isCSource source =
  FP.takeExtension source `elem` [".c", ".cc", ".cp", ".cpp", ".cxx", ".c++", ".C", ".CPP", ".m", ".mm"]
  && notElem '"' source


writeText :: FilePath -> String -> IO ()
writeText file text =
  BS.writeFile file (BU.fromString text)



-- THE REPORT


mismatch :: FilePath -> Checks -> String -> String
mismatch shown checks messages =
  "@@ C SIGNATURE MISMATCH\n"
  ++ "The C source " ++ shown ++ " has a function whose signature is not the one that its `extern` declaration\n"
  ++ "needs. The C compiler says:\n"
  ++ "\n"
  ++ concatMap (\l -> "    " ++ l ++ "\n") (lines messages)
  ++ "\n"
  ++ "The declaration needs this C function:\n"
  ++ "\n"
  ++ concatMap (\(file, check) -> "    " ++ ExternCheck.prototype check ++ "\n        for " ++ file ++ ", line " ++ show (ExternCheck._row check) ++ "\n") concerned
  ++ "\n"
  ++ "Change the C function, or the type in the .fmn file. The types must be the same ones, `const` included: C must not\n"
  ++ "write to an argument."
  where
    named = [ c | c@(_, check) <- checks, hasWord (ExternCheck._symbol check) messages ]
    concerned = if null named then checks else named


-- | tcc puts the folder of the header before the path of a #line
withoutFolder :: FilePath -> Checks -> String -> String
withoutFolder folder checks text =
  List.foldl' remove text (List.nub (map fst checks))
  where
    remove s file = go (folder FP.</> file) file s
    go long file s =
      case List.stripPrefix long s of
        Just rest -> file ++ go long file rest
        Nothing ->
          case s of
            [] -> []
            c : rest -> c : go long file rest


-- | the name is in the text, not as a part of a longer one
hasWord :: String -> String -> Bool
hasWord name text =
  List.elem name (wordsOf text)
  where
    wordsOf s =
      case dropWhile (not . isNameChar) s of
        [] -> []
        rest -> let (w, more) = span isNameChar rest in w : wordsOf more
    isNameChar c = Char.isAlphaNum c || c == '_'
