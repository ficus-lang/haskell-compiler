{-# OPTIONS_GHC -Wall #-}
-- | W64-LIT: `Word64` literals of 2^63 and above (to 2^64 - 1).
--
-- Canonicalize accepts an integer literal up to 2^64 - 1 and holds it in `Can.Int` as the 64 bit pattern, so a value of 2^63 or
-- more is a negative `Int` there; a source literal is never negative otherwise (`-n` is `Can.Negate`). Only a `Word64` may
-- have such a value: after type checking `errors` rejects every other one, in all code, used or not. `value` gives the number
-- back to the code that reads `Can.Int` (specialisation, the JavaScript elaboration).
module Firmiana.WideLit
  ( value
  , literals
  , errors
  )
  where


import qualified Data.Map as Map

import qualified AST.Canonical as Can
import qualified Reporting.Annotation as A
import qualified Type.Readout as Readout
import qualified Type.Recorder as Recorder


value :: Int -> Integer
value n
  | n < 0 = toInteger n + 2 ^ (64 :: Int)
  | otherwise = toInteger n


-- | the regions of the literals of a module that are 2^63 or more (empty for almost every module)
literals :: Can.Module -> [(A.Region, Int)]
literals (Can.Module _ _ _ decls _ _ _ _) = fromDecls decls []
  where
    fromDecls ds rest =
      case ds of
        Can.Declare d more -> def d (fromDecls more rest)
        Can.DeclareRec d others more -> def d (foldr def (fromDecls more rest) others)
        Can.SaveTheEnvironment -> rest

    def d rest =
      case d of
        Can.Def _ _ body -> expr body rest
        Can.TypedDef _ _ _ body _ -> expr body rest

    list es rest = foldr expr rest es

    expr (A.At region e) rest =
      case e of
        Can.Int n | n < 0 -> (region, n) : rest
        Can.List es -> list es rest
        Can.Negate x -> expr x rest
        Can.Binop _ _ _ _ l r -> expr l (expr r rest)
        Can.Lambda _ body -> expr body rest
        Can.Call f as -> expr f (list as rest)
        Can.If bs final -> foldr (\(c, x) acc -> expr c (expr x acc)) (expr final rest) bs
        Can.Let d body -> def d (expr body rest)
        Can.LetRec ds body -> foldr def (expr body rest) ds
        Can.LetDestruct _ x body -> expr x (expr body rest)
        Can.Case x bs -> expr x (foldr (\(Can.CaseBranch _ b) acc -> expr b acc) rest bs)
        Can.Access x _ -> expr x rest
        Can.Update _ x fields -> expr x (foldr (\(Can.FieldUpdate _ v) acc -> expr v acc) rest (Map.elems fields))
        Can.Record fields -> list (Map.elems fields) rest
        Can.Pair a b -> expr a (expr b rest)
        Can.Triple a b c -> expr a (expr b (expr c rest))
        _ -> rest


-- | the literals of `literals` that are not at `Word64`
errors :: (Readout.TType -> Bool) -> Readout.Typed -> [(A.Region, Int)] -> [A.Region]
errors isWord64 typed found =
  [ region | (region, n) <- found, not (maybe False isWord64 (Map.lookup (Recorder.exprKey region (Can.Int n)) (Readout._nodes typed))) ]
