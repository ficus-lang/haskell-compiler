{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
-- Ficcus (ITER-c, docs/ITER-DESIGN.md section 4, "in place map"): `Iter.toVector (Iter.map f (Iter.fromVector v))`, in any
-- spelling with `|>` and `<|`, is the call `Iter.ficMapVector f v` of the core `Iter` module (the same meaning, written there as
-- that chain). The specializer sends `ficMapVector` at `f : a -> a` to `ficMapVectorInPlace`, which replaces the elements of `v`
-- (in place when `v` is unique; HOIST copies a shared `v` once at entry) instead of filling a new vector. Only the core module counts:
-- its `ficMapVector` must be visible under some prefix (a module `Iter` of the project or of a package does not have it).
module Canonicalize.IterInPlace
  ( rewrite
  )
  where


import qualified Data.Map.Strict as Map

import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified Canonicalize.Environment as Env
import qualified Elm.ModuleName as ModuleName
import qualified Reporting.Annotation as A
import qualified String as S


-- | the expression with the chain at its top replaced (its parts are rewritten already, from the bottom up)
rewrite :: Env.Env -> Can.Expr -> Can.Expr
rewrite env expr@(A.At region _) =
  case viewCall expr of
    Just (A.At _ (Can.VarForeign home toV _), [x])
      | is home toV "toVector"
      , Just (A.At mregion (Can.VarForeign home2 mapN _), [f, y]) <- viewCall x, home2 == home, is home mapN "map"
      , Just (A.At _ (Can.VarForeign home3 fromV _), [v]) <- viewCall y, home3 == home, is home fromV "fromVector"
      , Just annotation <- ficMapVector env home ->
          A.At region (Can.Call (A.At mregion (Can.VarForeign home (name "ficMapVector") annotation)) [f, v])
    _ -> expr
  where
    is _ n s = n == name s


name :: String -> N.Name
name s =
  N.fromString (S.fromChars s)


-- | the function and its arguments: `f a b`, `b |> f a`, `f a <| b`
viewCall :: Can.Expr -> Maybe (Can.Expr, [Can.Expr])
viewCall (A.At _ node) =
  case node of
    Can.Call f args -> Just (flatten f args)
    Can.Binop _ h n _ l r
      | h == ModuleName.basics && n == name "apR" -> Just (applied r [l])
      | h == ModuleName.basics && n == name "apL" -> Just (applied l [r])
    _ -> Nothing
  where
    flatten f args = case f of { A.At _ (Can.Call g gargs) -> flatten g (gargs ++ args); _ -> (f, args) }
    applied f more = case f of { A.At _ (Can.Call g gargs) -> flatten g (gargs ++ more); _ -> (f, more) }


-- | the annotation of the core module's `ficMapVector`, when a prefix of this module sees it (from that module)
ficMapVector :: Env.Env -> ModuleName.Canonical -> Maybe Can.Annotation
ficMapVector (Env.Env _ _ _ _ _ qvs _ _) home =
  case [ a | qualified <- Map.elems qvs, Just (Env.Specific h a) <- [Map.lookup (name "ficMapVector") qualified], h == home ] of
    a : _ -> Just a
    [] -> Nothing
