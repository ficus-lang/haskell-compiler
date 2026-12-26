{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Rc.Tree
  ( specTree
  )
  where


-- Firmiana.Mono.Rc, REUSE-2 slice 2a: the drop specialization of a case branch whose pattern is a tree of cells
-- (Firmiana.Mono.ReuseTree has the rule; docs/notes/REUSE-2.md).


import Control.Monad.State.Strict (gets, modify')
import Data.Maybe (isJust)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Borrow
import Firmiana.Mono.Ir
import Firmiana.Mono.ReuseTree
import Firmiana.Mono.ReuseYield (holdFresh, release)

import Firmiana.Mono.Rc.Base (Env, Live, RS(..), RM, Ctx(..), fvOf, fvNames, specOn, reuseOn)


-- | the branch `p -> b` of a case on the owned reference variable `r` (in `envB`): when `r` dies at the match, the branch does not
-- name it and the pattern is a tree of cells, the branch becomes the chain of `MSpec` nodes of the cells it takes apart, and the
-- pattern gets the names of the inner ones. As in S4 (`specBranch`): without a token only when the branch consumes every used
-- reference variable anyway. `rcFn` is the pass itself (`Firmiana.Mono.Rc.Walk.rc`).
--
-- Slice 2c: the tokens are placed after those of the call results in the branch that are always unique (Firmiana.Mono.ReuseYield).
--
-- The other owned variables that are dead in the branch are dropped BEFORE the chain: one of them may hold the matched cell
-- (`removeHelpPrepEQGT` gets a node and its fields, and the drop of the node is what makes its left child unique). A variable
-- whose drop is a late specialization (S6) is left to the pass, which specializes it at the start of the body.
specTree :: (Ctx -> Env -> Live -> MExpr -> RM MExpr) -> Ctx -> Env -> Live -> String -> MPat -> MExpr -> RM (Maybe (MPat, MExpr))
specTree rcFn ctx envB live r p b =
  if not specOn || not (Map.member r envB) || Set.member r live || Set.member r fvB
    then return Nothing
    else
      do  n0 <- gets rsN
          case planTree reuseOn (Map.keysSet (fvOf ctx b)) n0 r p (if isJust (cellArgs p) then holdFresh (ocFresh (cOwn ctx)) (cCaps ctx) b else b) of
            Nothing -> return Nothing
            Just plan ->
              let owned = tpOwned plan
                  consumed = ownedVars (cOwn ctx) b
                  hasToken = any (isJust . opTok) (tpCells plan)
                  allConsumed = all (\(v, _) -> Set.member v consumed) owned
              in
              if not (hasToken || (allConsumed && not (null owned)))
                then return Nothing
                else
                  do  modify' (\s -> s { rsN = tpNext plan })
                      let dead = [ (n, c) | (n, c) <- Map.toList envB, n /= r, not (Set.member n fvB), not (Set.member n live), not (Map.member n (cLate ctx)) ]
                          env' = Map.union (Map.fromList owned) (foldr Map.delete envB (r : map fst dead))
                          cls = mRep b
                      b2 <- rcFn ctx env' live (release (tpBody plan))
                      let chain = foldr (\o inner -> MExpr cls (MSpec (opName o) (opFields o) (opVars o) (opTok o) inner)) b2 (tpCells plan)
                      return (Just (tpPat plan, if null dead then chain else MExpr cls (MDrop dead chain)))
  where
    fvB = fvNames ctx b
