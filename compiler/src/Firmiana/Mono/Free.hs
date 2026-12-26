{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.Free
  ( captures
  , patVars
  , patBinders
  , freeVars
  , refClass
  , usedAndBound
  )
  where


-- Firmiana, stage (iv): free variables of Mono expressions, shared by the C generator and the Rc pass.


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (nptrOf)


-- | does a value of this class hold counted references (the class is a reference or a struct with a reference component)?
refClass :: Class -> Bool
refClass c = nptrOf [c] > 0


-- CAPTURED VARIABLES OF LIFTED FUNCTIONS


-- the local variables a lifted clone uses from its owner, directly or through the lifted clones it calls
captures :: [MDef] -> Map.Map CloneId [(String, Class)]
captures clones =
  rounds start (Map.keysSet start) startOwn
  where
    -- T5-E2: a body is read once for what it refers to, and for its variables only when they are needed: for a lifted clone (its own
    -- captures) and for a clone that has a callee with captures (they are the callee's, without what this body binds). It was read
    -- again in every round of the fixed point for every clone, and `captures` is asked for about twenty times in a compile. A round
    -- looks only at the clones that refer to a clone that changed in the round before: for the others the round gives what they have
    -- (their inputs are the same as in the round before, and what that round added is in their set). The rounds themselves are as
    -- before (all the clones of a round read the sets of the round before), so the sets, and the class that a name gets, are the same.
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    refsOf = Map.mapWithKey (\c d -> [ r | r <- maybe [] exprRefs (mdBody d), r /= c ]) byId
    -- the variables that a body or its parameters bind
    ownOf d = Set.union (maybe Set.empty (snd . locals) (mdBody d)) (Set.fromList (map fst (mdParams d)))
    -- the lifted clones: what the body uses and does not bind; their own sets are kept
    lifted = [ (mdClone d, (Map.filterWithKey (\k _ -> not (Set.member k own)) used, own))
             | d <- clones, mdLifted d /= Nothing
             , let (used, bound) = maybe (Map.empty, Set.empty) locals (mdBody d)
             , let own = Set.union bound (Set.fromList (map fst (mdParams d))) ]
    start = Map.union (Map.fromList [ (c, u) | (c, (u, _)) <- lifted ]) (Map.map (const Map.empty) byId)
    startOwn = Map.fromList [ (c, o) | (c, (_, o)) <- lifted ]
    -- who refers to a clone
    users = Map.fromListWith (++) [ (r, [c]) | (c, rs) <- Map.toList refsOf, r <- rs ]
    rounds m dirty owns
      | Set.null dirty = Map.map Map.toList m
      | otherwise =
          let (grown, owns', changed) = List.foldl' (visit m) (m, owns, []) (Set.toList dirty)
          in rounds grown (Set.fromList (concatMap (\c -> Map.findWithDefault [] c users) changed)) owns'
    visit m (grown, owns, changed) c =
      case [ x | r <- Map.findWithDefault [] c refsOf, Just x <- [Map.lookup r m], not (Map.null x) ] of
        [] -> (grown, owns, changed)
        callees ->
          let (own, owns') = case Map.lookup c owns of
                Just o -> (o, owns)
                Nothing -> let o = maybe Set.empty ownOf (Map.lookup c byId) in (o, Map.insert c o owns)
              cur = Map.findWithDefault Map.empty c m
              new = Map.union cur (Map.unions [ Map.filterWithKey (\k _ -> not (Set.member k own)) x | x <- callees ])
          in if Map.size new == Map.size cur then (grown, owns', changed) else (Map.insert c new grown, owns', c : changed)
    locals = usedAndBound



-- | the variables an expression uses (the class of the first use) and the variables it binds, in one walk (T5-E3: top level, for CapsInc)
usedAndBound :: MExpr -> (Map.Map String Class, Set.Set String)
usedAndBound e0 = go e0 (Map.empty, Set.empty)
  where
    go e (used, bound) =
      let here = case mNode e of
            MLocal n -> (Map.insertWith (\_ old -> old) n (mRep e) used, bound)
            MLetVal n _ _ -> (used, Set.insert n bound)
            MCase _ bs -> (used, List.foldl' (flip Set.insert) bound (concatMap (patVars . fst) bs))
            _ -> (used, bound)
      in List.foldl' (flip go) here (children e)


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
