{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.CGen.ClosureSlots
  ( signatures
  , unflat
  , entered
  , slotsOf
  )
  where


-- CLO-RET slice 2 (docs/notes/CLO-RET.md, Ficus.Mono.UnboxClosure): the typed entries of closures that return a custom type as slots.
--
-- The closure's `fnr` and `ownr` call the worker of its clone and return the slots; `fn` and `own` make the cell of them with the type's
-- `box`, so either way gives the same value. `unflat (f x)` is the tested call of CGen.ClosureRet: the slots of `fnr`, or `unflat` of the
-- cell that `fic_ap<n>` returned. A number per (arguments, type) goes on from those of the tuple and record results.


import Control.Monad.State.Strict (gets)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Ficus.Mono.Class
import Ficus.Mono.Ir
import Ficus.Mono.Kernel (applyOwnKernel)
import Ficus.Mono.Layout (classType)

import Ficus.Mono.CGen.Base (G(..), CG, Info(..), emit, scoped, declare, fresh, failWith, isFunction)
import Ficus.Mono.CGen.CText (functionName)


-- | `used`: the numbers taken by ClosureRet.signatures; `closures`: the clones used as values
signatures :: Info -> Int -> [MDef] -> Map.Map (Int, Int) Int
signatures info used closures =
  Map.fromList (zip (Set.toList pairs) [used + 1 ..])
  where pairs = Set.fromList [ (length (mdParams d), ty) | d <- closures, Just (_, ty) <- [Map.lookup (mdClone d) (scWorkers (iSlots info))] ]


-- | a clone that takes a cell apart into slots, and the number of its type
unflat :: Info -> CloneId -> Maybe (MDef, Int)
unflat info c =
  do  ty <- Map.lookup c (scUnflat (iSlots info))
      d <- Map.lookup c (iClones info)
      return (d, ty)


-- | the clone that the entries of a closure with slots call, the closure's rsig, and the C function that makes the cell
entered :: Info -> MDef -> CG (Maybe (MDef, Int, String))
entered info d =
  case Map.lookup (mdClone d) (scWorkers (iSlots info)) of
    Nothing -> return Nothing
    Just (w, ty) ->
      do  sig <- gets (Map.lookup (length (mdParams d), ty) . gSlots)
          case (Map.lookup w (iClones info), sig, Map.lookup ty (scBox (iSlots info)) >>= \b -> Map.lookup b (iClones info)) of
            (Just worker, Just s, Just box) -> return (Just (worker, s, functionName box))
            _ -> failWith "internal: a closure with slots without its worker, its number or its box" >> return Nothing


-- | the slots of `e`, the argument of the clone `d` (`unflat`). The counted program has around the call the drops of what the call only
-- borrows and the values its arguments need: they stay where they are. `callSlots own sig f args` writes the tested call.
slotsOf :: Info -> (MExpr -> CG String) -> (Bool -> Int -> MExpr -> [MExpr] -> CG String) -> MDef -> Int -> MExpr -> CG String
slotsOf info gen callSlots d ty = go
  where
    res = classType (mdResult d)
    go e =
      case mNode e of
        MLetVal n v b
          | Just vs <- dropsOnly n b ->
              do  r <- go v
                  t <- fresh "us"
                  emit (res ++ " " ++ t ++ " = " ++ r ++ ";")
                  counts (MDrop vs)
                  return t
          | otherwise ->
              do  v' <- gen v
                  scoped $
                    do  x <- declare n
                        emit (classType (mRep v) ++ " " ++ x ++ " = " ++ v' ++ ";")
                        go b
        MDup vs b -> counts (MDup vs) >> go b
        MDrop vs b -> counts (MDrop vs) >> go b
        MCall (MExpr _ (MKernel k _)) (f : args) | k == applyOwnKernel -> slotsCall True e f args
        MCall h args | isValue h -> slotsCall False e h args
        _ -> cellOf e
    counts node = gen (MExpr CUnit (node (MExpr CUnit (MLit LUnit)))) >> return ()
    cellOf e = gen e >>= \v -> return (functionName d ++ "(" ++ v ++ ")")
    slotsCall own e f args =
      do  sig <- gets (Map.lookup (length args, ty) . gSlots)
          maybe (cellOf e) (\s -> callSlots own s f args) sig
    isValue h =
      case mNode h of
        MKernel _ _ -> False
        MCtor _ _ _ -> False
        MGlobal c | Just x <- Map.lookup c (iClones info) -> not (isFunction x)
        _ -> True
    -- `let n = call in drop ..; n`
    dropsOnly n b =
      case mNode b of
        MDrop vs b' -> fmap (vs ++) (dropsOnly n b')
        MLocal n' | n' == n -> Just []
        _ -> Nothing
