{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.MutateGrow
  ( rcMutateGrow
  )
  where


-- STR-4, fault injection (`FIRMIANA_RC_MUTATE=bK`): the K-th fault in a `++` that consumes an operand (Firmiana.Mono.Rc.StrGrow), which
-- Firmiana.Mono.RcCheck must reject. Per call, in this order:
--   1. the call borrows both operands: the count of the consumed one is lost (a leak);
--   2. (one operand consumed) the call consumes the other one instead: a leak, and a count that the caller did not give;
--   3. (one operand consumed, the other a variable or a field) the call consumes both;
--   4. for each consumed operand that is a variable: it is dropped after the call too (a double free);
--   5. (one operand consumed, a variable) the other operand is that variable: read after its count is gone.


import Control.Monad.State.Strict (State, get, put, runState)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Rc.Mutate (descendRc)
import Firmiana.Mono.StrAppend (strGrowKernel, strGrowLetters)


-- | the program with the n-th fault; `Nothing` when there are not that many
rcMutateGrow :: Int -> MProgram -> Maybe MProgram
rcMutateGrow n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MCall h [a, b] | MKernel name key <- mNode h, Just (l, r) <- strGrowLetters name ->
          do  a' <- mut a
              b' <- mut b
              let kernel k = h { mNode = k }
                  call k x y = e { mNode = MCall (kernel k) [x, y] }
                  plain = call (MKernel "elm/core:Basics.append" (Key [ByApp AStr])) a' b'
                  other x y = maybe [] (\k -> [call (MKernel k key) a' b']) (strGrowKernel x y)
                  again = [ dropAfter v (call (MKernel name key) a' b') | (True, x) <- [(l, a'), (r, b')], Just v <- [local x] ]
                  twice = [ if l then call (MKernel name key) a' x else call (MKernel name key) x b' | l /= r, let x = if l then a' else b', Just _ <- [local x] ]
              pick ([plain] ++ (if l /= r then other r l ++ (if counted (if l then b' else a') then other True True else []) else []) ++ again ++ twice) (call (MKernel name key) a' b')
        node -> do { node' <- descendRc mut node; return e { mNode = node' } }
    pick :: [MExpr] -> MExpr -> State Int MExpr
    pick faults good =
      do  k <- get
          put (k + length faults)
          return (if n >= k && n < k + length faults then faults !! (n - k) else good)
    -- a literal or a global may be given to a consuming call: it has no count to lose
    counted x = case mNode x of { MLocal _ -> True; MAccess {} -> True; _ -> False }
    local x = case mNode x of { MLocal v -> Just (v, mRep x); _ -> Nothing }
    dropAfter v x = MExpr (mRep x) (MLetVal "_grow" x (MExpr (mRep x) (MDrop [v] (MExpr (mRep x) (MLocal "_grow")))))
