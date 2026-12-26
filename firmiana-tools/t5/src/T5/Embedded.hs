{-# LANGUAGE LambdaCase #-}
-- | R13: the files that Template Haskell puts into the compiler (`$(embedFiles [..])`, Firmiana.Mono.Embed) and what the build knows
-- (Firmiana.BuildInfo, Paths_elm) are values of one generated module, `Embedded`: one value per file, so a list of files is `a ++ b`.
module T5.Embedded (embeddedFiles, buildValue, embeddedName, embeddings, embeddedModule) where

import Data.List (intercalate, isPrefixOf, nub, sort, stripPrefix)
import Data.Maybe (fromMaybe, listToMaybe, mapMaybe)
import qualified Data.Map.Strict as Map
import System.Environment (lookupEnv)
import System.IO

import GHC.Data.FastString (unpackFS)
import GHC.Hs
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (rdrNameOcc)
import GHC.Types.SrcLoc

import Firmiana.Mono.Embed (mtSelect)
import T5.Front
import T5.Generic


-- | The argument of a splice: (the text of an MT program?, the paths)
embeddedFiles :: LHsExpr GhcPs -> Maybe (Bool, [FilePath])
embeddedFiles (L _ e) = case e of
  HsPar _ x -> embeddedFiles x
  HsApp _ (L _ (HsVar _ f)) (L _ (ExplicitList _ xs)) -> do
    mt <- lookup (occNameString (rdrNameOcc (unLoc f))) [("embedFiles", False), ("embedFilesMt", True)]
    (,) mt <$> mapM literal xs
  _ -> Nothing


literal :: LHsExpr GhcPs -> Maybe String
literal (L _ e) = case e of
  HsPar _ x -> literal x
  HsLit _ (HsString _ s) -> Just (unpackFS s)
  HsOverLit _ OverLit { ol_val = HsIsString _ s } -> Just (unpackFS s)
  _ -> Nothing


-- | `$(fixed "FIRMIANA_BUILD_DATE" ..)`: the variable
buildValue :: LHsExpr GhcPs -> Maybe String
buildValue (L _ e) = case e of
  HsApp _ (L _ (HsVar _ f)) x | occNameString (rdrNameOcc (unLoc f)) == "fixed" -> literal x
  HsApp _ f _ -> buildValue f
  HsPar _ x -> buildValue x
  _ -> Nothing


-- | `runtime/fmn_case.h` is `runtime_fmncase_h`. No `fmn_` in the name (T5-E1): the compiler looks for `fmn_bx_` in the C it
-- writes to tell a program that uses Browser.Events (CGen.Program, BrowserFx.bodyUsesBrowserFx), and the name of a value is
-- part of its C name, so `runtime_fmn_bx_live_h` made the translated compiler a browser program.
embeddedName :: Bool -> FilePath -> String
embeddedName mt path = noFmn (map (\c -> if c `elem` ("/.-" :: String) then '_' else c) (lower path)) ++ (if mt then "_mt" else "")
  where lower = \case { c : cs | c >= 'A' && c <= 'Z' -> toEnum (fromEnum c + 32) : cs; cs -> cs }
        noFmn = \case { 'f' : 'm' : 'n' : '_' : cs -> "fmn" ++ noFmn cs; c : cs -> c : noFmn cs; [] -> [] }


-- | Every file that some module embeds, and every variable of the build.
embeddings :: [HMod] -> ([(Bool, FilePath)], [String])
embeddings mods = (nub (sort [ (mt, p) | x <- splices, Just (mt, ps) <- [embeddedFiles x], p <- ps ]), nub (sort (mapMaybe buildValue splices)))
  where
    splices = concat [ foldTree (on (\(s :: HsUntypedSplice GhcPs) -> case s of { HsUntypedSpliceExpr _ x -> [x]; _ -> [] })) (hmAst m) | m <- mods ]


-- | The module's text, read from the root of the compiler.
embeddedModule :: ([(Bool, FilePath)], [String]) -> IO String
embeddedModule (files, variables) = do
  texts <- mapM (readUtf8 . snd) files
  incs <- Map.fromList <$> mapM (\p -> (,) p <$> readUtf8 p) (nub (concat [ includes t | ((True, _), t) <- zip files texts ]))
  values <- mapM (fmap (fromMaybe "unknown") . lookupEnv) variables
  cabal <- readUtf8 "elm.cabal"
  let select ((mt, p), t) = either (\e -> error (p ++ ": " ++ e)) id (mtSelect mt (\f -> Map.lookup ("runtime/" ++ f) incs) t)
      version = fromMaybe "0" (listToMaybe [ dropWhile (== ' ') v | l <- lines cabal, Just v <- [stripPrefix "version:" l] ])
      strings = [ (embeddedName mt p, select x) | x@((mt, p), _) <- zip files texts ] ++ [ (embeddedName False v, t) | (v, t) <- zip variables values ]
      names = "version" : map fst strings
  pure $ intercalate "\n\n\n" $
    [ "module Embedded exposing\n    ( " ++ intercalate "\n    , " names ++ "\n    )\n\n-- Written by t5 (T5.Embedded): the files that the Haskell compiler reads when it is built, and the values of the build."
    , "version : List Int\nversion =\n    [ " ++ map (\c -> if c == '.' then ',' else c) version ++ " ]" ]
    ++ [ n ++ " : String\n" ++ n ++ " =\n    \"\"\"" ++ concatMap escape t ++ "\"\"\"" | (n, t) <- strings ] ++ [""]
  where
    includes t = [ "runtime/" ++ takeWhile (/= '"') f | l <- lines t, Just f <- [stripPrefix "#include \"" l], "fmn_mt_" `isPrefixOf` f ]
    escape = \case { '\\' -> "\\\\"; '"' -> "\\\""; '\r' -> "\\r"; '\t' -> "\\t"; c -> [c] }


readUtf8 :: FilePath -> IO String
readUtf8 p = do
  h <- openFile p ReadMode
  hSetEncoding h utf8
  hSetNewlineMode h noNewlineTranslation
  hGetContents h
