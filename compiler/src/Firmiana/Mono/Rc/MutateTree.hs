{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Rc.MutateTree
  ( rcMutateTree
  )
  where


-- REUSE-2 slice 2a, fault injection (`FIRMIANA_RC_MUTATE=nK`): the K-th deliberate fault in the drop specializations of nested
-- patterns (Firmiana.Mono.ReuseTree), which Firmiana.Mono.RcCheck must reject.
--
-- A CHAIN is the `MSpec` of a root that gives a count to a named inner cell (`_ct<N>`), with the `MSpec` nodes of its inner cells
-- that follow it. The faults of a chain, in this order:
--
--   1. an inner specialization is removed (its cell keeps a count that nobody takes, its variables have none);
--   2. an inner cell is taken off the list of its parent (the unique parent would drop the cell that is taken apart next);
--   3. a variable is bound to the wrong cell: one of an inner cell goes on the root's list, one of the root on the first inner cell's;
--   4. two tokens of different size classes are exchanged in every `MReuse` and `MFreeTok` of the branch;
--
-- and, anywhere below a chain,
--
--   5. an `MFreeTok` of one of the chain's tokens is removed (the cell leaks on that path).
--
-- The fifth fault of docs/notes/REUSE-2.md section 3 (a field added to a keep set) comes with the keep sets (slice 2c); 2 stands
-- in its place. `Nothing` when there are not that many faults.


import Control.Monad.State.Strict (State, get, put, runState)
import Data.Functor.Identity (Identity(..))
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (objSizeClass)
import Firmiana.Mono.ReuseTree (isCellName)

import Firmiana.Mono.Rc.Mutate (descendRc)


-- one drop specialization: the variable, the classes of its cell's fields, the variables that take a field, the token
data Sp = Sp String [Class] [(String, Class, Int)] (Maybe String)


-- a chain with a fault, and the two tokens to exchange in its body
type Fault = ([Sp], Maybe (String, String))


rcMutateTree :: Int -> MProgram -> Maybe MProgram
rcMutateTree n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut [] b; return d { mdBody = Just b' } }
    -- `toks`: the tokens of the chains around the expression
    mut :: [String] -> MExpr -> State Int MExpr
    mut toks e =
      case mNode e of
        MSpec s fcs bs mt b | any (\(v, _, _) -> isCellName v) bs -> chainAt toks e (Sp s fcs bs mt) b
        MFreeTok t b | t `elem` toks ->
          do  h <- hit
              b' <- mut toks b
              return (if h then b' else e { mNode = MFreeTok t b' })
        node -> do { node' <- descendRc (mut toks) node; return e { mNode = node' } }
    chainAt toks e root b =
      do  let (inner, rest) = chainOf [ v | (v, _, _) <- spTakes root ] b
              chain = root : inner
              faults = faultsOf chain
          hits <- mapM (const hit) faults
          let (chain', swap) = case [ f | (f, True) <- zip faults hits ] of { f : _ -> f; [] -> (chain, Nothing) }
          rest' <- mut (toks ++ concat [ maybe [] (\t -> [t]) mt | Sp _ _ _ mt <- chain ]) rest
          let rest2 = maybe rest' (\(a, c) -> swapTokens a c rest') swap
          return (foldr (\(Sp s fcs bs mt) x -> e { mNode = MSpec s fcs bs mt x }) rest2 chain')


spTakes :: Sp -> [(String, Class, Int)]
spTakes (Sp _ _ bs _) = bs


chainOf :: [String] -> MExpr -> ([Sp], MExpr)
chainOf names e =
  case mNode e of
    MSpec s fcs bs mt b ->
      if s `elem` names
        then
          let (more, rest) = chainOf (names ++ [ v | (v, _, _) <- bs ]) b
          in (Sp s fcs bs mt : more, rest)
        else ([], e)
    _ -> ([], e)


faultsOf :: [Sp] -> [Fault]
faultsOf chain =
  [ (take k chain ++ drop (k + 1) chain, Nothing) | k <- [1 .. length chain - 1] ]
  ++ [ (replaceAt k (Sp s fcs (filter (\(v, _, _) -> v /= c) bs) mt) chain, Nothing)
     | (k, Sp s fcs bs mt) <- zip [0 ..] chain, (c, _, _) <- bs, isCellName c ]
  ++ wrongCell
  ++ [ (chain, Just (a, b))
     | (i, (a, ka)) <- zip [0 :: Int ..] tokens, (j, (b, kb)) <- zip [0 ..] tokens, i < j, ka /= kb ]
  where
    tokens = [ (t, objSizeClass fcs) | Sp _ fcs _ (Just t) <- chain ]
    plainVars (Sp _ _ bs _) = [ x | x@(v, _, _) <- bs, not (isCellName v) ]
    give x (Sp s fcs bs mt) = Sp s fcs (bs ++ [x]) mt
    takeAway (v, _, _) (Sp s fcs bs mt) = Sp s fcs (filter (\(w, _, _) -> w /= v) bs) mt
    wrongCell =
      case chain of
        root : first : _ ->
          [ (replaceAt 0 (give x root) (replaceAt k (takeAway x sp) chain), Nothing)
          | (k, sp) <- zip [0 ..] chain, k >= 1, x <- plainVars sp ]
          ++ [ (replaceAt 0 (takeAway x root) (replaceAt 1 (give x first) chain), Nothing) | x <- plainVars root ]
        _ -> []


replaceAt :: Int -> a -> [a] -> [a]
replaceAt k x xs = take k xs ++ [x] ++ drop (k + 1) xs


-- the two token names exchanged in every use (not where an `MSpec` makes them)
swapTokens :: String -> String -> MExpr -> MExpr
swapTokens a b = go
  where
    other t = if t == a then b else if t == b then a else t
    go e =
      case mNode e of
        MReuse t kept x -> e { mNode = MReuse (other t) kept (go x) }
        MFreeTok t x -> e { mNode = MFreeTok (other t) (go x) }
        node -> e { mNode = runIdentity (descendRc (Identity . go) node) }
