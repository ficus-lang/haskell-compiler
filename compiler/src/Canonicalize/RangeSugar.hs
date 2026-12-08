{-# OPTIONS_GHC -Wall #-}
-- Ficcus (ITER-a, docs/ITER-DESIGN.md section 6): `a .. b` in the operator chain of a `.fic` module. It takes part in the
-- precedence rules as a non-associative operator of precedence 4 (that of the comparisons): `0 .. n - 1` is
-- `0 .. (n - 1)`, `1 .. n |> Iter.sum` is `(1 .. n) |> Iter.sum`. The result is the call `Iter.range a b`, through the
-- import that Parse.RangeImport adds, so `range`'s attached function constraints are resolved as for a written call.
module Canonicalize.RangeSugar
  ( findBinop
  , isRange
  , rewrite
  )
  where


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified AST.Prim.Operator as Op
import qualified Canonicalize.Environment as Env
import qualified Elm.ModuleName as ModuleName
import qualified Parse.RangeImport as RangeImport
import qualified Parse.RangeSugar as Parse
import qualified Reporting.Annotation as A
import qualified Reporting.Error.Canonicalize as Error
import qualified Reporting.Result as Result
import qualified String as S


isRange :: Op.Name -> Bool
isRange op =
  op == Parse.operatorName


-- | the operator of the chain. `..` is there when the module `Iter` behind the added import is the core one (it exposes
-- `ficIterOverlay`; a module `Iter` of the project or of a package wins over the core one and has no range operator)
findBinop :: A.Region -> Env.Env -> Op.Name -> Result.Result i w Error.Error Env.Binop
findBinop region env@(Env.Env home _ _ _ _ qvs _ _) op
  | not (isRange op) = Env.findBinop region env op
  | maybe False (Map.member marker) (Map.lookup RangeImport.prefix qvs) = Result.ok (placeholder home)
  | otherwise = Result.throw (Error.NotFoundBinop region op Set.empty)
  where
    marker = N.fromString (S.fromChars "ficIterOverlay")


-- | only the precedence and associativity are used: `rewrite` replaces the node that carries the rest
placeholder :: ModuleName.Canonical -> Env.Binop
placeholder home =
  Env.Binop Parse.operatorName home (N.fromString (S.fromChars "range")) (Can.Forall Map.empty Can.TUnit) Op.Non (Op.Precedence 4)


-- | replace the `..` nodes of an operator chain by calls of `range` (the canonical `Iter.range`)
rewrite :: Can.Expr_ -> Can.Expr -> Can.Expr
rewrite range expr@(A.At region node) =
  case node of
    Can.Binop op home name annotation left right
      | isRange op -> A.At region (Can.Call (A.At region range) [ rewrite range left, rewrite range right ])
      | otherwise -> A.At region (Can.Binop op home name annotation (rewrite range left) (rewrite range right))
    _ -> expr
