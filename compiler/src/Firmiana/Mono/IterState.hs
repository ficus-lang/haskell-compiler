{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.IterState
  ( iterStateProgram
  , stateProgramWith
  , reclassLocals
  , mapNode
  , rebuildFrom
  )
  where

-- Firmiana ITER-b (docs/ITER-DESIGN.md section 3, "the loop carries s, a struct by value"): the state and the accumulator of a fused loop
-- unboxed.
--
-- The loops of module `Iter` (`foldlHelp`, `nthHelp`, ...) are polymorphic in the state `s` and the accumulator `b`, so a record or tuple
-- is a box (class ref) in their parameters and result. After Known (K1 to K3) and Inline, a specialized loop is called with a struct
-- and calls itself with a struct: every step boxes it for the call and opens the box again. Here such a parameter gets the struct class.
--
-- In a recursive Known clone (id >= base) of module `Iter`:
--   * a call that is an argument (of a call, a constructor, a tuple or record) and has class ref while its callee returns a struct gets
--     the struct class (the generator converts an argument either way; this saves a box and its opening);
--   * a parameter `p` of class ref is changed to the struct class C when the clone is referred to only as the head of saturated calls,
--     every call of the clone by itself passes a C at that position and no call passes a struct of another class (a call from outside
--     that passes a box: the generator opens it, once), and every use of `p` is an argument (as above), the scrutinee of a `case` whose
--     patterns all have class C, or the result (the accumulator at `Stop`);
--   * when `p` is the result, the clone's result class becomes C too: every leaf of the body is then `p`, a call of the clone itself or a
--     C; a caller's `case f .. of r -> ..` at C (Known's opening of the box) takes the struct directly; other callers convert.
-- Runs between Inline and Unbox, only with `--rc`; off with FIRMIANA_NO_ITERFUSE=1 and in programs without a clone of module `Iter`.

import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Set as Set

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.KnownIter (isIterModule, iterFuseOn)


-- | the program with the state parameters unboxed, and the counters (for FIRMIANA_KNOWN_STATS; empty when nothing changed)
iterStateProgram :: Int -> MProgram -> (MProgram, [(String, Int)])
iterStateProgram base prog
  | not (iterFuseOn ()) || not (any (isIterModule . mdName) (mpClones prog)) = (prog, [])
  | otherwise = stateProgramWith (isIterModule . mdName) "iter-state" base prog


