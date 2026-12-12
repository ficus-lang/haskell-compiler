{-# LANGUAGE LambdaCase #-}
-- | Pattern rows for R6: what an earlier pattern says about a later one, and the tests that Elm patterns cannot say
-- ('PView') taken out of them.
module T5.Match (overlap, meet, align, splitViews, alignStrings, nameParts, consView, nilView, isUncons) where

import Control.Monad (foldM, forM)
import Data.List (transpose)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import T5.Fic


-- | A pattern without its tests, and the tests in the order in which they must run. A view inside a test stays there.
splitViews :: Pat -> (Pat, [(Exp, Pat)])
splitViews = \case
  PView l ts -> (PVar l, ts)
  PCon r ps -> many (PCon r) ps
  PTup ps -> many PTup ps
  PLst ps -> many PLst ps
  PCons a b -> many (\case { [x, y] -> PCons x y; _ -> PWild }) [a, b]
  PAs p l -> let (p', ts) = splitViews p in (PAs p' l, ts)
  p -> (p, [])
  where many f ps = let rs = map splitViews ps in (f (map fst rs), concatMap snd rs)



-- STRINGS: a first character is `String.uncons`, the empty String is "" or, beside such a test, its other result


unconsOf :: Loc -> Exp
unconsOf l = App (Var (Ref "String" (Just "String") "uncons")) [Local l]


isUncons :: Exp -> Bool
isUncons = \case { App (Var (Ref "String" _ "uncons")) _ -> True; _ -> False }


consView :: Loc -> Pat -> Pat -> Pat
consView s c rest = PView s [(unconsOf s, PCon (Ref "Maybe" Nothing "Just") [PTup [c, rest]])]


nilView :: Loc -> Pat
nilView s = PView s [(unconsOf s, PCon (Ref "Maybe" Nothing "Nothing") [])]


-- | The patterns of one column: where one of them looks at the first character, "" becomes the other answer of the same
-- test, at every depth, so that the rows together are seen to be complete.
alignStrings :: Monad m => m Loc -> [Pat] -> m [Pat]
alignStrings fresh = column
  where
    column ps
      | any isView ps = mapM (\case { PStr "" -> nilView <$> fresh; p -> pure p }) ps >>= inside
      | otherwise = inside ps
    isView p = case bare p of { PView _ ((e, _) : _) -> isUncons e; _ -> False }

    -- the same place inside all patterns with the same constructor is a column again
    inside ps = do
      let keys = map (shape . bare) ps
      new <- forM (Set.toList (Set.fromList [ k | Just (k, _) <- keys ])) $ \k -> do
        let rows = [ (i, as) | (i, Just (k', as)) <- zip [0 :: Int ..] keys, k' == k ]
        cols <- mapM column (transpose (map snd rows))
        pure (zip (map fst rows) (transpose cols))
      let args = Map.fromList (concat new)
      pure [ maybe p (rebuild p) (Map.lookup i args) | (i, p) <- zip [0 ..] ps ]

    shape = \case
      PCon r as | not (null as) -> Just ("con " ++ refHome r ++ "." ++ refName r ++ show (length as), as)
      PTup as | not (null as) -> Just ("tuple" ++ show (length as), as)
      PLst as | not (null as) -> Just ("list" ++ show (length as), as)
      PCons a b -> Just ("cons", [a, b])
      PView _ [(e, q)] | isUncons e -> Just ("uncons", [q])
      _ -> Nothing
    rebuild p as = case (p, as) of
      (PAs q l, _) -> PAs (rebuild q as) l
      (PCon r _, _) -> PCon r as
      (PTup _, _) -> PTup as
      (PLst _, _) -> PLst as
      (PCons _ _, [x, y]) -> PCons x y
      (PView l [(e, _)], [q]) -> PView l [(e, q)]
      _ -> p


bare :: Pat -> Pat
bare = \case { PAs p _ -> bare p; p -> p }



-- EARLIER AND LATER ROWS (patterns without tests)


overlap :: Pat -> Pat -> Bool
overlap a b = case (a, b) of
  (PAs p _, q) -> overlap p q
  (p, PAs q _) -> overlap p q
  (PVar _, _) -> True
  (_, PVar _) -> True
  (PWild, _) -> True
  (_, PWild) -> True
  (PView _ _, _) -> True
  (_, PView _ _) -> True
  (PCon r ps, PCon s qs) -> refName r == refName s && refHome r == refHome s && and (zipWith overlap ps qs)
  (PTup ps, PTup qs) -> and (zipWith overlap ps qs)
  (PLst [], PCons _ _) -> False
  (PCons _ _, PLst []) -> False
  (PLst ps, PLst qs) -> length ps == length qs && and (zipWith overlap ps qs)
  (PCons p ps, PCons q qs) -> overlap p q && overlap ps qs
  (PCons p ps, PLst (q : qs)) -> overlap p q && overlap ps (PLst qs)
  (PLst (q : qs), PCons p ps) -> overlap p q && overlap ps (PLst qs)
  (PHole _, _) -> True
  (_, PHole _) -> True
  _ -> a == b


-- | The first pattern with its variables, as deep as the second one looks.
meet :: Pat -> Pat -> Pat
meet a b = case (a, b) of
  (PWild, q) -> plain q
  (PVar v, q) -> case plain q of { PWild -> PVar v; PVar _ -> PVar v; PAs q' _ -> PAs q' v; q' -> PAs q' v }
  (PAs p v, q) -> PAs (meet p q) v
  (p, PAs q _) -> meet p q
  (PCon r ps, PCon _ qs) | length ps == length qs -> PCon r (zipWith meet ps qs)
  (PTup ps, PTup qs) | length ps == length qs -> PTup (zipWith meet ps qs)
  (PLst ps, PLst qs) | length ps == length qs -> PLst (zipWith meet ps qs)
  (PCons p ps, PCons q qs) -> PCons (meet p q) (meet ps qs)
  (p, _) -> p
  where
    -- the second one's names are kept: its row uses them after the first one's guard has failed
    plain = mapP (\case { PView v _ -> PVar v; p -> p })


-- | When `later` matches whatever `now` matches: its variables, in terms of the variables of `now`.
align :: Exp -> Pat -> Pat -> Map.Map Int Exp -> Maybe (Map.Map Int Exp)
align subject later now s = case (later, now) of
  (PVar v, _) -> Just (Map.insert (locId v) subject s)
  (PWild, _) -> Just s
  (PAs p v, _) -> align subject p now (Map.insert (locId v) subject s)
  (_, PAs p _) -> align subject later p s
  (PCon r ps, PCon r' qs) | refName r == refName r', refHome r == refHome r' -> parts ps qs
  (PTup ps, PTup qs) | length ps == length qs -> parts ps qs
  (PLst ps, PLst qs) | length ps == length qs -> parts ps qs
  (PCons p ps, PCons q qs) -> parts [p, ps] [q, qs]
  (PNum a, PNum b) | a == b -> Just s
  (PStr a, PStr b) | a == b -> Just s
  (PChr a, PChr b) | a == b -> Just s
  _ -> Nothing
  where
    parts ps qs = foldM (\acc (p, q) -> inner p q acc) s (zip ps qs)
    -- below the top a part has a name only when `now` gave it one
    inner p q acc = case (p, q) of
      (PWild, _) -> Just acc
      (PVar _, PVar w) -> align (Local w) p q acc
      (PVar _, PAs _ w) -> align (Local w) p q acc
      (PVar _, _) -> Nothing
      (PAs _ _, PVar w) -> align (Local w) p q acc
      (PAs _ _, PAs _ w) -> align (Local w) p q acc
      (PAs _ _, _) -> Nothing
      _ -> align (Tup []) p q acc


-- | `now`, with a name for every part that a later row names: for each such part the name to use if it has none.
-- The places are visited in a fixed order; `names` is a supply.
nameParts :: [Loc] -> Pat -> [Pat] -> (Pat, [Loc])
nameParts = \supply now later -> let (p, rest) = top supply now later in (p, rest)
  where
    -- the whole has a name already: the subject
    top ns now later = case now of
      PAs p l -> let (p', r) = top ns p (map bare later) in (PAs p' l, r)
      _ -> below ns now (map bare later)
    go ns now later = case now of
      PVar _ -> (now, ns)
      PAs p l -> let (p', r) = below ns p (map bare later) in (PAs p' l, r)
      _ | any named later -> case ns of
            n : r -> case now of
              PWild -> (PVar n, r)
              _ -> let (p', r') = below r now (map bare later) in (PAs p' n, r')
            [] -> (now, [])
        | otherwise -> below ns now later
    below ns now later = case now of
      PCon r ps -> args (PCon r) ns ps [ qs | PCon r' qs <- later, refName r' == refName r, length qs == length ps ]
      PTup ps -> args PTup ns ps [ qs | PTup qs <- later, length qs == length ps ]
      PLst ps -> args PLst ns ps [ qs | PLst qs <- later, length qs == length ps ]
      PCons a b -> args (\case { [x, y] -> PCons x y; _ -> now }) ns [a, b] [ [c, d] | PCons c d <- later ]
      _ -> (now, ns)
    args con ns ps rows =
      let step (done, s) (p, col) = let (p', s') = go s p col in (done ++ [p'], s')
          (ps', r) = foldl step ([], ns) (zip ps (if null rows then map (const []) ps else transpose rows))
      in (con ps', r)
    named = \case { PVar _ -> True; PAs _ _ -> True; _ -> False }
