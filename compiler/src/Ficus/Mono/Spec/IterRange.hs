{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.Spec.IterRange
  ( iterRangeRedirect
  )
  where

-- Ficus ITER-c (docs/ITER-DESIGN.md section 7.2, the range decision): `Iter.range` and `Iter.until` at `Int` and at the sized integer
-- types are counted loops with an exact length; RANGE-2: `Iter.rangeBy` (`a .. step .. b`) too. The overlay (overlay/Iter.fic) has
-- `rangeCounted`, `untilCounted` and `rangeByCounted` with the same types and the same `where` lines in the same order; the resolver
-- sends a reference of `range`/`until`/`rangeBy` there when the element type is one of those types, and a reference of
-- `ficToBits` (which only they call) to `identity` at `Int` and to the type's `toInt` kernel at a sized type. `Float`, `Float32`, any
-- other type and the JavaScript build keep the generic `range`. Only the overlay's module counts (its marker `ficIterOverlay` is a
-- top-level definition): a project module `Iter` is ordinary code.

import qualified Data.List as List

import Ficus.Mono.Class (MType(..))
import qualified Ficus.Mono.Sized as Sized


iterModule :: String
iterModule = "author/project:Iter."


-- | the id to resolve instead of `cid`, given whether the overlay is there, the sized type of a type id (if it is one) and the type of
-- the reference; Nothing: no redirect
iterRangeRedirect :: Bool -> (String -> Maybe Sized.Sized) -> String -> Maybe MType -> Maybe String
iterRangeRedirect overlayOn sizedOf cid mtype
  | not overlayOn = Nothing
  | otherwise =
      do  n <- List.stripPrefix iterModule cid
          t <- mtype
          case n of
            -- the type has the members first (add, compare, fromInt): the element type is the one of the result `Iter s a`
            _ | n == "range" || n == "until" || n == "rangeBy"
              , TyCon iter [_, a] <- result t, iter == iterModule ++ "Iter", Just _ <- integral a ->
                  Just (iterModule ++ n ++ "Counted")
            -- the in place map (Canonicalize.IterInPlace): `ficMapVector f v` with `f : a -> a`
            "ficMapVector" | TyFun (TyFun a b) _ <- t, a == b -> Just (iterModule ++ "ficMapVectorInPlace")
            "ficToBits" | TyFun a _ <- t ->
              do  kind <- integral a
                  case kind of
                    Nothing -> Just "elm/core:Basics.identity"
                    Just sz -> fmap (Sized.kernelId sz) (Sized.moduleFunctionOp sz "toInt")
            _ -> Nothing
  where
    result t = case t of { TyFun _ r -> result r; _ -> t }
    -- Just Nothing: Int; Just (Just s): a sized integer type
    integral t =
      case t of
        TyCon "elm/core:Basics.Int" [] -> Just Nothing
        TyCon tid [] | Just s <- sizedOf tid, not (Sized.isFloat s) -> Just (Just s)
        _ -> Nothing
