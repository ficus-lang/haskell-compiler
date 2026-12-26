{-# LANGUAGE LambdaCase #-}
-- | Exhaustiveness and redundancy of Firmiana patterns (Maranget's usefulness). Elm rejects both a missing and an
-- unreachable branch, so the rules must know when to add or drop one.
module T5.Exhaust (Siblings, exhaustive, irrefutable, useful) where

import Data.Maybe (mapMaybe)
import qualified Data.Set as Set

import T5.Fmn


-- | All constructors of a constructor's type, with their arities. Nothing for an unknown constructor.
type Siblings = Ref -> Maybe [(Ref, Int)]


data Head = HCon Ref Int | HNil | HCons | HTup Int | HLit String
  deriving (Eq, Ord)


-- | Head constructor and arguments, or Nothing for a pattern that matches anything.
view :: Pat -> Maybe (Head, [Pat])
view = \case
  PVar _ -> Nothing
  PWild -> Nothing
  PAs p _ -> view p
  PCon r ps -> Just (HCon (key r) (length ps), ps)
  PTup ps -> Just (HTup (length ps), ps)
  PLst [] -> Just (HNil, [])
  PLst (p : ps) -> Just (HCons, [p, PLst ps])
  PCons a b -> Just (HCons, [a, b])
  PNum s -> Just (HLit s, [])
  PStr s -> Just (HLit (show s), [])
  PChr c -> Just (HLit (show c), [])
  PView l _ -> Just (HLit ("view " ++ show (locId l)), [])
  PHole _ -> Nothing


key :: Ref -> Ref
key r = r { refQual = Nothing }


arity :: Head -> Int
arity = \case { HCon _ n -> n; HCons -> 2; HTup n -> n; _ -> 0 }


-- | Is there a value that the row matches and no row of the matrix does?
useful :: Siblings -> [[Pat]] -> [Pat] -> Bool
useful sib = go
  where
    go rows [] = null rows
    go rows (q : qs) = case view q of
      Just (h, args) -> go (mapMaybe (specialize h) rows) (args ++ qs)
      Nothing ->
        let heads = Set.toList (Set.fromList [ h | p : _ <- rows, Just (h, _) <- [view p] ])
        in case complete heads of
          Just hs -> any (\h -> go (mapMaybe (specialize h) rows) (replicate (arity h) PWild ++ qs)) hs
          Nothing -> go [ ps | p : ps <- rows, Nothing <- [fmap fst (view p)] ] qs

    specialize h = \case
      p : ps -> case view p of
        Nothing -> Just (replicate (arity h) PWild ++ ps)
        Just (h', args) | h == h' -> Just (args ++ ps)
                        | otherwise -> Nothing
      [] -> Nothing

    complete heads = case heads of
      HTup n : _ -> Just [HTup n]
      h : _ | h `elem` [HNil, HCons] -> if length heads == 2 then Just heads else Nothing
      HCon r _ : _ -> case sib r of
        Just all' | length all' == length heads -> Just heads
        _ -> Nothing
      _ -> Nothing


exhaustive :: Siblings -> [[Pat]] -> Bool
exhaustive sib rows = case rows of
  [] -> False
  r : _ -> not (useful sib rows (map (const PWild) r))


irrefutable :: Siblings -> Pat -> Bool
irrefutable sib p = exhaustive sib [[p]]
