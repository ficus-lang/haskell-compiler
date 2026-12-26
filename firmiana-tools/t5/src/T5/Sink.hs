{-# LANGUAGE LambdaCase #-}
-- | R7: where a local value is evaluated. Firmiana is strict, so a `let` goes to the place where Haskell would have needed it.
module T5.Sink (letIn, sinkAll, knots, untied, mkLet) where

import Data.Graph (SCC(..), stronglyConnComp)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import T5.Fmn


-- | Values that need themselves.
knots :: [Dec] -> [Loc]
knots ds = concat [ [ l | Fun l _ [] e <- g, not (isLam e) ] | CyclicSCC g <- stronglyConnComp (graph ds), any value g ]
  where
    value = \case { Fun _ _ [] e -> not (isLam e); Destr _ _ -> True; _ -> False }
    isLam = \case { Lam _ _ -> True; _ -> False }


-- | A value that needs itself only in the rest of a `do` block (a decoder that calls itself after the tag is read) is a function of
-- (). In the monads that are functions nothing of that rest is computed before the value is run; a lambda alone says nothing,
-- `concatMap` calls it at once.
untied :: [Dec] -> Exp -> ([Dec], Exp)
untied ds body
  | Map.null calls = (ds, body)
  | otherwise = (map dec ds, substE calls body)
  where
    loops = Set.fromList [ l | CyclicSCC [Fun l _ [] e] <- stronglyConnComp (graph ds), not (isLam e), not (direct l e) ]
    calls = Map.fromList [ (locId l, App (Local l) [Tup []]) | l <- Set.toList loops ]
    dec = \case
      Fun l t ps e | l `Set.member` loops -> Fun l (TFun (TTup []) <$> t) [PTup []] (substE calls e)
                   | otherwise -> Fun l t ps (substE calls e)
      Destr p e -> Destr p (substE calls e)
    isLam = \case { Lam _ _ -> True; _ -> False }
    -- needed while the value itself is computed
    direct l = \case
      Local x -> x == l
      Bind (Var r) m _ _ | refHome r `notElem` ["Maybe", "Result", "List", "T5.Maybe", "T5.Either", "T5.List", "T5.Identity"] -> direct l m
      Let es b -> or [ direct l (decBody x) | x <- es, not (isFun x) ] || direct l b || or [ l `Set.member` locals (decBody x) | x <- es, isFun x ]
      e -> any (direct l) (children e)
    isFun = \case { Fun _ _ (_ : _) _ -> True; _ -> False }


graph :: [Dec] -> [(Dec, Int, [Int])]
graph ds = [ (d, i, [ j | v <- Set.toList (locals (decBody d)), Just j <- [Map.lookup v owner] ]) | (i, d) <- zip [0 ..] ds ]
  where owner = Map.fromList [ (v, i) | (i, d) <- zip [0 :: Int ..] ds, v <- decVars d ]


letIn :: [Dec] -> Exp -> Exp
letIn ds e = fst (sinkAll ds e)


-- | R7: every value moves into the narrowest branch that uses it, so that it is evaluated when Haskell would. Also
-- returned: values that became a function of () because several branches, but not all, need them.
sinkAll :: [Dec] -> Exp -> (Exp, [Loc])
sinkAll ds body = foldr step (body, []) (stronglyConnComp (graph ds))
  where
    step scc (e, spread) = case scc of
      CyclicSCC g -> (mkLet g e, spread)
      AcyclicSCC d
        | not (uses d e) -> (e, spread)
        | isFunction d || harmless (decBody d) -> (mkLet [d] e, spread)
        | otherwise -> let (e', s) = sink d e in (e', [ l | s, l <- decVars d ] ++ spread)
    isFunction = \case { Fun _ _ (_ : _) _ -> True; Fun _ _ _ (Lam _ _) -> True; _ -> False }


uses :: Dec -> Exp -> Bool
uses d e = not (Set.null (Set.fromList (decVars d) `Set.intersection` locals e))


sink :: Dec -> Exp -> (Exp, Bool)
sink d e = case e of
  If c a b
    | uses d c -> here
    | otherwise -> branches [a, b] (\case { [a', b'] -> If c a' b'; _ -> e })
  Case s as
    | uses d s -> here
    | otherwise -> branches (map snd as) (\bs -> Case s (zip (map fst as) bs))
  Let ds b
    -- only a join function needs it (the fall through of guards, R6, or a value delayed before): no path calls that twice
    | not (uses d b), [Fun l t [PTup []] x] <- filter (uses d . wrap) ds ->
        let (x', s) = sink d x in (Let [ case y of { Fun k _ _ _ | k == l -> Fun l t [PTup []] x'; _ -> y } | y <- ds ] b, s)
    | any (uses d . wrap) ds -> here
    | otherwise -> let (b', s) = sink d b in (mkLet ds b', s)
  -- the rest of a do block runs only when the action before it succeeds
  Bind c m p b
    | uses d m -> here
    | otherwise -> let (b', s) = sink d b in (Bind c m p b', s)
  _ -> here
  where
    here = (mkLet [d] e, False)
    wrap x = Let [x] (Tup [])
    branches bs rebuild
      | all (certain d) bs = here
      -- one branch, or small enough to repeat: then it is evaluated exactly where it is used
      | length (filter (uses d) bs) == 1 || size (decBody d) <= 12 =
          let rs = [ if uses d b then sink d b else (b, False) | b <- bs ] in (rebuild (map fst rs), any snd rs)
      -- too large to repeat: the computation is named once, and evaluated in each branch that needs it
      | otherwise = case decVars d of
          v : _ ->
            let delayed = Loc (negate (locId v) - 5000000000000) (locBase v ++ "Delayed")
                now = App (Local delayed) [Tup []]
                d' = case d of { Fun l t ps _ -> Fun l t ps now; Destr p _ -> Destr p now }
            in (mkLet [Fun delayed Nothing [PTup []] (decBody d)] (fst (sink d' e)), True)
          [] -> here


-- | Is the value needed whatever branch is taken?
certain :: Dec -> Exp -> Bool
certain d = \case
  If c a b -> uses d c || (certain d a && certain d b)
  Case s as -> uses d s || all (certain d . snd) as
  Let ds b -> or [ uses d (decBody x) | x <- ds, isValue x ] || certain d b
  Bind _ m _ _ -> uses d m
  e -> uses d e
  where isValue = \case { Fun _ _ (_ : _) _ -> False; Fun _ _ _ (Lam _ _) -> False; _ -> True }


mkLet :: [Dec] -> Exp -> Exp
mkLet ds = \case
  Let es b -> Let (ds ++ es) b
  e -> Let ds e

