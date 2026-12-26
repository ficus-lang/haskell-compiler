{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.UnboxVersionC
  ( versionCOn
  , PlanC(..)
  , refineResults
  , planC
  , forwarded
  , Given(..)
  , givenKind
  , tidyDefault
  , identityAlts
  , asStruct
  )
  where


-- CLO-RET slice 3 (docs/notes/CLO-RET.md): rule 2, version C: which clones get a worker (Firmiana.Mono.Unbox rewrites them).
--
-- Version B takes the clones that Known made, outside call cycles, whose leaves are all constructor applications or tail calls of
-- workers. Version C takes any clone whose result type has a layout (Firmiana.Mono.UnboxClosure: every worker here has the layout of its
-- type), and:
--
--   * call cycles: a tail call of a clone in the same cycle must be of a worker with the same layout, so that no tail call of a cycle
--     becomes a call with work after it; a tail call out of the cycle may also be of a worker with other argument classes (its slots are
--     matched and put in the layout of the caller) or of a clone that has no worker;
--   * leaves that are not slots (a variable, a field, a kernel call, a clone without a worker): their cell is taken apart by the type's
--     `unflat`. Refused when more than half of the leaves are such;
--   * `case f x of ..; found -> found`: what a call returned, given on whole: its slots (`forwarded`);
--   * clones below Known's first id, and those in a cycle, only when their slots are wanted: at least one use is a match or a tail call
--     of a worker, and not more than half of the uses need the cell;
--   * all clones of a type or none: at least two calls take slots of the type for each one that needs a cell.
--
-- The type's arguments come from the leaves where the clone's own type does not tell them (`refineResults`).
--
-- A clone that version C refuses, or whose type has no layout, is still a candidate of version B. FIRMIANA_NO_UNBOXC=1 turns this off.


import qualified Data.Graph as Graph
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.IterState (mapNode)
import Firmiana.Mono.UnboxCapture (Caps, capturedRefFields, demoteFields, usedIn)
import Firmiana.Mono.UnboxClosure
import Firmiana.Mono.UnboxLayout


{-# NOINLINE versionCOn #-}
versionCOn :: Bool
versionCOn = closureSlotsOn && unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_UNBOXC"))


data PlanC =
  PlanC
    { pcWorkers :: Map.Map CloneId Canon
    , pcRefused :: [(CloneId, String)]
    , pcTally :: [(TKey, (Int, Int))]          -- for each type: the calls that take slots, the calls that need the cell
    , pcOffers :: Set.Set (Int, TKey)          -- the closures' entries that some call wants (Firmiana.Mono.Unbox: sOffers)
    }


-- LEAVES


data Leaf
  = LCtor String Int [Class]
  | LCall CloneId                              -- a tail call of a clone
  | LUnk Int                                   -- a tail call of a function value
  | LSlots                                     -- slots that are given on
  | LOther                                     -- a cell
  | LFwd Callee Given [Leaf] [Leaf]            -- the leaves of `forwarded` alternatives: when the call gives slots, and when it gives a cell


data Callee = Known CloneId | Unknown Int


data Fwd = Whole | Built String Int [Class] | Cell


-- | `let v = call in case v of alts`, or `case call of ..; v -> ..`, where `v` is only given on as the result (a tail leaf): the variable,
-- the call, the alternatives (the last without the name)
forwarded :: Caps -> MExpr -> Maybe (String, MExpr, [(MPat, MExpr)])
forwarded caps e =
  case mNode e of
    MLetVal v call body
      | isCall call, MCase s alts <- mNode body, MLocal v' <- mNode s, v' == v, givenOn v alts -> Just (v, call, alts)
    MCase call alts
      | isCall call, not (null alts), (MPat c (PVar v), b) <- last alts, usedIn caps v b
      , let alts' = take (length alts - 1) alts ++ [(MPat c PWild, b)]
      , not (any (usedIn caps v . snd) (take (length alts - 1) alts)), givenOn v alts' -> Just (v, call, alts')
    _ -> Nothing
  where
    isCall x = case mNode x of { MCall _ _ -> mRep x == CRef; _ -> False }
    givenOn v alts =
      opens alts && not (any (bindsIn v) alts)
        && let bodies = map snd alts in sum (map (occurs v) bodies) == sum (map (tails v) bodies) && sum (map (tails v) bodies) > 0
        && not (any (capturedIn v) bodies)
    occurs v x = case mNode x of { MLocal n | n == v -> 1 :: Int; _ -> sum (map (occurs v) (children x)) }
    capturedIn v x = usedIn caps v (unnamed v x)
    unnamed v x = case mNode x of { MLocal n | n == v -> x { mNode = MLit LUnit }; _ -> x { mNode = mapNode (unnamed v) (mNode x) } }
    bindsIn v (p, _) = v `elem` namesOf p
    tails :: String -> MExpr -> Int
    tails v x =
      case mNode x of
        MLocal n | n == v -> 1
        MLetVal n _ b | n /= v -> tails v b
        MSeq _ b -> tails v b
        MIf bs el -> sum (map (tails v . snd) bs) + tails v el
        MCase _ bs -> sum [ tails v b | (p, b) <- bs, v `notElem` namesOf p ]
        _ -> 0


namesOf :: MPat -> [String]
namesOf p =
  case mpNode p of
    PVar n -> [n]
    PAlias q n -> n : namesOf q
    PCtor _ _ ps -> concatMap namesOf ps
    PTuple ps -> concatMap namesOf ps
    PRecord fs -> [ n | (_, n, _) <- fs ]
    PCons a b -> namesOf a ++ namesOf b
    _ -> []


-- | what the alternatives of `forwarded` say about the type of the call. `Short -> Short` is written as `Short -> v` before this pass (the
-- same cell), also where the type's argument differs: `Step a` matched, `Step (List a)` returned. So `v` as the result means slots of the
-- result's own type only where an alternative without a constructor is `v` itself (as `found -> found` in the source, which has one type).
data Given
  = OneType                    -- the call has the type of the result
  | InCtors (Maybe TKey)       -- `v` is given on only below constructors, which are built again; the type that the patterns tell
  | Unclear


givenKind :: Types -> String -> [(MPat, MExpr)] -> Given
givenKind types v alts
  | null others = InCtors (fmap cnKey (siteCanon types alts))
  | and [ isV b | b <- others ] = OneType
  | otherwise = Unclear
  where
    others = [ b | (p, b) <- alts, not (isCtor p), mentionsV b ]
    isCtor p = case mpNode p of { PCtor _ _ _ -> True; _ -> False }
    isV b = case mNode b of { MLocal n -> n == v; _ -> False }
    mentionsV b = case mNode b of { MLocal n -> n == v; _ -> any mentionsV (children b) }


-- | a last alternative with a name that it does not use is a wildcard
tidyDefault :: Caps -> [(MPat, MExpr)] -> [(MPat, MExpr)]
tidyDefault caps alts =
  case reverse alts of
    (MPat c (PVar v), b) : before | not (usedIn caps v b) -> reverse ((MPat c PWild, b) : before)
    _ -> alts


-- | the alternatives that build every constructor again (for slots of other argument classes): variables of the wanted classes
identityAlts :: Layout -> [(MPat, MExpr)]
identityAlts lay =
  [ (MPat CRef (PCtor (cName ct) (cTag ct) [ MPat c (PVar v) | (v, c) <- vars ]), build)
  | ct <- Map.elems (lCtors lay)
  , let vars = [ ("ubi@@" ++ show i, c) | (i, c) <- zip [0 :: Int ..] (cFields ct) ]
        ctor k = MExpr CRef (MCtor (cName ct) (cTag ct) k)
        build = if null vars then ctor (Key []) else MExpr CRef (MCall (ctor (cKey ct)) [ local c v | (v, c) <- vars ]) ]


knownCall :: Map.Map CloneId MDef -> MExpr -> Maybe CloneId
knownCall defs e =
  case mNode e of
    MCall h args | MGlobal g <- mNode h, Just d <- Map.lookup g defs, mdKind d == Function, length args == length (mdParams d) -> Just g
    _ -> Nothing


-- | an argument of a constructor that is a call of a known function: a struct result that is wanted as a reference (it would be boxed for
-- the cell) as the struct
asStruct :: Map.Map CloneId MDef -> MExpr -> MExpr
asStruct defs a =
  case mRep a of
    CRef | Just g <- knownCall defs a, Just c@(CStruct _) <- mdResult <$> Map.lookup g defs -> a { mRep = c }
    _ -> a


leavesOfBody :: Caps -> Types -> Map.Map CloneId MDef -> MExpr -> [Leaf]
leavesOfBody caps types defs = go Map.empty
  where
    go fwd e
      | Just (v, call, alts) <- forwarded caps e, Just callee <- calleeOf call =
          [LFwd callee (givenKind types v alts) (concat [ go (Map.insert v (altFwd p) fwd) b | (p, b) <- alts ]) (concat [ go (Map.insert v Cell fwd) b | (_, b) <- alts ])]
      | otherwise =
          case mNode e of
            MLetVal n v b | MLocal n' <- mNode b, n' == n -> go fwd v
                          | otherwise -> go fwd b
            MSeq _ b -> go fwd b
            MIf bs el -> concat [ go fwd b | (_, b) <- bs ] ++ go fwd el
            MCase _ bs -> concat [ go fwd b | (_, b) <- bs ]
            MCall h args | MCtor n t _ <- mNode h -> [LCtor n t (map (mRep . asStruct defs) args)]
            MCall _ _ | Just callee <- calleeOf e -> [case callee of { Known g -> LCall g; Unknown n -> LUnk n }]
            MCtor n t _ -> [LCtor n t []]
            MLocal v -> case Map.lookup v fwd of
              Just Whole -> [LSlots]
              Just (Built n t cs) -> [LCtor n t cs]
              _ -> [LOther]
            _ -> [LOther]
    altFwd p = case mpNode p of { PCtor n t ps -> Built n t (map mpRep ps); _ -> Whole }
    calleeOf e
      | Just g <- knownCall defs e = Just (Known g)
      | Just as <- unknownArgs defs e = Just (Unknown (length as))
      | otherwise = Nothing


-- USES


data Use
  = Match                  -- its slots are matched
  | TailOf CloneId         -- a tail call, or a result given on, in this clone: slots when that clone has a worker of the type
  | Given CloneId          -- matched, and given on whole as the result of this clone: slots as for a tail call
  | Boxed                  -- its cell is needed
  | AsValue


usesIn :: Caps -> Map.Map CloneId MDef -> MDef -> [(CloneId, Use)]
usesIn caps defs d = maybe [] (\b -> tl b []) (mdBody d)
  where
    me = mdClone d
    tl e acc
      | Just (_, call, alts) <- forwarded caps e, Just g <- knownCall defs call, g /= me = (g, Given me) : args call (foldr (tl . snd) acc alts)
      | otherwise =
          case mNode e of
            _ | Just g <- knownCall defs e -> if g == me then args e acc else (g, TailOf me) : args e acc
            MLetVal n v b | MLocal n' <- mNode b, n' == n -> tl v acc
                          | otherwise -> nt v (tl b acc)
            MSeq a b -> nt a (tl b acc)
            MIf bs el -> foldr (\(c, b) -> nt c . tl b) (tl el acc) bs
            MCase s alts -> scrutinee s alts (foldr (tl . snd) acc alts)
            _ -> nt e acc
    nt e acc =
      case mNode e of
        MCase s alts -> scrutinee s alts (foldr (nt . snd) acc alts)
        MGlobal g -> (g, AsValue) : acc
        _ | Just g <- knownCall defs e -> (g, Boxed) : args e acc
        _ -> foldr nt acc (children e)
    scrutinee s alts acc
      | Just g <- knownCall defs s, opens (tidyDefault caps alts) = (g, Match) : args s acc
      | otherwise = nt s acc
    args e acc = case mNode e of { MCall _ as -> foldr nt acc as; _ -> acc }


-- RESULT TYPES


-- | `mdResType` with what the leaves know. A generic function is specialised with a reference for a type argument that is a struct (its
-- cells hold a boxed struct), so `andThen` says `Maybe ref` where the function that it was specialised for says `Maybe (struct)`. A leaf
-- has the type of the result, so a leaf that names the struct tells it for the whole clone. Without this the slots of the two differ, and
-- the clone would box the struct again.
refineResults :: Caps -> Types -> MProgram -> MProgram
refineResults caps types prog = prog { mpClones = [ d { mdResType = maybe (mdResType d) Just (Map.lookup (mdClone d) final) } | d <- mpClones prog ] }
  where
    defs = Map.fromList [ (mdClone d, d) | d <- mpClones prog ]
    declared = Map.fromList [ (mdClone d, t) | d <- mpClones prog, mdKind d == Function, mdResult d == CRef, isJust (mdBody d), Just t@(_, _ : _) <- [mdResType d] ]
    evidence = Map.fromList [ (c, concatMap told (leavesOfBody caps types defs b)) | c <- Map.keys declared, Just b <- [Map.lookup c defs >>= mdBody] ]
    told l =
      case l of
        LCtor n t cs -> [Right (n, t, cs)]
        LCall g -> [Left g]
        LFwd callee given a b -> [ Left g | Known g <- [callee], OneType <- [given] ] ++ concatMap told (a ++ b)
        _ -> []
    final = settle declared
    settle m = let m' = Map.mapWithKey (better m) m in if m' == m then m else settle m'
    better m c (tid, args) = (tid, foldl (join1 m tid) args (Map.findWithDefault [] c evidence))
    join1 m tid args e =
      case e of
        Left g | Just (tid', args') <- Map.lookup g m, tid' == tid, length args' == length args -> zipWith finer args args'
        Right (n, t, cs) | known <- Map.fromList (ctorArgs types tid n t cs) -> [ maybe a (finer a) (Map.lookup i known) | (i, a) <- zip [0 :: Int ..] args ]
        _ -> args
    finer a b = case (a, b) of { (CRef, CStruct _) -> b; _ -> a }


-- THE PLAN


planC :: Int -> Caps -> Types -> MProgram -> PlanC
planC base caps types prog = balanced [] Map.empty
  where
    -- a type whose results are often wanted as cells (given to a function such as `Maybe.andThen`): each of them would be put in a cell
    -- after the call, and once more wherever it was a cell on its way. Unless at least two calls take the slots for each one that needs
    -- the cell, no clone of the type is taken (calc: 7 against 6 cost 19% of the cycles; with no such call it gains 12%)
    balanced dropped0 refused0
      | Map.null bad = plan { pcTally = Map.toList tally ++ dropped0 }
      | otherwise = balanced (dropped0 ++ Map.toList (Map.restrictKeys tally heavy)) (Map.union refused0 bad)
      where
        plan = go (Set.difference (Map.keysSet canon) (Map.keysSet refused0)) refused0
        workers = pcWorkers plan
        alive = Map.keysSet workers
        bad = Map.fromList [ (c, "too many calls of its type need the cell (C)") | c <- Map.keys workers, Just k <- [keyOf c], Set.member k heavy ]
        tally = Map.fromListWith (\(a, b) (a', b') -> (a + a', b + b'))
          ([ (k, n) | (c, us) <- Map.toList uses, Set.member c alive, Just k <- [keyOf c], u <- us, Just n <- [sort' c u] ]
            ++ [ (k, (1, 0)) | s@(_, k) <- siteList, Set.member s (pcOffers plan) ]) :: Map.Map TKey (Int, Int)
        heavy = Map.keysSet (Map.filter (\(slots, cells) -> 2 * cells > slots) tally)
        sort' c u =
          case u of
            Match -> Just (1, 0)
            Given d -> Just (if sameType c d then (1, 0) else (0, 1))
            TailOf d -> if sameType c d then Nothing else Just (0, 1)
            Boxed -> Just (0, 1)
            AsValue -> Nothing
        sameType c d = Set.member d alive && fmap fst (keyOf d) == fmap fst (keyOf c)
    clones = mpClones prog
    defs = Map.fromList [ (mdClone d, d) | d <- clones ]
    components = [ case c of { Graph.AcyclicSCC x -> [x]; Graph.CyclicSCC xs -> xs }
                 | c <- Graph.stronglyConnComp [ (mdClone d, mdClone d, maybe [] exprRefs (mdBody d)) | d <- clones ] ]
    component = Map.fromList [ (c, i) | (i, cs) <- zip [0 :: Int ..] components, c <- cs ]
    inCycle = Set.fromList (concat [ cs | cs@(_ : _ : _) <- components ])
    newcomer c = let CloneId n = c in n < base || Set.member c inCycle
    captured = capturedRefFields caps clones
    canon = Map.fromList
      [ (mdClone d, cn)
      | d <- clones, mdKind d == Function, isJust (mdBody d), mdResult d == CRef, Just (mdClone d) /= mpMain prog
      , Just rt <- [mdResType d], Just cn <- [canonOf types rt]
      , and [ demoteFields captured [mdClone d] t fs == fs | (t, fs) <- snd (cnKey cn) ] ]
    keyOf c = fmap cnKey (Map.lookup c canon)
    leaves = Map.fromList [ (c, leavesOfBody caps types defs b) | c <- Map.keys canon, Just b <- [Map.lookup c defs >>= mdBody] ]
    uses = Map.fromListWith (++) [ (g, [u]) | d <- clones, (g, u) <- usesIn caps defs d, Map.member g canon ]
    values = Set.fromList [ c | (c, us) <- Map.toList uses, not (null [ () | AsValue <- us ]) ]
    arityOf c = maybe 0 (length . mdParams) (Map.lookup c defs)
    siteList = concat [ sites b | d <- clones, Just b <- [mdBody d] ]
    siteWants = Set.fromList siteList
    sites e =
      [ (length as, cnKey cn) | MCase s alts0 <- [mNode e], Just as <- [unknownArgs defs s], let alts = tidyDefault caps alts0, opens alts, Just cn <- [siteCanon types alts] ]
      ++ concatMap sites (children e)

    go alive refused
      | Map.null new = PlanC (Map.filterWithKey (\c _ -> Set.member c alive) canon) (Map.toList refused) [] (Set.intersection offers wants)
      | otherwise = go (Set.difference alive (Map.keysSet new)) (Map.union refused new)
      where
        offers = Set.fromList [ (arityOf c, k) | c <- Set.toList (Set.intersection values alive), Just k <- [keyOf c], arityOf c >= 1, arityOf c <= 9 ]
        now = Map.fromList [ (c, concatMap (resolve c) (Map.findWithDefault [] c leaves)) | c <- Set.toList alive ]
        built = Set.fromList [ k | (c, ls) <- Map.toList now, Just k <- [keyOf c], not (null [ () | LCtor _ _ _ <- ls ]) ]
        wants = Set.union siteWants (Set.fromList (concat [ concatMap (wanted c) (Map.findWithDefault [] c leaves) | c <- Set.toList alive ]))
        new = Map.fromList [ (c, why) | (c, ls) <- Map.toList now, Just why <- [judge c ls] ]
        gives c callee =
          case callee of
            Known g -> Set.member g alive && keyOf g == keyOf c
            Unknown n -> maybe False (\k -> Set.member (n, k) offers) (keyOf c)
        -- the same for a call whose result is given on after a match: below constructors only, slots of another type will do
        givesOn c callee given =
          case (callee, given) of
            (Known g, InCtors _) -> Set.member g alive
            (Unknown n, InCtors k) -> maybe False (\k' -> Set.member (n, k') offers) k
            (Unknown _, Unclear) -> False
            _ -> gives c callee
        resolve c l =
          case l of
            LFwd callee given slots cell -> concatMap (resolve c) (if givesOn c callee given then slots else cell)
            _ -> [l]
        -- the calls of function values whose slots the clone takes
        wanted c l =
          case l of
            LUnk n -> [ (n, k) | Just k <- [keyOf c] ]
            LFwd callee given slots cell
              | givesOn c callee given -> [ (n, k) | Unknown n <- [callee], Just k <- [case given of { InCtors k' -> k'; _ -> keyOf c }] ] ++ concatMap (wanted c) slots
              | otherwise -> concatMap (wanted c) cell
            _ -> []
        judge c ls
          | cn : _ <- [ cn | Just cn <- [Map.lookup c canon], or [ not (fitsLeaf cn n t cs) | LCtor n t cs <- ls ] ] = Just ("a constructor that is not that of " ++ fst (cnKey cn))
          | or [ not (gives c (Known g)) | LCall g <- ls, sameCycle c g ] = Just "a tail call in its cycle of a clone that is not a worker (C)"
          | 2 * length (filter (isCell c) ls) > length ls = Just "more than half of its leaves are cells (C)"
          | maybe True (\k -> not (Set.member k built)) (keyOf c) = Just "no constructor leaf of its type (C)"
          | newcomer c, taken == 0 = Just "nothing takes its slots (C)"
          | newcomer c, needed > taken = Just "more than half of its uses need the cell (C)"
          | otherwise = Nothing
          where
            us = map (useOf c) (Map.findWithDefault [] c uses)
            taken = length (filter id us)
            needed = length us - taken
        -- a struct where the layout has a reference is boxed, as in the cell
        fitsLeaf cn n t cs = fitsCanon cn n t (maybe cs (zipWith kept cs . cFields) (Map.lookup t (lCtors (cnLayout cn))) ++ drop (maybe 0 (length . cFields) (Map.lookup t (lCtors (cnLayout cn)))) cs)
        kept c f = case (c, f) of { (CStruct _, CRef) -> CRef; _ -> c }
        sameCycle c g = Map.lookup c component == Map.lookup g component
        isCell c l =
          case l of
            LOther -> True
            LUnk n -> not (gives c (Unknown n))
            LCall g -> not (Set.member g alive && fmap fst (keyOf g) == fmap fst (keyOf c))
            _ -> False
        -- does this use take the slots of the clone
        useOf c u =
          case u of
            Match -> True
            TailOf d -> Set.member d alive && fmap fst (keyOf d) == fmap fst (keyOf c)
            Given d -> useOf c (TailOf d)
            Boxed -> False
            AsValue -> maybe False (\k -> Set.member (arityOf c, k) offers && Set.member (arityOf c, k) wants) (keyOf c)
