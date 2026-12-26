{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Rc.MutateKeep
  ( rcMutateKeep
  )
  where


-- REUSE-2 slice 2c, fault injection (`FIRMIANA_RC_MUTATE=kK` and `cK`): a wrong keep list (Firmiana.Mono.Keep), which Firmiana.Mono.KeepCheck must
-- reject. The counts are right in all of them; the C would leave the old value in a field, or the old constructor in the header.
--
--   * kind `k`: the K-th field of a reuse that is not on its keep list is put on it. The pass lists every field that the cell holds, so each
--     such field is wrong (for a reuse with an empty list too, which may be of a cell with other field classes);
--   * kind `c` (changed), at a reuse that keeps something:
--       1. the header is put on the list of a reuse that builds another constructor;
--       2. a kept argument is replaced by the next argument of the same class, the list stays (what a later pass could do wrong);
--       3. the reuse is wrapped in a `let` that binds the name of a kept variable again.


import Control.Monad.State.Strict (State, get, put, runState)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Keep (headerKept)

import Firmiana.Mono.Rc.Mutate (descendRc)


-- | the program with the n-th fault (`changed`: of the kind `c`); `Nothing` when there are not that many
rcMutateKeep :: Bool -> Int -> MProgram -> Maybe MProgram
rcMutateKeep changed n program =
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
        MReuse t kept x ->
          do  k <- get
              let faults = if changed then changes e t kept x else [ e { mNode = MReuse t (kept ++ [i]) x } | i <- fields x, i `notElem` kept ]
              put (k + length faults)
              if n >= k && n < k + length faults
                then return (faults !! (n - k))
                else do { x' <- mut x; return e { mNode = MReuse t kept x' } }
        node -> do { node' <- descendRc mut node; return e { mNode = node' } }


arguments :: MExpr -> [MExpr]
arguments x = case mNode x of { MCall _ args -> args; _ -> [] }


fields :: MExpr -> [Int]
fields x = [0 .. length (arguments x) - 1]


changes :: MExpr -> String -> [Int] -> MExpr -> [MExpr]
changes e t kept x =
  if null kept then [] else
  [ e { mNode = MReuse t (headerKept : kept) x } | headerKept `notElem` kept ]
  ++ concat
       [ take 1 [ e { mNode = MReuse t kept (replaceArg i a) } | (j, a) <- zip [0 ..] args, j /= i, isVar a, mRep a == mRep (args !! i), nameOf a /= nameOf (args !! i) ]
       | i <- kept, i >= 0 ]
  ++ take 1 [ e { mNode = MLetVal v (MExpr c (MLit (LInt 7))) e } | i <- kept, i >= 0, let a = args !! i, Just v <- [nameOf a], let c = mRep a, c == CI64 ]
  where
    args = arguments x
    isVar a = nameOf a /= Nothing
    nameOf a = case mNode a of { MLocal v -> Just v; _ -> Nothing }
    replaceArg i a = case mNode x of { MCall h as -> x { mNode = MCall h (take i as ++ [a] ++ drop (i + 1) as) }; _ -> x }
