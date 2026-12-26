{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.JsElab.Literals
  ( unresolvedAt
  , intLiteral
  , floatLiteral
  )
  where


-- Firmiana.JsElab: literals at custom and sized types.


import qualified AST.Canonical as Can
import qualified Elm.ModuleName as ModuleName
import qualified Firmiana.Mono.Sized as Sized
import qualified Firmiana.WideLit as WideLit
import qualified Reporting.Annotation as A
import qualified Type.Readout as R

import Firmiana.JsElab.Base (Env(..), M, unresolved, refuse, counted, dummy, fromChars)
import Firmiana.JsElab.Types (sizedOf, builtinHead)
import Firmiana.JsElab.Members (customMember)



-- | (JS-d3) an operator or a literal whose operand type has no member here: at a type variable (a `number` variable with
-- attached functions, whose other operators and literals JavaScript would compute with Elm's kernels) a refusal that names
-- the definition, else the `$customOperators` marker
unresolvedAt :: Env -> R.TType -> M ()
unresolvedAt env t =
  case R.strip t of
    R.TVar _ _ _ ->
      refuse (_where env ++ " (an operator or a literal at a type variable that has attached functions, such as `number has div`:"
              ++ " JavaScript needs every member of its type as a parameter, slice JS-e)")
    _ -> unresolved


-- | an Int literal at a type that is not a `number` of Elm: at a sized type the value (checked as C checks it; a Float32
-- beyond 2^24 through `Float32.fromInt`, rounded as C rounds), at a custom type its `fromInt` (C: Spec.specExpr)
intLiteral :: Env -> A.Region -> Bool -> Int -> R.TType -> Can.Expr -> M Can.Expr
intLiteral env region negated n t original =
  let at = A.At region in
  case R.strip t of
    R.TCon th _ [] | Just Sized.U64 <- sizedOf t ->
      case Sized.literalValue Sized.U64 negated (WideLit.value n) of
        Right v -> counted >> return (word64Literal region th v)
        Left _ -> unresolved >> return original
    R.TCon th _ [] | Just s <- sizedOf t ->
      case Sized.literalValue s negated (toInteger n) of
        Right v
          | Sized.literalNeedsCall s v ->
              counted >> return (at (Can.Call (at (Can.VarForeign th (fromChars "fromInt") dummy)) [at (Can.Int (fromInteger v))]))
          | otherwise ->
              counted >> return (at (Can.Int (fromInteger v)))
        Left _ -> unresolved >> return original
    t'@(R.TCon th tn _) | not (builtinHead th tn), not negated ->
      do  f <- customMember env t' th tn "fromInt"
          case f of
            Just g -> counted >> return (at (Can.Call g [at (Can.Int n)]))
            Nothing -> unresolved >> return original
    _ -> unresolvedAt env t >> return original


-- | (JS-b) a `Word64` literal (a BigInt on JavaScript; `v` is C's int64 constant): `Word64.fromInt v` while a Number holds `v`
-- exactly, else built from its two 32 bit halves: `Word64.or (Word64.shiftLeftBy 32 (Word64.fromInt hi)) (Word64.fromInt lo)`
word64Literal :: A.Region -> ModuleName.Canonical -> Integer -> Can.Expr
word64Literal region home v =
  let
    at = A.At region
    var x = at (Can.VarForeign home (fromChars x) dummy)
    int k = at (Can.Int (fromInteger k))
    fromInt k = at (Can.Call (var "fromInt") [int k])
    u = v `mod` (2 ^ (64 :: Int))
    (hi, lo) = u `divMod` (2 ^ (32 :: Int))
  in
  if abs v <= 2 ^ (53 :: Int)
    then fromInt v
    else at (Can.Call (var "or") [at (Can.Call (var "shiftLeftBy") [int 32, fromInt hi]), fromInt lo])


-- | a Float literal at a type that is not Float: at Float32 `Float32.fromFloat` (the kernel C calls), at a custom type its
-- `fromFloat`
floatLiteral :: Env -> A.Region -> R.TType -> Can.Expr -> M Can.Expr
floatLiteral env region t original =
  let at = A.At region in
  case R.strip t of
    R.TCon th _ [] | Just s <- sizedOf t, Sized.isFloat s ->
      counted >> return (at (Can.Call (at (Can.VarForeign th (fromChars "fromFloat") dummy)) [original]))
    t'@(R.TCon th tn _) | not (builtinHead th tn) ->
      do  f <- customMember env t' th tn "fromFloat"
          case f of
            Just g -> counted >> return (at (Can.Call g [original]))
            Nothing -> unresolved >> return original
    _ -> unresolvedAt env t >> return original
