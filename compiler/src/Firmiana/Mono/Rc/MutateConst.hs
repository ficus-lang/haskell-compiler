{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.MutateConst
  ( rcMutateConst
  )
  where


-- INLINE-1, fault injection (`FIRMIANA_RC_MUTATE=jK`): deliberate faults that test Firmiana.Mono.RcCheck.
--
-- A variable that only names a top level value has no count (Firmiana.Mono.Rc.ConstLet). The K-th fault takes one from it all the same, so
-- that the program could free the table or change it in place: a use that consumes the variable loses its `MOwn`, or the variable is dropped
-- at the start of its scope. The checker must reject both.


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Free (refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.Rc.Mutate (descendRc)


-- | the program with the n-th fault; `Nothing` when there are not that many sites
rcMutateConst :: Int -> MProgram -> Maybe MProgram
rcMutateConst n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    byId = Map.fromList [ (mdClone d, d) | d <- mpClones program ]
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut Set.empty b; return d { mdBody = Just b' } }
    -- `names`: the variables in scope that name a top level value
    mut :: Set.Set String -> MExpr -> State Int MExpr
    mut names e =
      case mNode e of
        MLetVal x v b | isValue v ->
          do  h <- hit
              b' <- mut (Set.insert x names) b
              return e { mNode = MLetVal x v (if h then b { mNode = MDrop [(x, mRep v)] b' } else b') }
        MLetVal x v b ->
          do  v' <- mut names v
              b' <- mut (Set.delete x names) b
              return e { mNode = MLetVal x v' b' }
        MOwn b | MLocal x <- mNode b, Set.member x names ->
          do  h <- hit
              return (if h then b else e)
        _ -> do { node <- descendRc (mut names) (mNode e); return e { mNode = node } }
    isValue v =
      case mNode v of
        MGlobal c | Just d <- Map.lookup c byId -> mdKind d == Value && refClass (mRep v)
        _ -> False
