{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.MutateLate
  ( rcMutateLate
  )
  where


-- REUSE-2 slice 2e, fault injection (`FIRMIANA_RC_MUTATE=lK`): a late specialization in the wrong arm (Firmiana.Mono.Rc.LateArms), which
-- Firmiana.Mono.RcCheck must reject. For each branch of a case on a variable `r` that specializes the drop of `r` at the start of some of its
-- arms and uses `r` in others:
--
--   1. the drop of `r` is specialized before the arms are chosen (then once more in the late arm, or `r` is used after it);
--   2. for each arm that uses `r`: its drop is specialized at the start of that arm too;
--   3. for each late arm: a variable that takes over the count of its field gets a second count, as if the arm had settled.


import Control.Monad.State.Strict (State, get, put, runState)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir

import Firmiana.Mono.Rc.Mutate (descendRc)


-- | the program with the n-th fault; `Nothing` when there are not that many
rcMutateLate :: Int -> MProgram -> Maybe MProgram
rcMutateLate n program =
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
        MCase s bs | MLocal r <- mNode s ->
          do  bs' <- mapM (\(p, b) -> do { b' <- branch r b; return (p, b') }) bs
              return e { mNode = MCase s bs' }
        node -> do { node' <- descendRc mut node; return e { mNode = node' } }
    branch r b =
      do  k <- get
          let faults = faultsOf r b
          put (k + length faults)
          if n >= k && n < k + length faults then return (faults !! (n - k)) else mut b


faultsOf :: String -> MExpr -> [MExpr]
faultsOf r b =
  case lateCells r b of
    [] -> []
    fcs : _ ->
      let early x = x { mNode = MSpec r fcs [] Nothing x }
          settled = armFaults (\x -> case mNode x of { MSpec s _ _ _ _ | s == r -> []; _ -> if mentions r x then [early x] else [] }) r b
          late = armFaults (\x -> case mNode x of { MSpec s _ ((v, c, _) : _) _ _ | s == r -> [x { mNode = MDup [(v, c)] x }]; _ -> [] }) r b
      in if null settled then [] else early b : settled ++ late


-- the field classes of the specializations of `r` at the start of the arms
lateCells :: String -> MExpr -> [[Class]]
lateCells r e =
  case mNode e of
    MSpec s fcs _ _ _ | s == r -> [fcs]
    _ -> concatMap (lateCells r) (map fst (tailsOf e))


mentions :: String -> MExpr -> Bool
mentions r e =
  case mNode e of
    MLocal n -> n == r
    MDrop vs b -> any ((== r) . fst) vs || mentions r b
    MDup vs b -> any ((== r) . fst) vs || mentions r b
    _ -> any (mentions r) (children e)


-- the expressions in tail position, each with the function that puts another one in its place. An expression that takes counts (`MDup`: the
-- start of a settled arm) is an arm as a whole, and so is one that uses `r` before its tail
tailsOf :: MExpr -> [(MExpr, MExpr -> MExpr)]
tailsOf e =
  case mNode e of
    MIf bs f ->
      [ (b, \x -> e { mNode = MIf (replaced i (c, x) bs) f }) | (i, (c, b)) <- zip [0 ..] bs ] ++ [ (f, \x -> e { mNode = MIf bs x }) ]
    MCase s bs -> [ (b, \x -> e { mNode = MCase s (replaced i (p, x) bs) }) | (i, (p, b)) <- zip [0 ..] bs ]
    MLetVal n v b -> [ (b, \x -> e { mNode = MLetVal n v x }) ]
    MSeq a b -> [ (b, \x -> e { mNode = MSeq a x }) ]
    MDrop vs b -> [ (b, \x -> e { mNode = MDrop vs x }) ]
    MFreeTok t b -> [ (b, \x -> e { mNode = MFreeTok t x }) ]
    MSpec s fcs vs t b -> [ (b, \x -> e { mNode = MSpec s fcs vs t x }) ]
    MUnpack s c vs b -> [ (b, \x -> e { mNode = MUnpack s c vs x }) ]
    _ -> []


replaced :: Int -> a -> [a] -> [a]
replaced i x xs = take i xs ++ [x] ++ drop (i + 1) xs


-- the body with one fault, for each fault that `f` makes at an arm: below an `if`, a `case` or a `let` that does not use `r` itself
armFaults :: (MExpr -> [MExpr]) -> String -> MExpr -> [MExpr]
armFaults f r e =
  if deeper then concat [ map put' (armFaults f r x) | (x, put') <- tailsOf e ] else f e
  where
    deeper =
      case mNode e of
        MIf bs _ -> not (any (mentions r . fst) bs)
        MCase s _ -> not (mentions r s)
        MLetVal _ v _ -> not (mentions r v)
        MSeq a _ -> not (mentions r a)
        MDrop vs _ -> not (any ((== r) . fst) vs)
        MFreeTok _ _ -> True
        MSpec s _ _ _ _ -> s /= r
        MUnpack s _ _ _ -> s /= r
        _ -> False
