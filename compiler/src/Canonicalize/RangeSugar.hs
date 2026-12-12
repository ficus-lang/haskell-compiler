{-# OPTIONS_GHC -Wall #-}
-- Ficcus (ITER-a, docs/ITER-DESIGN.md section 6): `a .. b` in the operator chain of a `.fic` module. It takes part in the
-- precedence rules as a non-associative operator of precedence 4 (that of the comparisons): `0 .. n - 1` is
-- `0 .. (n - 1)`, `1 .. n |> Iter.sum` is `(1 .. n) |> Iter.sum`. The result is the call `Iter.range a b`, through the
-- import that Parse.RangeImport adds, so `range`'s attached function constraints are resolved as for a written call.
--
-- RANGE-2: `a .. s .. b` is `Iter.rangeBy a b s` (the step is the difference between neighbours, as in F#). Inside one chain
-- `..` groups to the left (`joins`), so three parts are `(a .. s) .. b` here and more than three are an error. A range in
-- parentheses is a chain of its own and already a call when the outer chain is looked at, so it is never taken for parts.
module Canonicalize.RangeSugar
  ( findBinop
  , isRange
  , joins
  , rewriteChain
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


-- | `..` next to `..` in one chain (RANGE-2); next to a comparison it stays an INFIX PROBLEM
joins :: Env.Binop -> Env.Binop -> Bool
joins (Env.Binop op1 _ _ _ _ _) (Env.Binop op2 _ _ _ _ _) =
  isRange op1 && isRange op2


-- | the chain without its `..` nodes; `find` gives the canonical reference of a function of `Iter`
rewriteChain :: (N.Name -> Result.Result i w Error.Error Can.Expr_) -> [Op.Name] -> Can.Expr -> Result.Result i w Error.Error Can.Expr
rewriteChain find ops expr
  | not (any isRange ops) = Result.ok expr
  | otherwise =
      do  range <- find (N.fromString (S.fromChars "range"))
          rangeBy <- find (N.fromString (S.fromChars "rangeBy"))
          rewrite range rangeBy expr


-- | replace the `..` nodes of an operator chain by calls of `range` and `rangeBy`
rewrite :: Can.Expr_ -> Can.Expr_ -> Can.Expr -> Result.Result i w Error.Error Can.Expr
rewrite range rangeBy =
  go
  where
    go expr@(A.At region node) =
      case node of
        Can.Binop op home name annotation left right
          | isRange op ->
              case parts left [right] of
                [a, b] -> call region range <$> traverse go [a, b]
                [a, step, b] -> call region rangeBy <$> traverse go [a, b, step]
                more -> Result.throw (Error.RangeParts region (length more))
          | otherwise -> (\l r -> A.At region (Can.Binop op home name annotation l r)) <$> go left <*> go right
        _ -> Result.ok expr

    call region function args =
      A.At region (Can.Call (A.At region function) args)

    parts (A.At _ (Can.Binop op _ _ _ left right)) rest | isRange op = parts left (right : rest)
    parts expr rest = expr : rest
