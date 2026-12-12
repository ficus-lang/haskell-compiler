{-# LANGUAGE LambdaCase #-}
-- | GHC generalises a local function without a signature (`number k = show k`), and then the types inside say only that
-- there is some `a`. The rules go by the type, so an `a` that is the same type at every use of the function is replaced
-- by that type. A local function that is used at two types stays as it is.
module T5.Settle (settle) where

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import T5.Front
import T5.Monads
import T5.Project
import T5.Types


settle :: Project -> HMod -> HMod
settle p m
  | Map.null solved = m
  | otherwise = m { hmHie = h { hieIds = Map.map (map (\i -> i { idTy = go <$> idTy i })) (hieIds h), hieTys = Map.map (map go) (hieTys h) } }
  where
    h = hmHie m
    go = replace solved
    solved = solve (Map.fromListWith Map.union
      [ (v, Map.singleton (tyKey (deepExpand p t)) t)
      | (pos, is) <- Map.toList (hieIds h), i <- is, Nothing <- [nrMod (idName i)], Just poly@(TyForall _ _) <- [idTy i]
      , inst : _ <- [Map.findWithDefault [] pos (hieTys h)], not (isForall inst)
      , let own = quantified poly
      , (v, t) <- [ (Map.findWithDefault w (nrKey (idName i), w) inside, u) | (w, u) <- Map.toList (instantiate p poly inst), w `Set.member` own ], not (isVar v t) ])
    -- HIE files share types that differ only in the names of their variables, so that the variables of a function's
    -- type may be those of another function; where the function is defined, its type has the variables of its body
    inside = Map.fromList
      [ ((nrKey (idName i), v), nrKey w)
      | is <- Map.elems (hieIds h), i <- is, Just mono <- [idTy i], not (isForall mono), Just poly <- [Map.lookup (nrKey (idName i)) polys]
      , (v, TyVar w) <- Map.toList (instantiate p poly mono), v `Set.member` quantified poly ]
    polys = Map.fromList [ (nrKey (idName i), poly) | is <- Map.elems (hieIds h), i <- is, Nothing <- [nrMod (idName i)], Just poly@(TyForall _ _) <- [idTy i] ]
    isForall = \case { TyForall _ _ -> True; _ -> False }
    isVar v = \case { TyVar w -> nrKey w == v; _ -> False }

    -- one type at a time goes into the others, until nothing changes
    solve uses =
      let one = Map.mapMaybe (\ts -> case Map.elems ts of { [t] -> Just t; _ -> Nothing }) uses
          -- a type that mentions a variable still to be settled waits for it
          ready = Map.filter (Set.null . Set.intersection (Map.keysSet uses) . variables) one
      in if Map.null ready then Map.empty else
           Map.union ready (solve (Map.mapMaybeWithKey (rest ready) uses))
    rest ready v ts
      | v `Map.member` ready = Nothing
      | otherwise = Just (Map.fromList [ (tyKey (deepExpand p u), u) | t <- Map.elems ts, let u = replace ready t, not (isVar v u) ])


quantified :: Ty -> Set.Set Int
quantified = \case
  TyForall v t -> Set.insert (nrKey v) (quantified t)
  TyQual _ t -> quantified t
  _ -> Set.empty


variables :: Ty -> Set.Set Int
variables = \case
  TyVar v -> Set.singleton (nrKey v)
  TyCon _ as -> Set.unions (map variables as)
  TyApp f as -> Set.unions (variables f : map variables as)
  TyFun a b -> Set.union (variables a) (variables b)
  TyForall v t -> Set.delete (nrKey v) (variables t)
  TyQual c t -> Set.union (variables c) (variables t)
  _ -> Set.empty


replace :: Map.Map Int Ty -> Ty -> Ty
replace s = go
  where
    go t = case t of
      TyVar v -> Map.findWithDefault t (nrKey v) s
      TyCon c as -> TyCon c (map go as)
      TyApp f as -> case (go f, map go as) of
        (TyCon c xs, ys) -> TyCon c (xs ++ ys)
        (TyApp g xs, ys) -> TyApp g (xs ++ ys)
        (g, ys) -> TyApp g ys
      TyFun a b -> TyFun (go a) (go b)
      TyForall v u | Map.member (nrKey v) s -> go u
                   | otherwise -> TyForall v (go u)
      TyQual c u -> TyQual (go c) (go u)
      _ -> t


-- | What the variables of a type stand for in an instance of it, by their keys.
instantiate :: Project -> Ty -> Ty -> Map.Map Int Ty
instantiate p = go
  where
    go poly inst = case (poly, inst) of
      (TyForall _ a, _) -> go a inst
      (TyQual _ a, _) -> go a inst
      (_, TyQual _ b) -> go poly b
      (TyVar v, t) -> Map.singleton (nrKey v) t
      (TyApp f as, t) -> case expand p t of
        TyCon c xs | n <- length xs - length as, n >= 0 -> Map.union (go f (TyCon c (take n xs))) (Map.unions (zipWith go as (drop n xs)))
        TyApp g xs | n <- length xs - length as, n >= 0 -> Map.union (go f (if n == 0 then g else TyApp g (take n xs))) (Map.unions (zipWith go as (drop n xs)))
        _ -> Map.empty
      (TyFun a b, TyFun c d) -> Map.union (go a c) (go b d)
      (TyCon c as, TyCon d bs)
        | nrOcc c == nrOcc d, length as == length bs -> Map.unions (zipWith go as bs)
        | poly' <- expand p poly, inst' <- expand p inst, (poly', inst') /= (poly, inst) -> go poly' inst'
      (TyFun {}, TyCon {}) | inst' <- expand p inst, inst' /= inst -> go poly inst'
      (TyCon {}, TyFun {}) | poly' <- expand p poly, poly' /= poly -> go poly' inst
      _ -> Map.empty
