{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE ExtendedLiterals, MagicHash, PatternGuards #-}
-- Ficcus (ITER-a, docs/ITER-DESIGN.md section 6): the range operator `a .. b` of `.fic` modules, parser side.
--
-- Only a `.fic` module (the `fic` flag of Parse.Module) reads `..` as an operator: elsewhere `.` before `.` is what Elm 0.19.3
-- makes of it (a record accessor that fails, or a number that ends with a dot). Three places change in a `.fic` module: a record
-- access or accessor does not start at `..`, a number ends before `..` (`1..n`), and a list entry may not be a range. A module
-- that used the operator gets the import `import Iter as FicRange`, which no source can see otherwise
-- (Canonicalize.RangeSugar turns the operator into `Iter.range`).
--
-- The state belongs to one parse, which one Haskell thread runs from start to end (as Parse.ElmStrict).
module Parse.RangeSugar
  ( withFicus
  , isActive
  , isActiveParser
  , unlessDots
  , noteOperator
  , checkListEntry
  , operatorName
  )
  where


import Control.Concurrent (ThreadId, myThreadId)
import Control.Exception (finally)
import Data.IORef (IORef, newIORef, atomicModifyIORef', readIORef)
import qualified Data.Map.Strict as Map
import GHC.Prim (indexWord8OffAddr#, plusAddr#)
import GHC.Exts (isTrue#, eqWord8#, Addr#)
import System.IO.Unsafe (unsafePerformIO)

import qualified AST.Prim.Operator as Op
import qualified AST.Source as Src
import Parse.Primitives (Parser, Cursor, ltAddr)
import qualified Parse.Primitives as P
import qualified Reporting.Annotation as A
import qualified String as S


operatorName :: Op.Name
operatorName =
  Op.fromString (S.fromChars "..")



-- STATE: the threads that parse a `.fic` module, with "the module used `..`"


{-# NOINLINE ficusThreads #-}
ficusThreads :: IORef (Map.Map ThreadId Bool)
ficusThreads =
  unsafePerformIO (newIORef Map.empty)


-- | run the parse of a `.fic` module (True); the second result says whether it used the operator
withFicus :: Bool -> IO a -> IO (a, Bool)
withFicus fic action =
  if not fic then (\a -> (a, False)) <$> action else
  do  t <- myThreadId
      atomicModifyIORef' ficusThreads (\m -> (Map.insert t False m, ()))
      (do  result <- action
           used <- Map.findWithDefault False t <$> readIORef ficusThreads
           return (result, used))
        `finally` atomicModifyIORef' ficusThreads (\m -> (Map.delete t m, ()))


isActive :: IO Bool
isActive =
  do  m <- readIORef ficusThreads
      if Map.null m then return False else (`Map.member` m) <$> myThreadId


isActiveParser :: Parser x Bool
isActiveParser =
  P.Parser $ \_ state ->
    do  active <- isActive
        P.eok active state



-- PARSERS


-- | in a `.fic` module, fail without consuming anything when the next two bytes are `..`
unlessDots :: (Cursor -> x) -> Parser x a -> Parser x a
unlessDots toError (P.Parser parser) =
  P.Parser $ \fpc state@(P.State pos end _ cur) ->
    if ltAddr (plusAddr# pos 1#) end && isDot pos && isDot (plusAddr# pos 1#)
    then
      do  active <- isActive
          if active then P.eerr cur toError else parser fpc state
    else
      parser fpc state


isDot :: Addr# -> Bool
isDot p =
  isTrue# (eqWord8# (indexWord8OffAddr# p 0#) 0x2E#Word8)


-- | an operator of an expression was read
noteOperator :: Op.Name -> Parser x ()
noteOperator op =
  P.Parser $ \_ state ->
    do  if op == operatorName
          then do  t <- myThreadId
                   atomicModifyIORef' ficusThreads (\m -> (Map.adjust (const True) t m, ()))
          else return ()
        P.eok () state


-- | `[a .. b]` is an error: an entry that starts at `start` (no parentheses around it) and whose operator chain has `..`
checkListEntry :: (Cursor -> x) -> A.Position -> Src.Expr -> Parser x ()
checkListEntry toError start (A.At (A.Region exprStart _) expr)
  | Src.Binops ops _ <- expr
  , A.Position exprStart == start
  , A.Region opStart _ : _ <- [ region | (_, A.At region op) <- ops, op == operatorName ]
  = P.Parser $ \_ _ -> P.cerr opStart toError
  | otherwise
  = return ()
