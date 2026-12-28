{-# OPTIONS_GHC -Wall #-}
module FirmianaTest.Find
  ( Problem
  , testFiles
  , modulesUnder
  , moduleNameOf
  , exposedValues
  , testsIn
  )
  where


-- TEST-1 (docs/notes/TEST-1.md): finding tests as node-test-runner 0.19.1-revision12 does (lib/FindTests.js, lib/Parser.js).
-- Files: the given files and directories, else tests/, each directory's modules in the order of `localeCompare(b, 'en')` (the
-- order decides which seed each fuzz test gets). Candidates: the exposed values, in the order of the exposing list, or of the
-- definitions for `(..)`. elm-test then asks each value at run time whether it is a Test; here the module's interface says so.


import qualified Data.ByteString as BS
import qualified Data.Char as Char
import qualified Data.List as List
import qualified Data.Map as Map
import qualified System.Directory as Dir
import qualified System.FilePath as FP
import System.FilePath ((</>))

import qualified AST.Canonical as Can
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Source as Src
import qualified AST.Utils.Type as Type
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified File
import qualified Parse.Expect as Expect
import qualified Parse.Module as Parse
import qualified Reporting.Annotation as A
import qualified Root as R


type Problem = String



-- FILES


-- | the test files of the arguments (relative to the current directory), else of <root>/tests; absolute, without repeats
testFiles :: FilePath -> [FilePath] -> IO (Either Problem [FilePath])
testFiles rootDir args =
  do  let testsDir = rootDir </> "tests"
      files <- fmap (List.nub . concat) (mapM resolve (if null args then [testsDir] else args))
      if not (null files)
        then return (Right files)
        else
          do  exists <- Dir.doesDirectoryExist testsDir
              return $ Left $
                if null args
                  then if exists then "No .elm files found in the tests/ directory." else "The tests/ directory does not exist."
                  else "No files found matching:\n\n" ++ unlines args
  where
    resolve arg =
      do  path <- FP.normalise <$> Dir.makeAbsolute arg
          isDir <- Dir.doesDirectoryExist path
          isFile <- Dir.doesFileExist path
          if isDir
            then List.sortOn collationKey <$> modulesUnder path
            else return [ path | isFile ]


modulesUnder :: FilePath -> IO [FilePath]
modulesUnder dir =
  do  names <- Dir.listDirectory dir
      fmap concat $ mapM visit [ n | n <- names, take 1 n /= ".", n /= "elm-stuff", n /= "node_modules" ]
  where
    visit name =
      do  let path = dir </> name
          isDir <- Dir.doesDirectoryExist path
          if isDir
            then modulesUnder path
            else return [ path | FP.takeExtension path `elem` [ ".elm", ".fmn" ] ]


-- | the order of `a.localeCompare(b, 'en')` over the characters a module path can have: punctuation, digits, letters without
-- regard to case; then lower case first
collationKey :: String -> ([(Int, Char)], [Int])
collationKey path =
  (map primary path, map (\c -> if Char.isUpper c then 1 else 0) path)
  where
    primary c
      | c == '_' = (0, c)
      | c == '-' = (1, c)
      | c == '.' = (2, c)
      | Char.isDigit c = (4, c)
      | Char.isAlpha c = (5, Char.toLower c)
      | otherwise = (3, c)



-- MODULE NAMES


-- | the module name of a test file: its path under the one source directory that holds it
moduleNameOf :: [FilePath] -> FilePath -> Either Problem String
moduleNameOf sourceDirs file =
  case [ rel | dir <- sourceDirs, Just rel <- [ List.stripPrefix (FP.splitDirectories dir) (FP.splitDirectories file) ] ] of
    [ parts@(_:_) ] ->
      let names = init parts ++ [ FP.dropExtension (last parts) ]
      in
      if all upperName names
        then Right (List.intercalate "." names)
        else Left ("This file:\n\n" ++ file ++ "\n\ngives the module name " ++ List.intercalate "." names
                    ++ ", but every part of a module name must start with an uppercase letter.")
    [] ->
      Left ("This file:\n\n" ++ file ++ "\n\nmatches no source directory! Imports won't work then.\n"
             ++ "Move it to tests/ in your project root, or make sure it is covered by \"source-directories\" in your elm.json.")
    _ ->
      Left ("This file:\n\n" ++ file ++ "\n\nmatches more than one source directory. The tests/ folder counts as a source directory too.")
  where
    upperName (c:cs) = Char.isUpper c && all (\x -> Char.isAlphaNum x || x == '_') cs
    upperName [] = False



-- EXPOSED VALUES


-- | the module's name and its exposed values in elm-test's order; Nothing when the file does not parse
exposedValues :: FilePath -> IO (Maybe (Module.Name, [String]))
exposedValues file =
  do  source <- BS.readFile file
      parsed <- Parse.fromByteStringFmn (FP.takeExtension file == ".fmn") Parse.Application (Expect.repair source)      -- EXPECT-1
      return $
        case parsed of
          Left _ -> Nothing
          Right modul@(Src.Module _ (A.At _ exports) _ _ values _ _ _ _) ->
            Just (Src.getName modul, map N.toChars (names exports values))
  where
    names exports values =
      case exports of
        Src.Open -> map unlocated (List.sortOn A.toRegion [ name | A.At _ (Src.Value name _ _ _) <- values ])
        Src.Explicit exposed -> [ unlocated name | Src.Lower name <- exposed ]

    unlocated (A.At _ x) = x



-- TESTS


-- | of the candidates, those whose type in the interface of the module (built in the project of `root`) is `Test`
testsIn :: R.Root -> Module.Name -> [String] -> IO (Either Problem [String])
testsIn root home candidates =
  do  stuff <- R.getStuff root
      maybeInterface <- File.readBytes I.dInterface (R.elmi stuff home)
      return $
        case maybeInterface of
          Nothing ->
            Left ("fmn test: no interface for the module " ++ Module.toChars home ++ " after it was built")
          Just (I.Interface _ values _ _ _) ->
            let byName = Map.fromList [ (N.toChars name, annotation) | (name, annotation) <- Map.toList values ]
            in
            Right [ name | name <- candidates, maybe False isTest (Map.lookup name byName) ]


isTest :: Can.Annotation -> Bool
isTest (Can.Forall _ tipe) =
  case Type.deepDealias tipe of
    Can.TType (ModuleName.Canonical pkg home) name [] ->
      Pkg.toChars pkg == "elm-explorations/test" && Module.toChars home == "Test.Internal" && T.nameToChars name == "Test"
    _ ->
      False
