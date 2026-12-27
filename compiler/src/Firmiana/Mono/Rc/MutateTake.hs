{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.MutateTake
  ( rcMutateTake
  )
  where


-- VEC-REC slice 3, fault injection (`FIRMIANA_RC_MUTATE=aK`): a wrong take, which Firmiana.Mono.TakeCheck must reject. For each take, at the
-- update that ends it:
--
--   1. a wrong index: the update is at another one;
--   2. a wrong index under the same name: the variable of the index is bound again before the update;
--   3. another vector: the update is of another variable;
--   4. a change of the vector in between: two elements are swapped before the update, which moves the placeholder (Vector);
--
-- and for each branch whose condition is the range test of a take that `Vector.set` ends, an index out of range:
--
--   5. the test lets the length through, 6. or -1 (not for a literal index, whose sign needs no test).


import Control.Monad.State.Strict (State, get, put, runState)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (isTakeKernel, setOfTake, vectorKernelId)

import Firmiana.Mono.Rc.Mutate (descendRc)


-- | the program with the n-th fault; `Nothing` when there are not that many
rcMutateTake :: Int -> MProgram -> Maybe MProgram
rcMutateTake n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut [ v | (v, CRef) <- mdParams d ] b; return d { mdBody = Just b' } }
    mut :: [String] -> MExpr -> State Int MExpr
    mut refs e =
      do  k <- get
          let faults = faultsAt refs e
              refs' = case mNode e of { MLetVal v x _ | mRep x == CRef -> v : refs; _ -> refs }
          put (k + length faults)
          if n >= k && n < k + length faults
            then return (faults !! (n - k))
            else do { node' <- descendRc (mut refs') (mNode e); return e { mNode = node' } }


-- `refs`: variables of the reference class around the expression
faultsAt :: [String] -> MExpr -> [MExpr]
faultsAt refs e =
  case mNode e of
    MLetVal v x b | Just (name, i, t) <- takeOf x ->
      [ e { mNode = MLetVal v x b' } | fault <- updateFaults refs name i t, Just b' <- [atUpdate (enders name) t fault b] ]
    MIf bs f ->
      [ e { mNode = MIf (take k bs ++ (c', b) : drop (k + 1) bs) f }
      | (k, (c, b)) <- zip [0 ..] bs, (i, t) <- takeList (setTakes b), c' <- testFaults i t c ]
    _ -> []
  where
    takeList xs = case xs of { x : _ -> [x]; [] -> [] }


takeOf :: MExpr -> Maybe (String, MExpr, String)
takeOf x =
  case mNode x of
    MCall h [i, a] | MKernel name _ <- mNode h, isTakeKernel name, MLocal t <- mNode a -> Just (name, i, t)
    _ -> Nothing


-- the updates that may end this take
enders :: String -> [String]
enders name = maybe [] pure (setOfTake name) ++ [ vectorKernelId "set" | name == vectorKernelId "unsafeTake" ]


updateFaults :: [String] -> String -> MExpr -> String -> [MExpr -> MExpr]
updateFaults refs name i t =
  [ onArgs (\j x a -> [j { mNode = MLit (LInt 4095) }, x, a]) ]
  ++ [ \u -> u { mNode = MLetVal n i { mNode = MLit (LInt 4095) } u } | MLocal n <- [mNode i] ]
  ++ [ onArgs (\j x a -> [j, x, a { mNode = MLocal w }]) | w : _ <- [filter (/= t) refs] ]
  ++ [ swapped | name == vectorKernelId "unsafeTake" ]
  where
    onArgs f u = case mNode u of { MCall h [j, x, a] -> u { mNode = MCall h (f j x a) }; _ -> u }
    swapped u =
      case mNode u of
        MCall h [j, x, a] | MKernel _ key <- mNode h ->
          u { mNode = MCall h [j, x, a { mNode = MCall h { mNode = MKernel (vectorKernelId "swap") key } [j, j { mNode = MLit (LInt 0) }, a] }] }
        _ -> u


-- the expression with the fault at the first update of `t` by one of the kernels
atUpdate :: [String] -> String -> (MExpr -> MExpr) -> MExpr -> Maybe MExpr
atUpdate names t fault e0 =
  let (e', done) = runState (go e0) False in if done then Just e' else Nothing
  where
    go :: MExpr -> State Bool MExpr
    go e =
      do  done <- get
          if done then return e else
            case mNode e of
              MCall h [_, _, a] | MKernel name _ <- mNode h, name `elem` names, MLocal n <- mNode a, n == t -> do { put True; return (fault e) }
              node -> do { node' <- descendRc go node; return e { mNode = node' } }


-- the index and the vector of the takes in an expression that `Vector.set` ends
setTakes :: MExpr -> [(MExpr, String)]
setTakes e =
  case mNode e of
    MLetVal _ x b | Just (_, i, t) <- takeOf x, endsWithSet t b -> (i, t) : setTakes b
    _ -> concatMap setTakes (children e)
  where
    endsWithSet t b =
      case mNode b of
        MCall h [_, _, a] | MKernel name _ <- mNode h, name == vectorKernelId "set", MLocal n <- mNode a, n == t -> True
        _ -> any (endsWithSet t) (children b)


-- the condition with a weaker test of the index: `i <= length t`, `-1 <= i`
testFaults :: MExpr -> String -> MExpr -> [MExpr]
testFaults i t c =
  case mNode c of
    MIf [(a, b)] f -> [ c { mNode = MIf [(a', b)] f } | a' <- testFaults i t a ] ++ [ c { mNode = MIf [(a, b')] f } | b' <- testFaults i t b ]
    MCall h [x, y] | MKernel name key <- mNode h ->
      [ c { mNode = MCall h { mNode = MKernel "elm/core:Basics.le" key } [x, y] } | name == "elm/core:Basics.lt", sameIndex x, isLength y ]
      ++ [ c { mNode = MCall h [x { mNode = MLit (LInt (-1)) }, y] } | name == "elm/core:Basics.le", sameIndex y, MLit (LInt 0) <- [mNode x], MLocal _ <- [mNode y] ]
    _ -> []
  where
    sameIndex j = case (mNode i, mNode j) of { (MLocal a, MLocal b) -> a == b; (MLit (LInt a), MLit (LInt b)) -> a == b; _ -> False }
    isLength y = case mNode y of { MCall h [a] | MKernel name _ <- mNode h, name == vectorKernelId "length", MLocal n <- mNode a -> n == t; _ -> False }
