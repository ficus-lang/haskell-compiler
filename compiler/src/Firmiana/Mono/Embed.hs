{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Firmiana.Mono.Embed
  ( embedFiles
  , embedFilesMt
  , mtSelect
  )
  where


-- Firmiana: the runtime C files in `runtime/` are read at build time and become one String in the compiler.
-- The paths are relative to the package directory (where cabal runs the compiler); every file is registered
-- as a dependency, so a change of a C file rebuilds the module that embeds it.
--
-- T1c-1 (runtime/fmn_mt_base.h): a runtime file may hold FMN_MT groups, `#ifndef FMN_MT` / the ST text / `#else` / the MT text /
-- `#endif`. embedFiles gives the text of an ST program: every group replaced by its ST branch, so the C of every program is the C of
-- before byte for byte. embedFilesMt gives the text of an MT program: every group replaced by its MT branch, where a line
-- `#include "fmn_mt_NAME.h"` is replaced by runtime/fmn_mt_NAME.h. runtime/mt_select.py is the same rule. A malformed group stops the
-- build of the compiler.


import qualified Data.Char as Char
import qualified Data.List as List
import Language.Haskell.TH (Exp, Q, litE, runIO, stringL)
import Language.Haskell.TH.Syntax (addDependentFile)


embedFiles :: [FilePath] -> Q Exp
embedFiles = embedMode False


embedFilesMt :: [FilePath] -> Q Exp
embedFilesMt = embedMode True


embedMode :: Bool -> [FilePath] -> Q Exp
embedMode mt paths =
  do  mapM_ addDependentFile paths
      texts <- runIO (mapM readFile paths)
      let incs = if mt then List.nub (concatMap (includesOf . lines) texts) else []
      mapM_ addDependentFile incs
      incTexts <- runIO (mapM readFile incs)
      let table = zip incs incTexts
          one (p, t) = either (\e -> Left (p ++ ": " ++ e)) Right (mtSelect mt (\f -> lookup ("runtime/" ++ f) table) t)
      case mapM one (zip paths texts) of
        Left e -> fail ("Firmiana.Mono.Embed: " ++ e)
        Right ts -> litE (stringL (concat ts))


-- the runtime/fmn_mt_*.h files named by the MT branches of a text
includesOf :: [String] -> [FilePath]
includesOf ls = [ "runtime/" ++ f | Just f <- map includeName ls ]


includeName :: String -> Maybe String
includeName l =
  case List.stripPrefix "#include \"fmn_mt_" l of
    Just rest | (name, "\"") <- break (== '"') rest, ".h" `List.isSuffixOf` name, all ok (take (length name - 2) name) -> Just ("fmn_mt_" ++ name)
    _ -> Nothing
  where ok c = Char.isAsciiLower c || Char.isDigit c || c == '_'


-- | the ST (False) or MT (True) text of a runtime file; the reader gives the text of a fmn_mt_*.h file by its name
mtSelect :: Bool -> (String -> Maybe String) -> String -> Either String String
mtSelect mt readInc text
  | "#ifndef FMN_MT" `notElem` lines text = Right text          -- no group: the text as it is
  | otherwise = fmap unlines (go (zip [1 :: Int ..] (lines text)))
  where
    go ls = case ls of
      [] -> Right []
      (n, l) : rest
        | l /= "#ifndef FMN_MT" -> fmap (l :) (go rest)
        | otherwise ->
            do  (st, mtb, after) <- group n (0 :: Int) [] Nothing rest
                here <- if mt then fmap concat (mapM expand mtb) else Right st
                fmap (here ++) (go after)
    group n depth acc els ls = case ls of
      [] -> Left ("the FMN_MT group at line " ++ show n ++ " is not closed")
      (k, l) : rest
        | l == "#ifndef FMN_MT" -> Left ("a FMN_MT group inside another at line " ++ show k)
        | otherwise -> case directive l of
            Just d | d `elem` ["if", "ifdef", "ifndef"] -> group n (depth + 1) (l : acc) els rest
            Just "endif"
              | depth == 0 -> case els of
                  Nothing -> Left ("the FMN_MT group at line " ++ show n ++ " has no #else")
                  Just st -> Right (st, reverse acc, rest)
              | otherwise -> group n (depth - 1) (l : acc) els rest
            Just "else" | depth == 0, Nothing <- els -> group n depth [] (Just (reverse acc)) rest
            _ -> group n depth (l : acc) els rest
    expand l = case includeName l of
      Nothing -> Right [l]
      Just f -> maybe (Left ("runtime/" ++ f ++ " is missing")) (Right . lines) (readInc f)
    directive l = case dropWhile (== ' ') l of
      '#' : rest -> case words rest of
        w : _ -> Just w
        [] -> Nothing
      _ -> Nothing