-- | the rule above for the Known clones that satisfy `inHost` (PERF-recabi: Firmiana.Mono.RecAbi uses it for the loops outside module
-- `Iter`); the counters are named with the prefix
stateProgramWith :: (MDef -> Bool) -> String -> Int -> MProgram -> (MProgram, [(String, Int)])
stateProgramWith inHost prefix base prog
  | Map.null changes && nArgs == 0 = (prog, [])
  | otherwise = (prog { mpClones = map (openResults . apply) clones }, stats)
  where
    clones0 = mpClones prog
    results0 = Map.fromList [ (mdClone d, mdResult d) | d <- clones0, mdKind d == Function ]
    hosts = Set.fromList [ mdClone d | d <- clones0, isHost d ]
    isHost d = let CloneId n = mdClone d in n >= base && mdKind d == Function && inHost d && isJust (mdBody d)
    -- step 1: call arguments at their callee's struct result class
    (clones, nArgs) = let xs = [ if Set.member (mdClone d) hosts then argClasses results0 d else (d, 0) | d <- clones0 ] in (map fst xs, sum (map snd xs))
    calls = Map.fromListWith (++) [ (c, [(mdClone d, as)]) | d <- clones, Just b <- [mdBody d], (c, as) <- callsIn b ]
    refs = Map.fromListWith (+) [ (r, 1 :: Int) | d <- clones, r <- maybe [] exprRefs (mdBody d) ++ mdNeeds d ]
    roots = Set.fromList (maybe [] pure (mpMain prog) ++ Map.elems (mpMembers prog))
    changes = Map.fromList [ (mdClone d, ch) | d <- clones, Just ch <- [candidates d] ]
    newResult = Map.fromList [ (c, r) | (c, (_, Just r)) <- Map.toList changes ]
    stats = [ (prefix ++ "-args", nArgs) | nArgs > 0 ] ++ [ (prefix ++ "-params", n) | let n = sum [ length ps | (ps, _) <- Map.elems changes ], n > 0 ]
            ++ [ (prefix ++ "-results", Map.size newResult) | not (Map.null newResult) ]
    candidates d
      | not (Set.member (mdClone d) hosts) || Set.member (mdClone d) roots = Nothing
      | Just b <- mdBody d, mdClone d `elem` exprRefs b =
          let cs = Map.findWithDefault [] (mdClone d) calls
              arity = length (mdParams d)
              ps = [ (i, c, tl) | length cs == Map.findWithDefault 0 (mdClone d) refs, all ((== arity) . length . snd) cs
                                , (i, (p, CRef)) <- zip [0 ..] (mdParams d), Just c <- [structOf d cs i], Just tl <- [usesOk p c b] ]
              -- a parameter that is the result: one only, and the result is a box whose every leaf allows it
              results = [ c | (_, c, True) <- ps ]
              res = case results of
                      [c] | mdResult d == CRef, all (leafOk (mdClone d) [ fst (mdParams d !! i) | (i, c', _) <- ps, c' == c ] c) (leaves b) -> Just c
                      _ -> Nothing
              ps' = [ (i, c) | (i, c, tl) <- ps, not tl || isJust res ]
          in if null ps' then Nothing else Just (ps', res)
      | otherwise = Nothing
    leafOk self vs c l =
      case mNode l of
        MLocal v -> v `elem` vs || mRep l == c
        MCall h _ | MGlobal g <- mNode h, g == self -> True
        _ -> mRep l == c
    -- the struct class that the self calls pass at position i (all the same), when no call passes another struct
    structOf d cs i =
      let self = [ mRep (as !! i) | (from, as) <- cs, from == mdClone d ]
          structs = [ c | (_, as) <- cs, let c = mRep (as !! i), isStruct c ]
      in case self of
           c : rest | isStruct c, all (== c) rest, all (== c) structs -> Just c
           _ -> Nothing
    apply d =
      case Map.lookup (mdClone d) changes of
        Nothing -> d
        Just (ps, res) ->
          let newCls = Map.fromList [ (fst (mdParams d !! i), c) | (i, c) <- ps ]
              body1 = fmap (dropAliases newCls . reclassLocals newCls) (mdBody d)
          in d { mdParams = [ (p, Map.findWithDefault c p newCls) | (p, c) <- mdParams d ]
               , mdResult = maybe (mdResult d) id res
               , mdBody = maybe body1 (\c -> fmap (spine (mdClone d) c) body1) res }
    -- a caller's opening of the box of a call whose result is now the struct
    openResults d = d { mdBody = fmap goO (mdBody d) }
      where
        goO e =
          case mNode e of
            MCase s [(q, b)] | MCall h _ <- mNode s, MGlobal g <- mNode h, Just c <- Map.lookup g newResult, mRep s == CRef, mpRep q == c
                             , PVar _ <- mpNode q -> e { mNode = MCase (s { mRep = c, mNode = mapNode goO (mNode s) }) [(q, goO b)] }
            _ -> e { mNode = mapNode goO (mNode e) }


isStruct :: Class -> Bool
isStruct c = case c of { CStruct _ -> True; _ -> False }


-- the expressions that give the result (through lets, cases, ifs and sequences)
leaves :: MExpr -> [MExpr]
leaves e =
  case mNode e of
    MLetVal _ _ b -> leaves b
    MSeq _ b -> leaves b
    MCase _ bs -> concatMap (leaves . snd) bs
    MIf arms el -> concatMap (leaves . snd) arms ++ leaves el
    _ -> [e]


