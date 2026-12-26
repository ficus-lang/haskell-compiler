{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.KnownIter
  ( iterFuseOn
  , iterK3On
  , isIterModule
  , iterCtorApp
  , iterLiteral
  , iterBuilders
  , iterPositions
  , iterParams
  , iterPattern
  , argOnly
  , refCounts
  , reduceTuples
  )
  where

-- Firmiana ITER-b (docs/ITER-DESIGN.md section 3): the facts that the Known pass (Firmiana.Mono.Known) needs for Iter fusion, pure.
--
--   K1  an Iter builder is a function whose result, after lets and single-branch cases, is an application of the constructor `Iter`
--       of the core module `Iter` (`range`, `unfold`, `map`, `filter`, ...), or a saturated call of a builder (a user's `items s =
--       Iter.unfold s Nothing step`). In an Iter position (below) a builder call is expanded even without a known argument.
--   K2  an Iter position of a function is a parameter that the body only takes apart with `case p of Iter s h k -> ..` or passes on to
--       an Iter position of another function (`length it = foldl .. it`). A call whose argument at an Iter position is an `Iter`
--       literal (after lets) is expanded with the literal in place of the parameter; Known then reduces the `case` of the literal.
--   K3  (in Known) a Known copy that is called exactly once, from a specialization of a function of module `Iter`, is inlined there.
--
-- The rules apply only to programs that contain a clone of module `Iter`: other programs are unchanged. FIRMIANA_NO_ITERFUSE=1 turns
-- them off (FIRMIANA_ITERFUSE_NO_K3=1, for tests: K3 only).

import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Ir


iterFuseOn :: () -> Bool
iterFuseOn () =
  production () && iterFuseOnEnv


{-# NOINLINE iterFuseOnEnv #-}
iterFuseOnEnv :: Bool
iterFuseOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_ITERFUSE"))


-- | (tests) FIRMIANA_ITERFUSE_NO_K3=1: no K3, the steps stay functions of their own
{-# NOINLINE iterK3On #-}
iterK3On :: Bool
iterK3On = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_ITERFUSE_NO_K3"))


-- | a definition of the module `Iter` (`author/project:Iter.map`): the module part, between the package and the last dot, is `Iter`
isIterModule :: String -> Bool
isIterModule name =
  case break (== ':') name of
    (_, ':' : rest) | '.' `elem` rest -> reverse (drop 1 (dropWhile (/= '.') (reverse rest))) == "Iter"
    _ -> False


-- | the fields of an application of the constructor `Iter` (three fields)
iterCtorApp :: MExpr -> Maybe [MExpr]
iterCtorApp e =
  case mNode e of
    MCall (MExpr _ (MCtor "Iter" 0 _)) as | length as == 3 -> Just as
    _ -> Nothing


-- | an `Iter` literal behind lets: the lets (outermost first) and the fields
iterLiteral :: MExpr -> Maybe ([(String, MExpr)], MExpr, [MExpr])
iterLiteral e =
  case mNode e of
    MLetVal n v b -> fmap (\(ls, c, fs) -> ((n, v) : ls, c, fs)) (iterLiteral b)
    MCall c _ | Just fs <- iterCtorApp e -> Just ([], c, fs)
    _ -> Nothing


-- the expression that gives the result: through lets and cases with one branch
tailOf :: MExpr -> MExpr
tailOf e =
  case mNode e of
    MLetVal _ _ b -> tailOf b
    MCase _ [(_, b)] -> tailOf b
    _ -> e


-- | K1: the Iter builders (functions of module `Iter` that end in an `Iter` constructor, and the functions that end in a saturated
-- call of a builder)
iterBuilders :: Map.Map CloneId MDef -> Set.Set CloneId
iterBuilders byId = grow base
  where
    fns = [ d | d <- Map.elems byId, mdKind d == Function, isJust (mdBody d), not (null (mdParams d)) ]
    base = Set.fromList [ mdClone d | d <- fns, isIterModule (mdName d), Just b <- [mdBody d], isJust (iterCtorApp (tailOf b)) ]
    grow s =
      let more = Set.fromList
            [ mdClone d | d <- fns, Just b <- [mdBody d], MCall h as <- [mNode (tailOf b)], MGlobal c <- [mNode h], Set.member c s
                        , c /= mdClone d, Just cd <- [Map.lookup c byId], length (mdParams cd) == length as ]
          s' = Set.union s more
      in if Set.size s' == Set.size s then s else grow s'


-- | K2: the Iter positions of every function (none when there is none). A parameter is one when every use of it in the body is the
-- scrutinee of a `case` with an `Iter` pattern or an argument at an Iter position of a call, it is used, and no clone that the body
-- refers to captures it.
iterPositions :: Map.Map CloneId [(String, Class)] -> Map.Map CloneId MDef -> Map.Map CloneId [Int]
iterPositions caps byId = fixp Map.empty
  where
    fns = [ d | d <- Map.elems byId, mdKind d == Function, Just _ <- [mdBody d] ]
    fixp m =
      let m' = Map.fromList [ (mdClone d, ps) | d <- fns, let ps = iterParams caps m d, not (null ps) ]
      in if m' == m then m else fixp m'


-- | the Iter positions of one function, given those of the functions it calls (also for a copy that the pass made: a specialization
-- of `foldl` inside a user's consumer)
iterParams :: Map.Map CloneId [(String, Class)] -> Map.Map CloneId [Int] -> MDef -> [Int]
iterParams caps m d =
  case mdBody d of
    Just b | mdKind d == Function -> [ i | (i, (p, _)) <- zip [0 ..] (mdParams d), ok p b ]
    _ -> []
  where
    ok p b = used p b && not (captured p b) && go p b
    captured p b = or [ p `elem` map fst (Map.findWithDefault [] r caps) | r <- exprRefs b ]
    go p e =
      case mNode e of
        MCase s bs | isP p s, any (iterPattern . fst) bs -> all (go p . snd) bs
        MCall h as | MGlobal c <- mNode h, Just ps <- Map.lookup c m ->
          and [ if isP p a then i `elem` ps else go p a | (i, a) <- zip [0 ..] as ]
        MLocal x -> x /= p
        _ -> all (go p) (children e)
    isP p x = case mNode x of { MLocal q -> q == p; _ -> False }
    used p e = case mNode e of { MLocal q -> q == p; _ -> any (used p) (children e) }


-- | a pattern of the `Iter` constructor
iterPattern :: MPat -> Bool
iterPattern q = case mpNode q of { PCtor "Iter" 0 ps -> length ps == 3; _ -> False }


-- | every use of the variable is an argument of a call or an element of a tuple or record (the generator converts each to the class the
-- callee or the struct holds it in)
argOnly :: String -> MExpr -> Bool
argOnly v = go
  where
    go e =
      case mNode e of
        MCall h as -> go h && all arg as
        MTuple xs -> all arg xs
        MRecord fs -> all (arg . snd) fs
        MLocal x -> x /= v
        MLetVal n x b -> go x && (n == v || go b)
        MLam ps b -> go b || v `elem` map fst ps
        _ -> all go (children e)
    arg a = case mNode a of { MLocal _ -> True; _ -> go a }


-- | how often each clone is referred to in the given bodies (and in the needs lists)
refCounts :: [MDef] -> Map.Map CloneId Int
refCounts defs = Map.fromListWith (+) [ (r, 1) | d <- defs, r <- maybe [] exprRefs (mdBody d) ++ mdNeeds d ]



-- | K3 (in the fused loop): `case (.. (e1, .., en)) of (x1, .., xn) -> b`, the tuple behind lets and one-branch cases, is the lets and
-- cases with `let x1 = e1 .. in b` at the end (no tuple is built, so no field is boxed). A pattern variable of another class than its
-- element opens the box with a one-branch `case` (ref element, struct variable) or the rule does not apply. The names of the
-- scrutinee's binders are unique (they come from copies), so `b` is not captured.
reduceTuples :: MExpr -> (MExpr, Int)
reduceTuples e0 =
  let (e1, n1) = descendT e0
  in case mNode e1 of
       MCase s [(MPat _ (PTuple qs), b)] | Just s' <- push s qs b -> (s', n1 + 1)
       _ -> (e1, n1)
  where
    descendT e =
      let parts = map reduceTuples (children e)
      in (replaceChildren e (map fst parts), sum (map snd parts))
    push s qs b =
      case mNode s of
        MLetVal n v x -> fmap (\x' -> MExpr (mRep b) (MLetVal n v x')) (push x qs b)
        MCase sc [(q, x)] -> fmap (\x' -> MExpr (mRep b) (MCase sc [(q, x')])) (push x qs b)
        MTuple es | length es == length qs -> foldr bindT (Just b) (zip qs es)
        _ -> Nothing
    bindT (q, x) acc =
      do  body <- acc
          case mpNode q of
            PWild -> Just (MExpr (mRep body) (MSeq x body))
            PVar v | mpRep q == mRep x -> Just (MExpr (mRep body) (MLetVal v x body))
                   | mRep x == CRef, CStruct _ <- mpRep q -> Just (MExpr (mRep body) (MCase x [(q, body)]))
            _ -> Nothing


-- the children of an expression replaced, in the order of `children`
replaceChildren :: MExpr -> [MExpr] -> MExpr
replaceChildren e cs =
  case (mNode e, cs) of
    (MCall _ as, h : rest) | length rest == length as -> e { mNode = MCall h rest }
    (MLam ps _, [b]) -> e { mNode = MLam ps b }
    (MIf arms _, _) | length cs == 2 * length arms + 1 -> e { mNode = MIf (pairs (take (2 * length arms) cs)) (last cs) }
    (MLetVal n _ _, [v, b]) -> e { mNode = MLetVal n v b }
    (MSeq _ _, [a, b]) -> e { mNode = MSeq a b }
    (MCase _ bs, s : rest) | length rest == length bs -> e { mNode = MCase s (zip (map fst bs) rest) }
    (MAccess _ n i, [x]) -> e { mNode = MAccess x n i }
    (MUpdate _ fs, x : rest) | length rest == length fs -> e { mNode = MUpdate x (zip (map fst fs) rest) }
    (MRecord fs, _) | length cs == length fs -> e { mNode = MRecord (zip (map fst fs) cs) }
    (MTuple _, _) -> e { mNode = MTuple cs }
    (MList _, _) -> e { mNode = MList cs }
    (MDup vs _, [x]) -> e { mNode = MDup vs x }
    (MDrop vs _, [x]) -> e { mNode = MDrop vs x }
    (MUnpack a c ps _, [x]) -> e { mNode = MUnpack a c ps x }
    (MSpec a c ps t _, [x]) -> e { mNode = MSpec a c ps t x }
    (MReuse t kept _, [x]) -> e { mNode = MReuse t kept x }
    (MFreeTok t _, [x]) -> e { mNode = MFreeTok t x }
    (MOwn _, [x]) -> e { mNode = MOwn x }
    _ -> e
  where
    pairs (a : b : rest) = (a, b) : pairs rest
    pairs _ = []
