{-# LANGUAGE LambdaCase #-}
-- | R23: what is particular to IO. An action is a Task (T5.IO), so that `do`, `traverse` and the rest are the rules of any
-- monad; here are the kernel's table (t5-io.tsv), the types of exceptions, and the program.
module T5.InIO (exceptionOf, showException, programMain, kernelModule, loadNames, ioTable) where

import Data.List (intercalate, nub, sort)
import qualified Data.Map.Strict as Map
import System.Directory (doesFileExist)
import System.FilePath (replaceFileName)

import T5.Fmn
import T5.Front
import T5.Names
import T5.Project
import T5.Types


-- | The exception type that `catch`, `try`, `throwIO` and the others are used at, from their instantiated types: the argument
-- of a handler, the failure of the result, the result of `fromException`, or the exception itself.
exceptionOf :: Project -> Ty -> Maybe Ty
exceptionOf p t = case [ e | TyFun e r <- map (expand p) as, isIO r ] of
  e : _ -> Just e
  [] -> case expand p res of
    TyCon c [a] | nrOcc c == "Maybe" -> Just a
                | nrOcc c == "IO", TyCon r [e, _] <- expand p a, nrOcc r == "Either", any isIO as -> Just e
    _ -> case as of { [e] -> Just e; _ -> Nothing }
  where
    (as, res) = case t of { TyForall _ u -> splitFun u; _ -> splitFun t }
    isIO u = fmap nrOcc (tyHead (expand p u)) == Just "IO"


-- | R16: the text of GHC's `show` at an exception.
showException :: Project -> Ty -> Maybe Exp
showException p t = case expand p t of
  TyCon c [] | nrOcc c `elem` ["IOException", "IOError"] -> Just (io "showIOException")
             | nrOcc c == "SomeException" -> Just (io "showError")
  _ -> Nothing
  where io n = Var (Ref "T5.IO" (Just "T5.IO") n)


-- | `main :: IO ()` of the module Main is the program: what `exitWith` and a failure do to it is in `T5.IO.program`. Also that of
-- SelfMain (T5-E1: the translated compiler, `make` and `init` only), and of PageMain (PG-SMALL: the online page's).
programMain :: String -> Top -> Top
programMain m = \case
  TopFun "main" (Just (TCon (Ref "T5.IO" _ "IO") _)) [] body | m `elem` ["Main", "SelfMain", "PageMain"] ->
    TopFun "main" (Just (TCon (io "Program") [])) [] (App (Var (io "program")) [body])
  top -> top
  where io = Ref "T5.IO" (Just "T5.IO")


-- | The name table with the IO kernel's table next to it.
loadNames :: FilePath -> IO Table
loadNames path = do
  table <- loadTable path
  let file = ioTable path
  there <- doesFileExist file
  -- the last field is the Firmiana type, for the kernel's author and the stub, not a shape
  kernel <- if there then fmap (map (\r -> r { rowShape = "-" })) <$> loadTable file else pure Map.empty
  pure (Map.unionWith (++) table kernel)


ioTable :: FilePath -> FilePath
ioTable names = replaceFileName names "t5-io.tsv"


-- | The module Kernel.IO with the table's types and no bodies, to check what uses it.
kernelModule :: FilePath -> IO String
kernelModule file = do
  table <- loadTable file
  let rows k = nub (sort [ (snd (rowFirmiana r), rowShape r) | ((kind, _, _), rs) <- Map.toList table, kind == k, r <- rs ])
      arity t = length (splitArrows t) - 1
      value (n, t) =
        [ "", "", n ++ " : " ++ t, unwords (n : [ "x" ++ show i | i <- [1 .. arity t] ]) ++ " =", "    Debug.todo \"Kernel.IO." ++ n ++ "\"" ]
      opaque (n, t@('{' : _)) = [ "", "", "type alias " ++ n ++ " =", "    " ++ t ]
      opaque (n, t) = [ "", "", "type " ++ n, "    = " ++ (if t == "-" then n else intercalate "\n    | " (alternatives t)) ]
  pure $ unlines $
    [ "module Kernel.IO exposing (..)", ""
    , "-- Written by `t5 kernel-io` from t5-io.tsv: types only. The kernel comes with the IO pilot.", ""
    , "import Kernel.Builder exposing (Builder)", "import Kernel.ByteString exposing (ByteString)", "import T5.IO exposing (ExitCode, IO)" ]
    ++ concatMap opaque (rows "type") ++ concatMap value (rows "value")
  where
    alternatives s = case break (== '|') s of
      (a, _ : rest) -> trim a : alternatives rest
      (a, []) -> [trim a]
    trim = f . f where f = reverse . dropWhile (== ' ')


-- | The arguments and the result of a type in Firmiana syntax.
splitArrows :: String -> [String]
splitArrows = go (0 :: Int) ""
  where
    go d acc = \case
      '-' : '>' : s | d == 0 -> reverse acc : go d "" s
      c : s -> go (d + (if c == '(' then 1 else if c == ')' then -1 else 0)) (c : acc) s
      [] -> [reverse acc]