-- the result path (lets, cases, ifs, sequences) and the calls of the clone itself on it at the new result class
spine :: CloneId -> Class -> MExpr -> MExpr
spine self c = go
  where
    go e =
      case mNode e of
        MLetVal n v b -> e { mRep = c, mNode = MLetVal n v (go b) }
        MSeq a b -> e { mRep = c, mNode = MSeq a (go b) }
        MCase s bs -> e { mRep = c, mNode = MCase s [ (q, go b) | (q, b) <- bs ] }
        MIf arms el -> e { mRep = c, mNode = MIf [ (x, go b) | (x, b) <- arms ] (go el) }
        MCall h _ | MGlobal g <- mNode h, g == self -> e { mRep = c }
        _ -> e


-- step 1 in one clone: an argument that is a call of a clone returning a struct, at class ref, gets the struct class
argClasses :: Map.Map CloneId Class -> MDef -> (MDef, Int)
argClasses results d =
  case mdBody d of
    Nothing -> (d, 0)
    Just b -> let (b', n) = go b in (d { mdBody = Just b' }, n)
  where
    go e =
      let (node, n) = sub (mNode e) in (e { mNode = node }, n)
    sub node =
      case node of
        MCall h as | converting h -> let xs = map argOf as in (MCall h (map fst xs), sum (map snd xs))
        MTuple xs -> let ys = map argOf xs in (MTuple (map fst ys), sum (map snd ys))
        MRecord fs -> let ys = map (argOf . snd) fs in (MRecord (zip (map fst fs) (map fst ys)), sum (map snd ys))
        _ -> let parts = map go (children (MExpr CUnit node)) in (replaceAll node (map fst parts), sum (map snd parts))
    argOf a =
      let (a', n) = go a
      in case mNode a' of
           MCall h _ | MGlobal g <- mNode h, mRep a' == CRef, Just c@(CStruct _) <- Map.lookup g results -> (a' { mRep = c }, n + 1)
           _ -> (a', n)
    converting h = case mNode h of { MGlobal _ -> True; MCtor _ _ _ -> True; _ -> False }
    replaceAll = rebuildFrom


-- the children of a node replaced, in the order of `children`
rebuildFrom :: MNode -> [MExpr] -> MNode
rebuildFrom node cs =
  case (node, cs) of
    (MCall _ as, h : rest) | length rest == length as -> MCall h rest
    (MLam ps _, [b]) -> MLam ps b
    (MIf arms _, _) | length cs == 2 * length arms + 1 -> MIf (pairs (take (2 * length arms) cs)) (last cs)
    (MLetVal n _ _, [v, b]) -> MLetVal n v b
    (MSeq _ _, [a, b]) -> MSeq a b
    (MCase _ bs, s : rest) | length rest == length bs -> MCase s (zip (map fst bs) rest)
    (MAccess _ n i, [x]) -> MAccess x n i
    (MUpdate _ fs, x : rest) | length rest == length fs -> MUpdate x (zip (map fst fs) rest)
    (MRecord fs, _) | length cs == length fs -> MRecord (zip (map fst fs) cs)
    (MTuple _, _) -> MTuple cs
    (MList _, _) -> MList cs
    (MDup vs _, [x]) -> MDup vs x
    (MDrop vs _, [x]) -> MDrop vs x
    (MUnpack a c ps _, [x]) -> MUnpack a c ps x
    (MSpec a c ps t _, [x]) -> MSpec a c ps t x
    (MReuse t kept _, [x]) -> MReuse t kept x
    (MFreeTok t _, [x]) -> MFreeTok t x
    (MOwn _, [x]) -> MOwn x
    _ -> node
  where
    pairs (a : b : rest) = (a, b) : pairs rest
    pairs _ = []


-- every call of a clone in the expression: the clone and the arguments
callsIn :: MExpr -> [(CloneId, [MExpr])]
callsIn e =
  (case mNode e of
     MCall h as | MGlobal c <- mNode h -> [(c, as)]
     _ -> [])
  ++ concatMap callsIn (case mNode e of { MCall h as | MGlobal _ <- mNode h -> as; _ -> children e })


-- every use of `p` is an argument of a call of a clone or a constructor or an element of a tuple or record, the scrutinee of a `case`
-- whose patterns have class c, or the result of the clone (Just True: it is the result somewhere); `p` is not bound again
usesOk :: String -> Class -> MExpr -> Maybe Bool
usesOk p c body = if go True body then Just (tailUse True body) else Nothing
  where
    isP x = case mNode x of { MLocal q -> q == p; _ -> False }
    go tl e =
      case mNode e of
        MLocal q -> q /= p || tl
        MCall h as | convertingHead h -> all (\a -> isP a || go False a) as
        MTuple xs -> all (\a -> isP a || go False a) xs
        MRecord fs -> all (\(_, a) -> isP a || go False a) fs
        MCase s bs | isP s -> all ((== c) . mpRep . fst) bs && all (go tl . snd) bs
        MCase s bs -> go False s && all (go tl . snd) bs
        MLetVal n v b -> n /= p && go False v && go tl b
        MSeq a b -> go False a && go tl b
        MIf arms el -> all (\(x, b) -> go False x && go tl b) arms && go tl el
        MLam ps _ | p `elem` map fst ps -> False
        _ -> all (go False) (children e)
    tailUse tl e =
      case mNode e of
        MLocal q -> tl && q == p
        MLetVal _ _ b -> tailUse tl b
        MSeq _ b -> tailUse tl b
        MCase _ bs -> any (tailUse tl . snd) bs
        MIf arms el -> any (tailUse tl . snd) arms || tailUse tl el
        _ -> False
    convertingHead h = case mNode h of { MGlobal _ -> True; MCtor _ _ _ -> True; _ -> False }


dropAliases :: Map.Map String Class -> MExpr -> MExpr
dropAliases m = go
  where
    go e =
      case mNode e of
        MCase s [(MPat qc (PVar v), b)] | MLocal p <- mNode s, Just c <- Map.lookup p m, qc == c, not (rebinds v b) ->
          go (rename v s b)
        _ -> e { mNode = mapNode go (mNode e) }
    rename v s = goR
      where
        goR e = case mNode e of
          MLocal q | q == v -> s
          _ -> e { mNode = mapNode goR (mNode e) }
    rebinds v e = case mNode e of
      MLetVal n _ _ | n == v -> True
      MLam ps _ | v `elem` map fst ps -> True
      MCase _ bs | any (\(q, _) -> v `elem` patNames q) bs -> True
      _ -> any (rebinds v) (children e)
    patNames (MPat _ q) = case q of
      PVar n -> [n]
      PAlias x n -> n : patNames x
      PCtor _ _ ps -> concatMap patNames ps
      PTuple ps -> concatMap patNames ps
      PCons a b -> patNames a ++ patNames b
      PRecord fs -> [ n | (_, n, _) <- fs ]
      _ -> []


-- the uses of the given locals at their new class
reclassLocals :: Map.Map String Class -> MExpr -> MExpr
reclassLocals m = go
  where
    go e =
      case mNode e of
        MLocal q | Just c <- Map.lookup q m -> e { mRep = c }
        _ -> e { mNode = mapNode go (mNode e) }


mapNode :: (MExpr -> MExpr) -> MNode -> MNode
mapNode f n =
  case n of
    MCall h as -> MCall (f h) (map f as)
    MLam ps b -> MLam ps (f b)
    MIf bs el -> MIf [ (f c, f b) | (c, b) <- bs ] (f el)
    MLetVal x v b -> MLetVal x (f v) (f b)
    MSeq a b -> MSeq (f a) (f b)
    MCase s bs -> MCase (f s) [ (q, f b) | (q, b) <- bs ]
    MAccess x nm i -> MAccess (f x) nm i
    MUpdate x fs -> MUpdate (f x) [ (nm, f v) | (nm, v) <- fs ]
    MRecord fs -> MRecord [ (nm, f v) | (nm, v) <- fs ]
    MTuple xs -> MTuple (map f xs)
    MList xs -> MList (map f xs)
    MDup vs x -> MDup vs (f x)
    MDrop vs x -> MDrop vs (f x)
    MUnpack a c ps x -> MUnpack a c ps (f x)
    MSpec a cs ps t x -> MSpec a cs ps t (f x)
    MReuse t kept x -> MReuse t kept (f x)
    MFreeTok t x -> MFreeTok t (f x)
    MOwn x -> MOwn (f x)
    other -> other
