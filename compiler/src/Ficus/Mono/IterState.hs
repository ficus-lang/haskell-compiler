{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.IterState
  ( iterStateProgram
  )
  where

-- Ficus ITER-b (docs/ITER-DESIGN.md section 3, "the loop carries s, a struct by value"): the state of a fused loop unboxed.
--
-- The loops of module `Iter` (`foldlHelp`, `nthHelp`, ...) are polymorphic in the state `s`, so a record or tuple state is a box (class
-- ref) in their parameter. After Known (K1 to K3) and Inline, a specialized loop is called with the state as a struct and calls itself
-- with a struct (Inline's case of a known constructor binds the `next` of `Yield a next` at the struct's class): every step boxes the
-- state for the call and opens the box again. Here such a parameter gets the struct class.
--
-- A parameter `p` of class ref of a recursive Known clone (id >= base) of module `Iter` is changed to the struct class C when
--   * the clone is referred to only as the head of saturated calls;
--   * every call of the clone by itself passes a C at that position, and no call passes a struct of another class (a call from outside
--     that passes a box: the generator opens it, once);
--   * every use of `p` in the body is an argument of a call of a clone or constructor (the generator converts) or the scrutinee of a
--     `case` whose patterns all have class C.
-- Runs between Inline and Unbox, only with `--rc`; off with FICUS_NO_ITERFUSE=1 and in programs without a clone of module `Iter`.

import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Ficus.Mono.Class
import Ficus.Mono.Ir
import Ficus.Mono.KnownIter (isIterModule, iterFuseOn)


-- | the program with the state parameters unboxed, and the counter (for FICUS_KNOWN_STATS; empty when nothing changed)
iterStateProgram :: Int -> MProgram -> (MProgram, [(String, Int)])
iterStateProgram base prog
  | not iterFuseOn || not (any (isIterModule . mdName) clones) || Map.null changes = (prog, [])
  | otherwise = (prog { mpClones = map apply clones }, [("iter-state-params", sum (map length (Map.elems changes)))])
  where
    clones = mpClones prog
    calls = Map.fromListWith (++) [ (c, [(mdClone d, as)]) | d <- clones, Just b <- [mdBody d], (c, as) <- callsIn b ]
    refs = Map.fromListWith (+) [ (r, 1 :: Int) | d <- clones, r <- maybe [] exprRefs (mdBody d) ++ mdNeeds d ]
    roots = Set.fromList (maybe [] pure (mpMain prog) ++ Map.elems (mpMembers prog))
    changes = Map.fromList [ (mdClone d, ps) | d <- clones, let ps = candidates d, not (null ps) ]
    candidates d
      | CloneId n <- mdClone d, n < base = []
      | mdKind d /= Function || not (isIterModule (mdName d)) || Set.member (mdClone d) roots = []
      | Just b <- mdBody d, mdClone d `elem` exprRefs b =
          let cs = Map.findWithDefault [] (mdClone d) calls
              arity = length (mdParams d)
          in if length cs /= Map.findWithDefault 0 (mdClone d) refs || any ((/= arity) . length . snd) cs then []
             else [ (i, c) | (i, (p, CRef)) <- zip [0 ..] (mdParams d), Just c <- [structOf d cs i], usesOk p c b ]
      | otherwise = []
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
        Just ps ->
          let newCls = Map.fromList [ (fst (mdParams d !! i), c) | (i, c) <- ps ]
          in d { mdParams = [ (p, Map.findWithDefault c p newCls) | (p, c) <- mdParams d ], mdBody = fmap (dropAliases newCls . reclassLocals newCls) (mdBody d) }


isStruct :: Class -> Bool
isStruct c = case c of { CStruct _ -> True; _ -> False }


-- every call of a clone in the expression: the clone and the arguments
callsIn :: MExpr -> [(CloneId, [MExpr])]
callsIn e =
  (case mNode e of
     MCall h as | MGlobal c <- mNode h -> [(c, as)]
     _ -> [])
  ++ concatMap callsIn (case mNode e of { MCall h as | MGlobal _ <- mNode h -> as; _ -> children e })


-- every use of `p` is an argument of a call of a clone or a constructor, or the scrutinee of a `case` whose patterns have class c;
-- `p` is not bound again (the body of a Known copy has unique names, but a rebinding would make the class change wrong)
usesOk :: String -> Class -> MExpr -> Bool
usesOk p c = go
  where
    isP x = case mNode x of { MLocal q -> q == p; _ -> False }
    go e =
      case mNode e of
        MLocal q -> q /= p
        MCall h as | convertingHead h -> all (\a -> isP a || go a) as
        MCase s bs | isP s -> all ((== c) . mpRep . fst) bs && all (go . snd) bs
        MLetVal n _ _ | n == p -> False
        MLam ps _ | p `elem` map fst ps -> False
        _ -> all go (children e)
    convertingHead h = case mNode h of { MGlobal _ -> True; MCtor _ _ _ -> True; _ -> False }


-- `case p of v -> b` (the box opened by K3 when the parameter was a box) is `b` with `v` replaced by `p`: an alias would keep the Rc
-- pass from moving the fields out of the dying state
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
    MReuse t x -> MReuse t (f x)
    MFreeTok t x -> MFreeTok t (f x)
    MOwn x -> MOwn (f x)
    other -> other
