{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
-- Ficcus (ITER-a, docs/ITER-DESIGN.md section 6): the range operator `a .. b` of `.fmn` modules, parser side.
--
-- Only a `.fmn` module (the `fmn` flag of Parse.Module) reads `..` as an operator: elsewhere `.` before `.` is what Elm 0.19.3
-- makes of it (a record accessor that fails, or a number that ends with a dot). Three places change in a `.fmn` module: a record
-- access or accessor does not start at `..`, a number ends before `..` (`1..n`), and a list entry may not be a range. A module
-- that used the operator gets the import `import Iter as FmnRange`, which no source can see otherwise
-- (Canonicalize.RangeSugar turns the operator into `Iter.range`).
--
-- The state belongs to one parse: bits of the parser's state (Parse.Primitives.Modes, as Parse.ElmStrict).
module Parse.RangeSugar
  ( withFirmiana
  , isActive
  , isActiveParser
  , unlessDots
  , noteOperator
  , checkListEntry
  , operatorName
  )
  where


import qualified AST.Prim.Operator as Op
import qualified AST.Source as Src
import Parse.Primitives (Parser, Cursor, ltAddr)
import qualified Parse.Primitives as P
import qualified Reporting.Annotation as A
import qualified String as S


operatorName :: Op.Name
operatorName =
  Op.fromString (S.fromChars "..")



-- STATE: "this is a `.fmn` module" and "the module used `..`"


fmnBit, usedBit :: Word
fmnBit = 2
usedBit = 4


-- | run the parse of a `.fmn` module (True); the second result says whether it used the operator
withFirmiana :: Bool -> Parser x a -> Parser x (a, Bool)
withFirmiana fmn parser =
  if not fmn then (\a -> (a, False)) <$> parser else
  do  P.setModes fmnBit
      result <- parser
      used <- P.isMode usedBit
      return (result, used)


{-# INLINE isActive #-}
isActive :: P.Modes -> Bool
isActive =
  P.hasMode fmnBit


isActiveParser :: Parser x Bool
isActiveParser =
  P.isMode fmnBit



-- PARSERS


-- | in a `.fmn` module, fail without consuming anything when the next two bytes are `..`
unlessDots :: (Cursor -> x) -> Parser x a -> Parser x a
unlessDots toError (P.Parser parser) =
  P.Parser $ \fpc state@(P.State pos end _ cur modes) ->
    if ltAddr (P.plus pos 1) end && isDot pos && isDot (P.plus pos 1) && isActive modes
    then P.eerr cur toError
    else parser fpc state


isDot :: P.Pos -> Bool
isDot p =
  P.byteAt p 0 == 0x2E


-- | an operator of an expression was read
noteOperator :: Op.Name -> Parser x ()
noteOperator op =
  if op == operatorName then P.setModes usedBit else return ()


-- | `[a .. b]` is an error: an entry that starts at `start` (no parentheses around it) and whose operator chain has `..`
checkListEntry :: (Cursor -> x) -> A.Position -> Src.Expr -> Parser x ()
checkListEntry toError start (A.At (A.Region exprStart _) expr)
  | Src.Binops ops _ <- expr
  , A.Position exprStart == start
  , A.Region opStart _ : _ <- [ region | (_, A.At region op) <- ops, op == operatorName ]
  = P.Parser $ \_ _ -> P.cerr opStart toError
  | otherwise
  = return ()
