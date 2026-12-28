{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.MutateGrowOwn
  ( rcMutateGrowOwn
  )
  where


-- STR-4 slices 3 and 4, fault injection (`FIRMIANA_RC_MUTATE=eK`): the K-th fault in the ownership of a parameter that a consuming `++` or
-- `String.join` takes (Firmiana.Mono.BorrowGrow, Firmiana.Mono.Rc.StrGrow), which Firmiana.Mono.RcCheck must reject. Slice 4: the parameter may be
-- a tuple or a record of which the kernel takes a part. Per function with such a parameter, in this order:
--   1. its signature says borrowed, the body still consumes it (and every caller still gives a count);
--   2. the body drops it first;
--   3. the body takes a count too many (a leak).
-- Per call of such a function, for each of these parameters that gets a variable:
--   4. the caller drops the variable after the call too;
--   5. the caller takes a count too many (a leak).
-- Per consuming `String.join`:
--   6. the kernel that borrows the list: its count is lost;
--   7. (the list is a variable) the list is dropped after the call too.
-- Per struct of which a consuming kernel takes a part, where it is taken apart (`MUnpack`; the parameter itself or a variable for it):
--   8. a part that the kernel takes is not taken over: the kernel consumes what the struct still has;
--   9. the struct is dropped before it is taken apart.


import Control.Monad.State.Strict (State, get, put, runState)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.BorrowGrow (structParts)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (refClass)
import Firmiana.Mono.Ir
import Firmiana.Mono.Rc.Mutate (descendRc)
import Firmiana.Mono.StrAppend (strGrowLetters, strJoinKernel)


-- | the program with the n-th fault; `Nothing` when there are not that many
rcMutateGrowOwn :: Int -> MProgram -> Maybe MProgram
rcMutateGrowOwn n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    -- the positions of the owned parameters that a consuming kernel takes
    taken = Map.fromList [ (mdClone d, is) | d <- mpClones program, Just b <- [mdBody d], let is = positions d b, not (null is) ]
    positions d b =
      let names = Set.map (rootOf (origins b)) (eaten b) in [ i | (i, ((p, c), Owned)) <- zip [0 :: Int ..] (zip (mdParams d) (paramOwns d)), refClass c, Set.member p names ]
    eaten e =
      let here = case mNode e of
            MCall h [a, b] | MKernel name _ <- mNode h ->
              case strGrowLetters name of
                Just (l, r) -> [ v | (True, x) <- [(l, a), (r, b)], MLocal v <- [mNode x] ]
                Nothing | name == strJoinKernel, MLocal v <- mNode b -> [v]
                _ -> []
            _ -> []
      in Set.unions (Set.fromList here : map eaten (children e))
    -- a part of a struct -> the struct variable it is taken from
    origins e =
      let here = case mNode e of
            MCase s bs | MLocal r <- mNode s, CStruct _ <- mRep s -> [ (v, r) | (p, _) <- bs, v <- structParts p, v /= r ]
            _ -> []
      in Map.unions (Map.fromList here : map origins (children e))
    rootOf from v = go (Map.size from) v
      where go k x = case Map.lookup x from of { Just r | k > 0 -> go (k - 1 :: Int) r; _ -> x }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b ->
          do  b' <- mut b
              let good = d { mdBody = Just b' }
                  body f v = good { mdBody = Just (MExpr (mRep b') (f [v] b')) }
              pick (concat [ [ good { mdOwn = [ if j == i then Borrowed else o | (j, o) <- zip [0 ..] (paramOwns d) ] }, body MDrop v, body MDup v ]
                           | i <- Map.findWithDefault [] (mdClone d) taken, v <- take 1 (drop i (mdParams d)) ]) good
    mut :: MExpr -> State Int MExpr
    mut e =
      do  node <- descendRc mut (mNode e)
          let good = e { mNode = node }
              around v = [ dropAfter v good, e { mNode = MDup [v] good } ]
          case node of
            MCall h args | MGlobal c <- mNode h, Just is <- Map.lookup c taken ->
              pick (concat [ around (v, mRep x) | i <- is, x <- take 1 (drop i args), MLocal v <- [mNode x] ]) good
            MCall h [sep, list] | MKernel name key <- mNode h, name == strJoinKernel ->
              pick (e { mNode = MCall h { mNode = MKernel "elm/core:String.join" key } [sep, list] } : [ dropAfter (v, mRep list) good | MLocal v <- [mNode list] ]) good
            MUnpack r c bound b | CStruct _ <- c, taking@(_ : _) <- [ v | (v, _, _) <- bound, Set.member v (eaten b) ] ->
              pick ([ e { mNode = MUnpack r c [ x | x@(w, _, _) <- bound, w /= v ] b } | v <- take 1 taking ] ++ [ e { mNode = MDrop [(r, c)] good } ]) good
            _ -> return good
    pick :: [a] -> a -> State Int a
    pick faults good =
      do  k <- get
          put (k + length faults)
          return (if n >= k && n < k + length faults then faults !! (n - k) else good)
    dropAfter v x = MExpr (mRep x) (MLetVal "_grow" x (MExpr (mRep x) (MDrop [v] (MExpr (mRep x) (MLocal "_grow")))))
