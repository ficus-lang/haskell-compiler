{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.Free
  ( captures
  , patVars
  , patBinders
  , freeVars
  , refClass
  )
  where


-- Ficus, stage (iv): free variables of Mono expressions, shared by the C generator and the Rc pass.


import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Ficus.Mono.Class
import Ficus.Mono.Ir
import Ficus.Mono.Layout (nptrOf)


-- | does a value of this class hold counted references (the class is a reference or a struct with a reference component)?
refClass :: Class -> Bool
refClass c = nptrOf [c] > 0


-- CAPTURED VARIABLES OF LIFTED FUNCTIONS


-- the local variables a lifted clone uses from its owner, directly or through the lifted clones it calls
captures :: [MDef] -> Map.Map CloneId [(String, Class)]
captures clones =
  rounds start (Map.keysSet start)
  where
    -- T5-E2: what depends on a body only is read once (it was read again in every round of the fixed point: the program's size times the
    -- number of rounds, and `captures` is asked for about twenty times in a compile), and a round looks only at the clones that refer
    -- to a clone that changed in the round before: for the others the round gives what they have (their inputs are the same as in the
    -- round before, and what that round added is in their set). The rounds themselves are as before (all the clones of a round read
    -- the sets of the round before), so the sets, and the class that a name gets, are the same.
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    -- per clone: the variables used in its body, the variables bound in it or by its parameters, the clones it refers to (not itself)
    facts = Map.mapWithKey (\c d ->
      let (used, bound) = maybe (Map.empty, Set.empty) locals (mdBody d)
          own = Set.union bound (Set.fromList (map fst (mdParams d)))
      in (used, own, [ r | r <- maybe [] exprRefs (mdBody d), r /= c ])) byId
    freeOf c = case Map.lookup c facts of
      Just (used, own, _) -> Map.filterWithKey (\k _ -> not (Set.member k own)) used
      Nothing -> Map.empty
    start = Map.fromList [ (mdClone d, if mdLifted d == Nothing then Map.empty else freeOf (mdClone d)) | d <- clones ]
    -- who refers to a clone
    users = Map.fromListWith (++) [ (r, [c]) | (c, (_, _, rs)) <- Map.toList facts, r <- rs ]
    rounds m dirty
      | Set.null dirty = Map.map Map.toList m
      | otherwise =
          let grown = Map.mapWithKey (\c cur -> if Set.member c dirty then grow m c cur else cur) m
              changed = Set.fromList [ c | c <- Set.toList dirty, Map.lookup c grown /= Map.lookup c m ]
          in rounds grown (Set.fromList (concatMap (\c -> Map.findWithDefault [] c users) (Set.toList changed)))
    grow m c cur =
      case Map.lookup c facts of
        Nothing -> cur
        Just (_, own, rs) ->
          let viaCallees = Map.unions [ Map.filterWithKey (\k _ -> not (Set.member k own)) (Map.findWithDefault Map.empty r m) | r <- rs ]
          in Map.union cur viaCallees
    locals :: MExpr -> (Map.Map String Class, Set.Set String)
    locals e =
      let here = case mNode e of
            MLocal n -> (Map.singleton n (mRep e), Set.empty)
            MLetVal n _ _ -> (Map.empty, Set.singleton n)
            MCase _ bs -> (Map.empty, Set.fromList (concatMap (patVars . fst) bs))
            _ -> (Map.empty, Set.empty)
          below = map locals (children e)
      in (Map.unions (fst here : map fst below), Set.unions (snd here : map snd below))



-- the variables a pattern binds
patVars :: MPat -> [String]
patVars (MPat _ n) =
  case n of
    PVar v -> [v]
    PCtor _ _ ps -> concatMap patVars ps
    PTuple ps -> concatMap patVars ps
    PCons a b -> patVars a ++ patVars b
    PAlias p v -> v : patVars p
    PRecord fs -> [ v | (_, v, _) <- fs ]
    _ -> []





-- | the variables a pattern binds, with their classes
patBinders :: MPat -> [(String, Class)]
patBinders (MPat c n) =
  case n of
    PVar v -> [(v, c)]
    PCtor _ _ ps -> concatMap patBinders ps
    PTuple ps -> concatMap patBinders ps
    PCons a b -> patBinders a ++ patBinders b
    PAlias p v -> (v, c) : patBinders p
    PRecord fs -> [ (v, fc) | (_, v, fc) <- fs ]
    _ -> []


-- | the local variables an expression uses, with their classes: the variables it names, and the captured variables of every lifted
-- clone it refers to (a call of a lifted function passes them, a closure of it stores them). `caps` is the result of `captures`.
freeVars :: Map.Map CloneId [(String, Class)] -> MExpr -> Map.Map String Class
freeVars caps = go
  where
    go e =
      case mNode e of
        MLocal n -> Map.singleton n (mRep e)
        MGlobal c -> Map.fromList (Map.findWithDefault [] c caps)
        MLetVal n v b -> Map.union (go v) (Map.delete n (go b))
        MCase s bs -> Map.unions (go s : [ foldr (Map.delete . fst) (go b) (patBinders p) | (p, b) <- bs ])
        MLam ps b -> foldr (Map.delete . fst) (go b) ps
        _ -> Map.unions (map go (children e))
