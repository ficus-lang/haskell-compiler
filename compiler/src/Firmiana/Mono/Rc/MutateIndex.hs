{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Rc.MutateIndex
  ( rcMutateIndex
  )
  where


-- REUSE-2 slice 2c, fault injection (`FIRMIANA_RC_MUTATE=iK`): two field indices of one cell swapped.
--
-- A drop specialization (`MSpec`) lists the variables that take over the count of a field, each with the index of its field. The K-th
-- fault swaps the indices of two of them that have the same class, in one `MSpec` (of a plain pattern, S4 and S6, or of a cell of a
-- nested one). The number of counts and the set of fields taken are the same as before; only which variable stands for which field is
-- wrong. Firmiana.Mono.RcCheck compares each index with the pattern and must reject it. (Rc.rcMutateUnpack is the same fault for a struct.)


import Control.Monad.State.Strict (State, get, put, runState)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir

import Firmiana.Mono.Rc.Mutate (descendRc)


-- | the program with the n-th fault; `Nothing` when there are not that many
rcMutateIndex :: Int -> MProgram -> Maybe MProgram
rcMutateIndex n program =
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
        MSpec s fcs bs mt b ->
          do  k <- get
              let pairs = swaps bs
              put (k + length pairs)
              b' <- mut b
              return e { mNode = MSpec s fcs (if n >= k && n < k + length pairs then swapIndices (pairs !! (n - k)) bs else bs) mt b' }
        node -> do { node' <- descendRc mut node; return e { mNode = node' } }


-- the pairs of positions in the list whose variables have the same class and different fields
swaps :: [(String, Class, Int)] -> [(Int, Int)]
swaps bs =
  [ (i, j) | (i, (_, ci, xi)) <- zip [0 ..] bs, (j, (_, cj, xj)) <- zip [0 ..] bs, i < j, ci == cj, xi /= xj ]


swapIndices :: (Int, Int) -> [(String, Class, Int)] -> [(String, Class, Int)]
swapIndices (i, j) bs =
  [ (v, c, if k == i then index j else if k == j then index i else x) | (k, (v, c, x)) <- zip [0 ..] bs ]
  where
    index k = let (_, _, x) = bs !! k in x
