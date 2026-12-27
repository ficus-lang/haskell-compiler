{-# OPTIONS_GHC -Wall #-}
-- CS-9: the captured variables of the lifted functions (Firmiana.Mono.Free gives the names of this module to the passes).
--
-- `captures` is asked for some twenty times in a compile, each time of the whole program (35 000 clones in the compiler's own source, 25 000
-- of them lifted). Each body is read once, only the references to lifted clones count, and the sets are found callees first.
module Firmiana.Mono.Captured
  ( captures
  , patVars
  , refsTo
  , usedAndBound
  )
  where


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Ir


-- | the local variables a lifted clone uses from its owner, directly or through the lifted clones it calls; a clone that captures
-- nothing has the empty list
captures :: [MDef] -> Map.Map CloneId [(String, Class)]
captures clones =
  Map.fromDistinctAscList [ (c, maybe [] Map.toList (Map.lookup c found)) | d <- sorted, let c = mdClone d ]
  where
    sorted = List.sortBy (\a b -> compare (mdClone a) (mdClone b)) clones
    lifted = Set.fromDistinctAscList [ mdClone d | d <- sorted, mdLifted d /= Nothing ]
    few = closure [ nodeOf (`Set.member` lifted) d | d <- sorted, mdLifted d /= Nothing ]
    -- a clone that is not lifted captures nothing when the program is right; if one does, all the references matter
    found = if any leaks clones then closure (map (nodeOf (const True)) sorted) else few
    leaks d =
      case mdBody d of
        Just b | mdLifted d == Nothing ->
          let held = [ x | r <- refsTo (`Map.member` few) b, Just x <- [Map.lookup r few] ]
          in not (null held) && not (Map.null (unbound b (List.foldl' (\m (n, _) -> Map.delete n m) (Map.unions held) (mdParams d))))
        _ -> False


-- | a clone in the search: what it uses and does not bind (a lifted one), what it binds, and the clones it refers to
data Node = Node CloneId (Map.Map String Class) (Set.Set String) [CloneId]


nodeOf :: (CloneId -> Bool) -> MDef -> Node
nodeOf wanted d =
  let c = mdClone d
      Seen used own refs = maybe id look (mdBody d) (Seen Map.empty (Set.fromList (map fst (mdParams d))) [])
      free = if mdLifted d == Nothing then Map.empty else Map.filterWithKey (\k _ -> not (Set.member k own)) used
  in Node c free own (filter (\r -> r /= c && wanted r) refs)


data Seen = Seen !(Map.Map String Class) !(Set.Set String) ![CloneId]


-- what a body uses, binds and refers to. A use of a variable that is already bound is not kept: `nodeOf` would leave it out
look :: MExpr -> Seen -> Seen
look e seen@(Seen used bound refs) =
  let here = case mNode e of
        MLocal n | Set.member n bound -> seen
                 | otherwise -> Seen (Map.insertWith (\_ old -> old) n (mRep e) used) bound refs
        MGlobal c -> Seen used bound (c : refs)
        MLetVal n _ _ -> Seen used (Set.insert n bound) refs
        MCase _ bs -> Seen used (List.foldl' (flip Set.insert) bound (concatMap (patVars . fst) bs)) refs
        _ -> seen
  in List.foldl' (flip look) here (children e)


-- | the variables that an expression does not bind anywhere
unbound :: MExpr -> Map.Map String Class -> Map.Map String Class
unbound e names =
  if Map.null names then names else
  let here = case mNode e of
        MLetVal n _ _ -> Map.delete n names
        MCase _ bs -> List.foldl' (flip Map.delete) names (concatMap (patVars . fst) bs)
        _ -> names
  in List.foldl' (flip unbound) here (children e)


-- | the least sets with what a clone uses and does not bind and what the clones it refers to have and it does not bind; the clones with
-- an empty set are left out. A sweep goes from the last clone to the first, because a lifted clone comes after its owner; it looks at a
-- clone when one that it refers to has grown since it was looked at. The nodes are in the order of their clones. The variable of a name has one class, so the order does not matter
closure :: [Node] -> Map.Map CloneId (Map.Map String Class)
closure nodes =
  sweep True Set.empty (Map.fromDistinctAscList [ (c, free) | Node c free _ _ <- nodes, not (Map.null free) ])
  where
    -- the ones that refer to something, from the last
    order = reverse [ n | n@(Node _ _ _ (_ : _)) <- nodes ]
    sweep first before full =
      let (full', grown) = List.foldl' (visit first before) (full, Set.empty) order
      in if Set.null grown then full' else sweep False grown full'
    visit first before (full, grown) (Node c _ own refs) =
      if not (first || any (\r -> Set.member r grown || (r < c && Set.member r before)) refs) then (full, grown) else
      case [ x | r <- refs, Just x <- [Map.lookup r full] ] of
        [] -> (full, grown)
        callees ->
          let have = Map.findWithDefault Map.empty c full
              new = Map.union have (Map.filterWithKey (\k _ -> not (Set.member k own)) (Map.unions callees))
          in if Map.size new == Map.size have then (full, grown) else (Map.insert c new full, Set.insert c grown)


-- | the clones an expression refers to, those that `wanted` takes, in the order of `exprRefs`
refsTo :: (CloneId -> Bool) -> MExpr -> [CloneId]
refsTo wanted e0 = go e0 []
  where
    go e acc =
      case mNode e of
        MGlobal c -> if wanted c then c : acc else acc
        _ -> foldr go acc (children e)


-- | the variables an expression uses (the class of the first use) and the variables it binds, in one walk (T5-E3: for CapsInc)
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


-- | the variables a pattern binds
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
