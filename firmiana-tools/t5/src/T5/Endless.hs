{-# LANGUAGE LambdaCase #-}
-- | Functions that never end in Firmiana: every path through them calls one of them again, at once. In Haskell such a call can stand in a
-- field that is computed only as far as it is used, as the indentation of the JavaScript output does:
--
-- > makeLevel n tabs = Level tabs (makeLevel (n + 1) tabs')
--
-- A program with one would not stop, so t5 refuses it (R20). It reads the code after R28, where what is delayed is a lambda.
module T5.Endless (endless) where

import Data.Graph (SCC(..), stronglyConnComp)
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe)
import qualified Data.Set as Set

import T5.Fmn
import T5.Lazy


-- | The top level functions that are endless or have a local function that is: module and name.
endless :: [(String, Top)] -> Set.Set (String, String)
endless tops = Set.fromList [ at | CyclicSCC ks <- stronglyConnComp [ (k, k, Set.toList (onward k)) | k <- Set.toList found ], k <- ks, Just (at, _, _) <- [Map.lookup k bodies] ]
  where
    -- a caller of an endless one is in `found` too, but only the cycle is named
    onward k = Set.intersection found (calledBy True k)
    calledBy held k = maybe Set.empty (\(_, m, (_, b)) -> fromMaybe Set.empty (always held m b)) (Map.lookup k bodies)
    bodies = Map.fromList (concat
      [ (G m n, ((m, n), m, function ps b)) : [ (L m (locId l), ((m, n), m, (qs, c))) | Let ds _ <- universe b, Fun l _ rs x <- ds, let (qs, c) = function rs x, not (null qs) ]
      | (m, TopFun n _ ps b) <- tops ])
    -- not those that Haskell does not finish either, `spin n = spin (n + 1)`: R28 has delayed what calls them
    found = settle True (Map.keysSet bodies) `Set.difference` settle False (Map.keysSet bodies)
    -- the greatest set of which every member calls a member on every path
    settle held ks = let ks' = Set.filter (any (`Set.member` ks) . calledBy held) ks in if Set.size ks' == Set.size ks then ks else settle held ks'

    -- what every path calls at once; Nothing: every path crashes. `held`: also for an argument, a field or a `let`, as Firmiana does
    always held m = go
      where
        go e = case e of
          Lam _ _ -> Just Set.empty
          Bin o a _ | o `elem` ["&&", "||"] -> go a
          If c a b -> go c `both` (go a `either'` go b)
          Case s as -> go s `both` foldr either' Nothing (map (go . snd) as)
          Let _ b | not held -> go b
          Let ds b -> foldr both (go b) [ go (decBody d) | d <- ds, case d of { Fun _ _ [] (Lam _ _) -> False; Fun _ _ (_ : _) _ -> False; _ -> True } ]
          Bind c a _ b | monadModule c -> go a
                       -- Maybe, Result, List: the rest may not run
                       | otherwise -> go a `both` (go b `either'` Just Set.empty)
          _ -> case unApp e of
            (Var (Ref "T5.Crash" _ _), _) -> Nothing
            (h, as) | Just k <- keyOf m h, Just (_, _, (ps, _)) <- Map.lookup k bodies -> foldr both (Just (if length as >= length ps then Set.singleton k else Set.empty)) (if held then map go as else [])
                    | not held -> Just Set.empty
                    | null as -> foldr both (Just Set.empty) (map go (children e))
                    | otherwise -> foldr both (Just Set.empty) (map go (children h ++ as))
    both a b = Set.union <$> a <*> b
    either' Nothing b = b
    either' a Nothing = a
    either' (Just a) (Just b) = Just (Set.intersection a b)
