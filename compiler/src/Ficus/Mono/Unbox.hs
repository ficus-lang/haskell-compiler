{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.Unbox
  ( unboxProgram
  , UnboxResult(..)
  , unboxOn
  , workerSuffix
  , hasWorkers
  , checkCounted
  , unboxCheckOn
  )
  where


-- Ficus, H16 stage 2 slice W7a (docs/H16-RULE2-DESIGN.md): rule 2, the unboxed result of a Known clone (version B: single clone SCCs).
--
-- A Known clone (clone id >= `base`: the first id Known could hand out) whose result is a custom type and whose every tail leaf is a
-- constructor application, a tail call of another worker, or the forwarding of a let bound worker call that is only matched, gets a WORKER
-- `f_w` that returns the result as a flat struct `{slots}` (the tag and the leaves of the fields of every constructor, shared by leaf class,
-- unused slots filled with the sentinel `fic_nul0` (reference slots, counted) or 0). The original clone stays as a WRAPPER that calls the
-- worker and builds the cell. A `case f args of ..` whose alternatives are plain constructor patterns calls the worker and matches the slots
-- (the struct dies at the match, so the Rc pass takes it apart with `MUnpack`: no cell, no State box, no dup of the fields).
--
-- Identity after unpack: a reference filler slot of a matched worker result that the branch does not use is the sentinel with one count; a
-- tail constructor leaf of the branch takes it for its own filler slot (a move) instead of dropping it and counting a fresh one.
--
-- Runs only with `--rc`, between Inline and Twin. Switches (environment): FICUS_S2_UNBOX_ACYCLIC=1 turns the rule on (until the gates are
-- green it is off by default); FICUS_S2_NO_UNBOX_IDENT=1 (no filler forwarding); FICUS_S2_UNBOX_NOVEC=1 (refuse results whose constructors
-- have a Vector or Array field); FICUS_UNBOX_STATS=1 (analysis, also with the rule off: a line per candidate); FICUS_UNBOX_CHECK=1 (structural
-- checks of the result, failing the compile).


import Control.Monad (forM, when)
import Control.Monad.State.Strict (State, get, modify', put, runState)
import qualified Data.Graph as Graph
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (fromMaybe, isJust)
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Ficus.Mono.Class
import Ficus.Mono.Effects (kernelTypeIds)
import Ficus.Mono.Free (captures, refClass)
import Ficus.Mono.Ir
import Ficus.Mono.IterState (mapNode, reclassLocals)
import Ficus.Mono.KnownIter (argOnly)

import Ficus.Mono.UnboxCapture (Caps, capturedRefFields, demoteFields, usedIn)
import Ficus.Mono.UnboxBoxedField (bindsStructFromRef)
import Ficus.Mono.UnboxClosure
import Ficus.Mono.UnboxLayout
import Ficus.Mono.UnboxVersionC


envIs :: String -> Bool
envIs name = unsafePerformIO (fmap (== Just "1") (lookupEnv name))

-- | the rule is on with FICUS_S2_UNBOX_ACYCLIC=1, off with =0 or FICUS_S2_NO_UNBOX=1; unset: `unboxDefault` (on since the gates of W7a are green)
{-# NOINLINE unboxOn #-}
unboxOn :: Bool
unboxOn = unsafePerformIO (fmap decide (lookupEnv "FICUS_S2_UNBOX_ACYCLIC"))
  where decide v = case v of { Just "1" -> not (envIs "FICUS_S2_NO_UNBOX"); Just "0" -> False; _ -> unboxDefault && not (envIs "FICUS_S2_NO_UNBOX") }

unboxDefault :: Bool
unboxDefault = True

{-# NOINLINE identOn #-}
identOn :: Bool
identOn = not (envIs "FICUS_S2_NO_UNBOX_IDENT")

{-# NOINLINE noVecOn #-}
noVecOn :: Bool
noVecOn = envIs "FICUS_S2_UNBOX_NOVEC"

{-# NOINLINE checkOn #-}
checkOn :: Bool
checkOn = envIs "FICUS_UNBOX_CHECK"

unboxCheckOn :: Bool
unboxCheckOn = checkOn

{-# NOINLINE statsOn #-}
statsOn :: Bool
statsOn = envIs "FICUS_UNBOX_STATS"


-- | the name suffix of a worker clone (the C generator emits the sentinel exit check in programs that have one)
workerSuffix :: String
workerSuffix = "~unbox"

hasWorkers :: MProgram -> Bool
hasWorkers p = any (\d -> workerSuffix `List.isSuffixOf` mdName d) (mpClones p)


data UnboxResult = UnboxResult
  { urProgram :: MProgram
  , urStats :: [String]
  , urErrors :: [String]
  }


-- LEAVES ---------------------------------------------------------------------------------------------------------------------------------

data Leaf
  = LCtor String Int (Maybe Key) [Class]   -- constructor, tag, key (Nothing: a forwarded constructor of a case alternative), classes of the arguments
  | LCall CloneId                     -- a tail call of a clone (also the forwarding of a whole matched result)
  | LNeed CloneId                     -- the clone must be a worker (a let bound call whose case is rewritten, so that its results can be forwarded)
  | LUnk Int                          -- CLO-RET 2: a tail call of a function value with this number of arguments
  | LBad String                       -- anything else: the clone is refused


-- | `let v = g args in case v of alts` where `v` is used only as the scrutinee and as a tail leaf of the alternatives (rule 1c output)
fwdLet :: Bool -> MExpr -> Maybe (String, MExpr, [MExpr], [(MPat, MExpr)])
fwdLet slots e =
  case mNode e of
    MLetVal v call body
      | MCall h args <- mNode call, MGlobal _ <- mNode h
      , MCase s alts <- mNode body, MLocal v' <- mNode s, v' == v
      , takesAlts slots alts
      , occurrences v body == 1 + sum [ tailOcc v b | (_, b) <- alts ] -> Just (v, h, args, alts)
    _ -> Nothing


-- | the alternatives have, or (CLO-RET 2) can be given, the form of a site
takesAlts :: Bool -> [(MPat, MExpr)] -> Bool
takesAlts slots alts = isJust (altsOf alts) || slots && opens alts


occurrences :: String -> MExpr -> Int
occurrences v e =
  case mNode e of
    MLocal n | n == v -> 1
    _ -> sum (map (occurrences v) (children e))


-- the occurrences of `v` in tail positions
tailOcc :: String -> MExpr -> Int
tailOcc v e =
  case mNode e of
    MLocal n | n == v -> 1
    MLetVal _ _ b -> tailOcc v b
    MSeq _ b -> tailOcc v b
    MIf bs el -> sum [ tailOcc v b | (_, b) <- bs ] + tailOcc v el
    MCase _ bs -> sum [ tailOcc v b | (_, b) <- bs ]
    _ -> 0


-- | an alternative of a case on a worker result: a constructor pattern with variable or wildcard arguments, or the last wildcard
data AltK = AltK { akTag :: Maybe Int, akVars :: [(Maybe String, Class)], akBody :: MExpr }


altsOf :: [(MPat, MExpr)] -> Maybe [AltK]
altsOf alts =
  do  xs <- mapM one alts
      let lastOk = and [ akTag a /= Nothing | a <- take (length xs - 1) xs ]
      if lastOk && not (null xs) then Just xs else Nothing
  where
    one (MPat _ (PCtor _ t ps), b) = do { vs <- mapM field ps; Just (AltK (Just t) vs b) }
    one (MPat _ PWild, b) = Just (AltK Nothing [] b)
    one _ = Nothing
    field (MPat c (PVar v)) = Just (Just v, c)
    field (MPat c PWild) = Just (Nothing, c)
    field _ = Nothing


callElse :: String
callElse = "call of something else"


data FwdL = FAll CloneId | FCtor String Int [Class]


leavesOfBody :: Bool -> Map.Map CloneId MDef -> MExpr -> [Leaf]
leavesOfBody slots defs = go Map.empty
  where
    callee h args =
      case mNode h of
        MGlobal g | Just d <- Map.lookup g defs, length args == length (mdParams d) -> Just g
        _ -> Nothing
    altFwd _ (MPat _ (PCtor n t ps)) = FCtor n t (map mpRep ps)
    altFwd g _ = FAll g
    go fwd e
      | Just (v, h, args, alts) <- fwdLet slots e, Just g <- callee h args =
          LNeed g : concat [ go (Map.insert v (altFwd g p) fwd) b | (p, b) <- alts ]
      | otherwise =
          case mNode e of
            MLetVal _ _ b -> go fwd b
            MSeq _ b -> go fwd b
            MIf bs el -> concat [ go fwd b | (_, b) <- bs ] ++ go fwd el
            MCase _ bs -> concat [ go fwd b | (_, b) <- bs ]
            MCall h args
              | MCtor n t k <- mNode h -> [LCtor n t (Just k) (map mRep args)]
              | Just g <- callee h args -> [LCall g]
              | slots, Just as <- unknownArgs defs e -> [LUnk (length as)]
              | otherwise -> [LBad callElse]
            MCtor n t k -> [LCtor n t (Just k) []]
            MLocal v | Just (FAll g) <- Map.lookup v fwd -> [LCall g]
                     | Just (FCtor n t cs) <- Map.lookup v fwd -> [LCtor n t Nothing cs]
                     | otherwise -> [LBad "a variable"]
            MLit _ -> [LBad "a literal"]
            MGlobal _ -> [LBad "a global value"]
            MKernel _ _ -> [LBad "a kernel"]
            _ -> [LBad "another expression"]


-- CANDIDATES -----------------------------------------------------------------------------------------------------------------------------

data Worker = Worker
  { wOrig :: CloneId
  , wId :: CloneId
  , wLay :: Layout
  , wFam :: Int
  , wArity :: Int
  , wKey :: Maybe TKey                 -- CLO-RET 2: the layout is that of the type
  }


-- | CLO-RET 2: the pairs (number of arguments, type) that a closure offers and a call wants, and the types of them, in order
data Slots = Slots { sOffers :: Set.Set (Int, TKey), sTypes :: [Canon] }


-- | the analysis: the workers (original id -> worker), the refusal reasons of every other candidate, and what the closures return as slots.
-- CLO-RET 2 (Ficus.Mono.UnboxClosure): with a set of types that have one layout each, a clone whose result is one of them is in the family
-- of its type, and may tail call a function value when a closure offers that type for the number of arguments. The set starts with every
-- type that could have both a closure and a call, and is made smaller until each of its types has both.
-- `others`: the clones that version C took (Ficus.Mono.UnboxVersionC), which are not candidates here.
analyse :: Int -> Caps -> Maybe Types -> Set.Set CloneId -> MProgram -> (Map.Map CloneId Worker, [(CloneId, String)], Slots)
analyse base caps types others prog = settle (Set.map snd (Set.intersection (offers (Map.keys canonAll)) (wants (Map.keys canonAll))))
  where
    clones = mpClones prog
    defs = Map.fromList [ (mdClone d, d) | d <- clones ]
    comps = Graph.stronglyConnComp [ (mdClone d, mdClone d, maybe [] exprRefs (mdBody d)) | d <- clones ]
    bigCycle = Set.fromList (concat [ cs | Graph.CyclicSCC cs <- comps, length cs > 1 ])
    isKnown d = let CloneId n = mdClone d in n >= base
    -- CLO-RET 2: also a clone that Known did not make when it is used as a closure value, for the types with a layout of their own only
    candidates = [ d | d <- clones, isKnown d || Set.member (mdClone d) values, mdKind d == Function, isJust (mdBody d), mdResult d == CRef, Just (mdClone d) /= mpMain prog
                     , not (Set.member (mdClone d) others) ]
    leafInfo = Map.fromList [ (mdClone d, leavesOfBody (isJust types) defs b) | d <- candidates, Just b <- [mdBody d] ]
    leavesFor c = Map.findWithDefault [] c leafInfo
    -- the clones that can have the layout of their type: their constructor leaves fit it, and no site needs one of its fields boxed
    canonAll = Map.fromList
      [ (mdClone d, cn)
      | Just ty <- [types], d <- candidates, Just rt <- [mdResType d], Just cn <- [canonOf ty rt]
      , and [ fitsCanon cn n t fs | LCtor n t _ fs <- leavesFor (mdClone d) ]
      , and [ demoteFields captured [mdClone d] t fs == fs | (t, fs) <- snd (cnKey cn) ] ]
    values = if isJust types then Set.fromList (concat [ valueClones b | d <- clones, Just b <- [mdBody d] ]) else Set.empty
    offers cs = Set.fromList [ (n, cnKey cn) | c <- cs, Set.member c values, Just cn <- [Map.lookup c canonAll], let n = arityOf c, n >= 1, n <= 9 ]
    arityOf c = maybe 0 (length . mdParams) (Map.lookup c defs)
    wants cs = Set.union siteWants (Set.fromList [ (n, cnKey cn) | c <- cs, Just cn <- [Map.lookup c canonAll], LUnk n <- leavesFor c ])
    siteWants = Set.fromList (concat [ sitesOf ty b | Just ty <- [types], d <- clones, Just b <- [mdBody d] ])
    sitesOf ty e =
      [ (length as, cnKey cn) | MCase s alts <- [mNode e], Just as <- [unknownArgs defs s], opens alts, Just cn <- [siteCanon ty alts] ]
      ++ concatMap (sitesOf ty) (children e)
    settle keys =
      let (ws, refusals, offered) = familiesWith keys
          both = Set.intersection offered (wants (Map.keys ws))
          keys' = Set.map snd both
          canons = Map.fromList [ (cnKey cn, cn) | cn <- Map.elems canonAll, Set.member (cnKey cn) keys' ]
      in if keys' == keys then (ws, refusals, Slots both (Map.elems canons)) else settle keys'
    familiesWith keys = (workers, refusals, offers (Map.keys workers))
      where
        canonFor c = case Map.lookup c canonAll of { Just cn | Set.member (cnKey cn) keys -> Just cn; _ -> Nothing }
        keyFor c = fmap cnKey (canonFor c)
        judged = [ d | d <- candidates, isKnown d || isJust (keyFor (mdClone d)) ]
        judgedLeaves = Map.fromList [ (mdClone d, leavesFor (mdClone d)) | d <- judged ]
        firstReason c =
          case Map.lookup c leafInfo of
            Just ls | (r : _) <- concatMap (badLeaf c) ls -> Just ("leaf: " ++ r)
                    | null [ () | LCtor _ _ _ _ <- ls ] && null [ () | LCall _ <- ls ] && null [ () | LUnk _ <- ls ] -> Just "no constructor leaf"
            _ -> Nothing
        badLeaf c l =
          case l of
            LBad x -> [x]
            LUnk _ | not (isJust (canonFor c)) -> [callElse]
            _ -> []
        base0 = Map.fromList
          [ (mdClone d, why)
          | d <- judged
          , let c = mdClone d
          , let why | Set.member c bigCycle = Just "in a call cycle (B)"
                    | Just r <- firstReason c = Just r
                    | otherwise = Nothing ]
        -- the fixpoint: refuse a clone whose tail callee is refused; then the layouts per family, refusing families that do not fit
        loop refused =
          let alive = [ c | (c, Nothing) <- Map.toList (Map.union refused (Map.map (const Nothing) judgedLeaves)) ]
              aliveSet = Set.fromList alive
              callRefusals = [ (c, "tail callee " ++ show' g ++ " is not a worker")
                             | c <- alive, Just ls <- [Map.lookup c leafInfo], g <- [ x | LCall x <- ls ] ++ [ x | LNeed x <- ls ], not (Set.member g aliveSet) ]
              layoutRefusals = if Set.null keys then [] else
                             [ (c, "tail callee " ++ show' g ++ " has another layout") | c <- alive, LCall g <- leavesFor c, keyFor g /= keyFor c ]
              offered = offers alive
              unknownRefusals = [ (c, "leaf: a call of a function value of " ++ show n ++ " arguments, which no closure offers")
                                | c <- alive, Just k <- [keyFor c], LUnk n <- leavesFor c, not (Set.member (n, k) offered) ]
              -- a type that no clone builds a value of (a closure that only calls another one): nothing to gain
              built = Set.fromList [ k | c <- alive, Just k <- [keyFor c], LCtor _ _ _ _ <- leavesFor c ]
              emptyRefusals = [ (c, "no constructor leaf of its type") | c <- alive, Just k <- [keyFor c], not (Set.member k built) ]
              fams = families [ c | c <- alive, not (isJust (keyFor c)) ]
              famRefusals = [ (c, why) | (cs, ls) <- fams, Left why <- [mkLayout (famCtors cs ls)], c <- cs ]
              vecRefusals = if noVecOn then [ (c, "a Vector or Array field") | (cs, ls) <- fams, hasVec (famCtors cs ls), c <- cs ] else []
              new = Map.fromListWith (\_ x -> x) [ (c, Just w) | (c, w) <- callRefusals ++ layoutRefusals ++ unknownRefusals ++ emptyRefusals ++ famRefusals ++ vecRefusals ]
              refused' = Map.union new refused
          in if Map.null new then (refused, fams, alive) else loop refused'
        (refusedFinal, famsFinal, aliveFinal) = loop (Map.map id base0)
        nextId = 1 + maximum (0 : [ n | d <- clones, let CloneId n = mdClone d ])
        typeFams = [ (cs, l, Just k)
                   | k <- Set.toList keys
                   , let cs = [ c | c <- aliveFinal, keyFor c == Just k ]
                   , l : _ <- [[ cnLayout cn | c <- cs, Just cn <- [canonFor c] ]] ]
        famList = [ (cs, l, Nothing) | (cs, ls) <- famsFinal, Right l <- [mkLayout (famCtors cs ls)] ] ++ typeFams
        assigned = zip [0 :: Int ..] famList
        workerIds = Map.fromList (zip (concat [ cs | (_, (cs, _, _)) <- assigned ]) [nextId ..])
        workers = Map.fromList
          [ (c, Worker c (CloneId wid) l fi (arityOf c) k)
          | (fi, (cs, l, k)) <- assigned, c <- cs, Just wid <- [Map.lookup c workerIds] ]
        refusals = [ (c, why) | (c, Just why) <- Map.toList refusedFinal ]
    -- ITER-fix (Ficus.Mono.UnboxCapture): a struct field that a site binds to a reference variable captured by a closure is a reference
    captured = capturedRefFields caps clones
    famCtors cs ls = [ (n, t, k, demoteFields captured cs t fs) | LCtor n t k fs <- ls ]
    hasVec cs = or [ any (\f -> f == CRef && isVecCtor n t) fs | (n, t, _, fs) <- cs ]
    isVecCtor n t = any (\u -> any (\(n', t', ts) -> n' == n && t' == t && any mentionsVec ts) (usCtors u)) (Map.elems (mpUnions prog))
    mentionsVec ty = case ty of
      TyCon nm as -> "Vector" `List.isInfixOf` nm || "Array" `List.isInfixOf` nm || any mentionsVec as
      TyFun a b -> mentionsVec a || mentionsVec b
      TyRecord fs -> any (mentionsVec . snd) fs
      TyTuple xs -> any mentionsVec xs
      TyUnit -> False
    show' (CloneId n) = "c" ++ show n
    -- families: connected components of the tail call graph among the live clones
    families alive =
      let aliveSet = Set.fromList alive
          edges = [ (c, g) | c <- alive, Just ls <- [Map.lookup c leafInfo], LCall g <- ls, Set.member g aliveSet ]
          adj c = [ g | (a, g) <- edges, a == c ] ++ [ a | (a, g) <- edges, g == c ]
          comps' = Graph.stronglyConnComp [ (c, c, adj c) | c <- alive ]
          groups = [ case x of { Graph.AcyclicSCC c -> [c]; Graph.CyclicSCC cs -> cs } | x <- comps' ]
      in [ (cs, concat [ fromMaybe [] (Map.lookup c leafInfo) | c <- cs ]) | cs <- groups ]


-- REWRITING ------------------------------------------------------------------------------------------------------------------------------

type U = State (Int, Map.Map String Int)

freshN :: String -> U String
freshN stem = do { (k, m) <- get; put (k + 1, m); return (stem ++ "@@" ++ show k) }

bump :: String -> U ()
bump key = modify' (\(k, m) -> (k, Map.insertWith (+) key 1 m))


data Cx = Cx
  { cxWork :: Map.Map CloneId Worker
  , cxCaps :: Caps
  , cxDefs :: Map.Map CloneId MDef
  , cxTypes :: Maybe Types                                    -- CLO-RET 2: Nothing: off
  , cxUnflat :: Map.Map (Int, TKey) (CloneId, Layout)         -- the clone that takes a cell of the type apart
  , cxCells :: Map.Map TKey (CloneId, Layout)                 -- the same for the types of version C (Ficus.Mono.UnboxVersionC), for any cell
  }

-- | in the tail positions of a worker: the reference filler slots the branch may take for its own fillers, and the forwardable variables
data Env = Env
  { eFill :: [String]
  , eFwd :: Map.Map String Fwd
  }

-- | what the let bound scrutinee `v` stands for in an alternative: the whole matched struct (a default alternative), or the constructor of the
-- alternative with the arguments rebuilt from its slots
data Fwd = FwdAll [MExpr] | FwdCtor String Int [MExpr]

emptyEnv :: Env
emptyEnv = Env [] Map.empty

type Rec = Env -> MExpr -> U MExpr


mapChildren :: (MExpr -> U MExpr) -> MExpr -> U MExpr
mapChildren go (MExpr c node) = MExpr c <$>
  case node of
    MCall f args -> MCall <$> go f <*> mapM go args
    MLam ps b -> MLam ps <$> go b
    MIf arms el -> MIf <$> mapM (\(a, b) -> (,) <$> go a <*> go b) arms <*> go el
    MLetVal x v b -> MLetVal x <$> go v <*> go b
    MSeq a b -> MSeq <$> go a <*> go b
    MCase sc bs -> MCase <$> go sc <*> mapM (\(p, b) -> (,) p <$> go b) bs
    MAccess x f i -> (\x' -> MAccess x' f i) <$> go x
    MUpdate x fs -> MUpdate <$> go x <*> mapM (\(f, v) -> (,) f <$> go v) fs
    MRecord fs -> MRecord <$> mapM (\(f, v) -> (,) f <$> go v) fs
    MTuple xs -> MTuple <$> mapM go xs
    MList xs -> MList <$> mapM go xs
    _ -> pure node


-- | a call of a worker's original clone with all its arguments
workerCall :: Cx -> MExpr -> Maybe (Worker, MExpr, [MExpr])
workerCall cx e =
  case mNode e of
    MCall h args | MGlobal g <- mNode h, Just w <- Map.lookup g (cxWork cx), length args == wArity w -> Just (w, h, args)
    _ -> Nothing


-- | T5-E1 (Ficus.Mono.UnboxBoxedField): no site where a pattern takes a struct out of a reference slot
fitsSite :: Layout -> [AltK] -> Bool
fitsSite lay aks =
  not (bindsStructFromRef (\t -> cFields <$> Map.lookup t (lCtors lay)) [ (akTag a, map (\(v, c) -> c <$ v) (akVars a)) | a <- aks ])


-- | the alternatives of a site on slots of this layout, when they have the form of one or (CLO-RET 2) can be given it
siteAlts :: Cx -> Layout -> [(MPat, MExpr)] -> U (Maybe [AltK])
siteAlts cx lay alts
  | Just aks <- altsOf alts, fitsSite lay aks = return (Just aks)
  | isJust (cxTypes cx), opens alts =
      do  alts' <- openAlts (freshN "ubp") (\t -> cFields <$> Map.lookup t (lCtors lay)) alts
          bump "opened sites"
          return (case altsOf alts' of { Just aks | fitsSite lay aks -> Just aks; _ -> Nothing })
  | otherwise = return Nothing


-- | a scrutinee that can be had as slots: the layout, the call, and the alternatives. A call of a worker's original clone, or (CLO-RET 2,
-- Ficus.Mono.UnboxClosure) of a function value whose type some closure offers as slots
slotsScrutinee :: Cx -> MExpr -> [(MPat, MExpr)] -> U (Maybe (Layout, U MExpr, [AltK]))
slotsScrutinee cx s alts0
  | Just (w, h, args) <- workerCall cx s = fmap ((,,) (wLay w) (callWorker cx w h args)) <$> siteAlts cx (wLay w) alts
  | Just ty <- cxTypes cx, not (Map.null (cxUnflat cx)), Just as <- unknownArgs (cxDefs cx) s, opens alts
  , Just cn <- siteCanon ty alts, Just (u, lay) <- Map.lookup (length as, cnKey cn) (cxUnflat cx) =
      do  bump "closure sites"
          fmap ((,,) lay (unflatCall cx u lay s)) <$> siteAlts cx lay alts
  | otherwise = return Nothing
  where alts = if versionCOn && isJust (cxTypes cx) then tidyDefault (cxCaps cx) alts0 else alts0


callWorker :: Cx -> Worker -> MExpr -> [MExpr] -> U MExpr
callWorker cx w h args =
  do  args' <- mapM (rwNT cx) args
      return (MExpr (lRes (wLay w)) (MCall (MExpr (mRep h) (MGlobal (wId w))) args'))


-- | CLO-RET 2: the slots of what a call of a function value returns
unflatCall :: Cx -> CloneId -> Layout -> MExpr -> U MExpr
unflatCall cx u lay e =
  do  e' <- mapChildren (rwNT cx) e
      return (MExpr (lRes lay) (MCall (MExpr CRef (MGlobal u)) [e']))


-- | no tail conversion: only the sites, in any position
rwNT :: Cx -> MExpr -> U MExpr
rwNT cx e =
  case mNode e of
    MCase s alts ->
      do  found <- slotsScrutinee cx s alts
          case found of
            Just (lay, callE, aks) ->
              do  bump "sites"
                  site cx (\_ b -> rwNT cx b) emptyEnv (mRep e) Nothing lay callE aks
            Nothing -> mapChildren (rwNT cx) e
    _ -> mapChildren (rwNT cx) e


-- | a tail position of the worker `cur`
rwTL :: Cx -> Worker -> Rec
rwTL cx cur env e
  | isCell = tailC
  | otherwise =
      case fwdLet (isJust (cxTypes cx)) e of
        Just (v, h, args, alts)
          | MGlobal g <- mNode h, Just w <- Map.lookup g (cxWork cx), length args == wArity w ->
              do  found <- siteAlts cx (wLay w) alts
                  case found of
                    Just aks ->
                      do  bump "sites"
                          bump "forward sites"
                          site cx self env rc (Just v) (wLay w) (callWorker cx w h args) aks
                    Nothing -> plain
        _ -> plain
  where
    lay = wLay cur
    rc = lRes lay
    self = rwTL cx cur
    retag node = MExpr rc node
    isCell = isJust cells
    cells = wKey cur >>= \k -> Map.lookup k (cxCells cx)
    -- version C (Ficus.Mono.UnboxVersionC): a result that is given on whole after a match; slots of other argument classes; cells
    tailC =
      case (forwarded (cxCaps cx) e, mNode e) of
        (Just (v, call, alts), _)
          | Just (w, h, args) <- workerCall cx call, wKey w == wKey cur || inCtors v alts -> givenOn v (wLay w) (callWorker cx w h args) alts
          | Just as <- unknownArgs (cxDefs cx) call, Just k <- keyGiven v alts, Just (u, ulay) <- Map.lookup (length as, k) (cxUnflat cx) -> givenOn v ulay (unflatCall cx u ulay call) alts
        (_, MLetVal n v b) | MLocal n' <- mNode b, n' == n -> self env v
        (_, MCall h _)
          | MCtor _ _ _ <- mNode h -> plain
          | Just (w, h', args') <- workerCall cx e ->
              if wKey w == wKey cur then plain else
              if fmap fst (wKey w) /= fmap fst (wKey cur) then cell else
                do  found <- siteAlts cx (wLay w) (identityAlts lay)
                    bump "slots of other classes"
                    case found of
                      Just aks -> site cx self env rc Nothing (wLay w) (callWorker cx w h' args') aks
                      Nothing -> cell
          | Just as <- unknownArgs (cxDefs cx) e, Just k <- wKey cur, Map.member (length as, k) (cxUnflat cx) -> plain
          | otherwise -> cell
        (_, MLocal v) | Map.member v (eFwd env) -> plain
                      | otherwise -> cell
        (_, node) | descends node -> plain
                  | otherwise -> cell
    descends node = case node of { MLetVal _ _ _ -> True; MSeq _ _ -> True; MIf _ _ -> True; MCase _ _ -> True; MCtor _ _ _ -> True; _ -> False }
    givenOn v slay callE alts =
      do  found <- siteAlts cx slay alts
          case found of
            Just aks -> bump "sites" >> bump "forward sites" >> site cx self env rc (Just v) slay callE aks
            Nothing -> plain
    kindOf v alts = maybe Unclear (\ty -> givenKind ty v alts) (cxTypes cx)
    inCtors v alts = case kindOf v alts of { InCtors _ -> True; _ -> False }
    keyGiven v alts = case kindOf v alts of { OneType -> wKey cur; InCtors k -> k; Unclear -> Nothing }
    -- the leaf is a cell: `unflat` takes it apart
    cell =
      case cells of
        Just (u, ulay) ->
          do  e' <- rwNT cx e
              bump "cell leaves"
              return (MExpr (lRes ulay) (MCall (MExpr CRef (MGlobal u)) [e']))
        Nothing -> bump "ERROR no unflat" >> return e
    plain =
      case mNode e of
        MLetVal n v b -> do { v' <- rwNT cx v; b' <- self env b; return (retag (MLetVal n v' b')) }
        MSeq a b -> do { a' <- rwNT cx a; b' <- self env b; return (retag (MSeq a' b')) }
        MIf bs el ->
          do  bs' <- mapM (\(c, b) -> (,) <$> rwNT cx c <*> self env b) bs
              el' <- self env el
              return (retag (MIf bs' el'))
        MCase s alts ->
          do  found <- slotsScrutinee cx s alts
              case found of
                Just (slay, callE, aks) ->
                  do  bump "sites"
                      site cx self env rc Nothing slay callE aks
                Nothing ->
                  do  s' <- rwNT cx s
                      alts' <- mapM (\(p, b) -> (,) p <$> self env b) alts
                      return (retag (MCase s' alts'))
        MCall h args
          | MCtor n t k <- mNode h -> leafCtor cx lay env n t k args
          | Just (w, h', args') <- workerCall cx e ->
              do  when (wFam w /= wFam cur) (bump "ERROR family mismatch")
                  callE <- callWorker cx w h' args'
                  bump "tail calls"
                  return callE
          | Just as <- unknownArgs (cxDefs cx) e, Just k <- wKey cur, Just (u, ulay) <- Map.lookup (length as, k) (cxUnflat cx) ->
              do  bump "closure tail calls"
                  unflatCall cx u ulay e
        MCtor n t k -> leafCtor cx lay env n t k []
        MLocal v | Just (FwdAll slots) <- Map.lookup v (eFwd env) ->
          do  bump "forwarded results"
              return (retag (MTuple slots))
                 | Just (FwdCtor n t as) <- Map.lookup v (eFwd env) ->
          do  bump "forwarded constructors"
              leafCtor cx lay env n t (Key []) as
        _ -> do { bump ("ERROR unconverted tail leaf in c" ++ (let CloneId n = wOrig cur in show n) ++ ": " ++ take 60 (show (mNode e))); return e }


-- | a tail constructor leaf: the struct of the worker's family
leafCtor :: Cx -> Layout -> Env -> String -> Int -> Key -> [MExpr] -> U MExpr
leafCtor cx lay env _n t _k args0 =
  case Map.lookup t (lCtors lay) of
    Nothing -> bump "ERROR constructor not in layout" >> return (MExpr (lRes lay) (MTuple []))
    Just ct ->
      flatten cx (zip args (fieldClasses (cFields ct) args)) $ \leaves ->
        do  let assigned = Map.fromList (zip (cSlots ct) leaves)
                refSlots = [ j | (j, c) <- zip [0 :: Int ..] (lAll lay), c == CRef, not (Map.member j assigned), j /= lTag lay ]
                pool = if identOn then eFill env else []
                taken = Map.fromList (zip refSlots pool)
            mapM_ (const (bump "filler forwards")) (Map.elems taken)
            mapM_ (const (bump "fresh filler")) (drop (length pool) refSlots)
            let slot j c
                  | j == lTag lay = MExpr CEnum (MLit (LInt (fromIntegral t)))
                  | Just x <- Map.lookup j assigned = x
                  | c == CRef, Just v <- Map.lookup j taken = local CRef v
                  | otherwise = filler c
            return (MExpr (lRes lay) (MTuple [ slot j c | (j, c) <- zip [0 ..] (lAll lay) ]))
      where
        -- version C: the struct result of a known call for a struct field, not its box
        args | Map.null (cxCells cx) || length (cFields ct) /= length args0 = args0
             | otherwise = zipWith (\f a -> case f of { CStruct _ -> asStruct (cxDefs cx) a; _ -> a }) (cFields ct) args0


-- | ITER-b: the class each argument of a constructor is flattened at: the field's class in the layout, which the leaves of the sites gave.
-- It differs from the argument's class only where bindField made a reference pattern variable the struct of its field after the layout
-- was made (the field is one reference leaf there, and the generator boxes the struct); elsewhere the two are equal.
fieldClasses :: [Class] -> [MExpr] -> [Class]
fieldClasses fs args
  | length fs == length args = zipWith (\f a -> case (f, mRep a) of { (CRef, CStruct _) -> CRef; (_, c) -> c }) fs args
  | otherwise = map mRep args


-- | the arguments of a constructor as atoms, one per leaf, in order (the arguments are evaluated in order, as in the cell). A struct inside a
-- struct is a boxed leaf (a reference), as the class of the container says; the expression keeps its own class and the generator adapts it.
-- ITER-b: each argument is flattened at the class of its field in the layout (fieldClasses).
flatten :: Cx -> [(MExpr, Class)] -> ([MExpr] -> U MExpr) -> U MExpr
flatten cx args0 k0 = many args0 k0
  where
    many [] k = k []
    many ((a, c) : rest) k = one a c (\ls -> many rest (\more -> k (ls ++ more)))
    one a c k =
      case c of
        CStruct fs ->
          case mNode a of
            MRecord xs | length xs == length fs -> many (zip (map snd xs) fs) k
            MTuple xs | length xs == length fs -> many (zip xs fs) k
            MLetVal x v b ->
              do  v' <- rwNT cx v
                  inner <- one b c k
                  return (MExpr (mRep inner) (MLetVal x v' inner))
            _ ->
              do  a' <- rwNT cx a
                  (bindIt, s) <- case mNode a' of
                                   MLocal n -> return (id, n)
                                   _ -> do { t <- freshN "ubv"; return (\b -> MExpr (mRep b) (MLetVal t a' b), t) }
                  (pat, vars) <- patOf c
                  inner <- k vars
                  return (bindIt (MExpr (mRep inner) (MCase (local c s) [(pat, inner)])))
        _ ->
          do  a' <- rwNT cx a
              case mNode a' of
                MLocal _ -> k [a']
                MLit _ -> k [a']
                MCtor _ _ _ -> k [a']
                _ -> do { t <- freshN "ubv"; inner <- k [local (mRep a') t]; return (MExpr (mRep inner) (MLetVal t a' inner)) }
    -- a pattern that binds every leaf of a struct class to a variable
    patOf c =
      case c of
        CStruct fs ->
          do  parts <- mapM patOf fs
              return (MPat c (PTuple (map fst parts)), concatMap snd parts)
        _ -> do { v <- freshN "ubl"; return (MPat c (PVar v), [local c v]) }


-- | a case on a worker call: the worker is called, the slots are bound, the tag selects the alternative
site :: Cx -> Rec -> Env -> Class -> Maybe String -> Layout -> U MExpr -> [AltK] -> U MExpr
site cx rec env cls fwdVar lay slotsCall alts =
  do  names <- forM (zip [0 :: Int ..] (lAll lay)) (\(j, _) -> freshN (if j == lTag lay then "ubt" else "ubs"))
      let slotsE = [ local c n | (c, n) <- zip (lAll lay) names ]
          tagV = names !! lTag lay
          fwdAll = maybe (eFwd env) (\v -> Map.insert v (FwdAll slotsE) (eFwd env)) fwdVar
      callE <- slotsCall
      parts <- forM alts $ \ak ->
        case akTag ak of
          Nothing ->
            do  b <- rec env { eFill = [], eFwd = fwdAll } (akBody ak)
                return [(Nothing, b)]
          Just t | Just ct <- Map.lookup t (lCtors lay) ->
            do  let mine = Set.fromList (cSlots ct)
                    fills = [ names !! j | (j, c) <- zip [0 ..] (lAll lay), c == CRef, j /= lTag lay, not (Set.member j mine) ]
                    fieldLeaves = splitLeaves (cFields ct) [ slotsE !! j | j <- cSlots ct ]
                    argsOf = [ rebuild c ls | (c, ls) <- zip (cFields ct) fieldLeaves ]
                    fwdK = maybe (eFwd env) (\v -> Map.insert v (FwdCtor (cName ct) t argsOf) (eFwd env)) fwdVar
                b <- rec env { eFill = fills, eFwd = fwdK } (akBody ak)
                -- the fields: the pattern variables take the slots of the constructor
                let binds = [ (x, c, fc, leaves) | (((Just x, c), leaves), fc) <- zip (zip (akVars ak) fieldLeaves) (cFields ct), usedIn (cxCaps cx) x b ]
                    b' = foldr bindField b binds
                when (any (\(x, c, fc, _) -> boxedStruct c fc && not (argOnly x (dropAliasesOf x b))) binds)
                     (bump "ERROR reference pattern variable of a struct field")
                return [(Just t, b')]
          Just _ -> return []
      let alts' = concat parts
          dispatch =
            case alts' of
              [(_, b)] -> b
              _ -> MExpr cls (MCase (local CEnum tagV)
                                [ (MPat CEnum (case mt of { Just t | i < length alts' - 1 -> PCtor (maybe "#tag" tagName (Map.lookup t (lCtors lay))) t []; _ -> PWild }), b)
                                | (i, (mt, b)) <- zip [0 :: Int ..] alts' ])
      return (MExpr cls (MCase callE [(slotPattern lay names dispatch, dispatch)]))


-- | a pattern variable bound to the leaves of its field. ITER-b: the constructor sites gave a struct to a field that the pattern binds as a
-- reference (an unconstrained variable: `next` of `Yield a next` once Ficus.Mono.IterState has made the state a struct). The variable is
-- the struct, rebuilt at the field's class, and its uses take that class; each is an argument (checked: an ERROR otherwise), which the
-- generator converts to the class the callee or the container holds. Before, the variable was bound to the first leaf of the struct.
bindField :: (String, Class, Class, [MExpr]) -> MExpr -> MExpr
bindField (x, c, fc, leaves) acc
  | boxedStruct c fc = MExpr (mRep acc) (MLetVal x (rebuild fc leaves) (reclassLocals (Map.singleton x fc) (dropAliasesOf x acc)))
  | otherwise = MExpr (mRep acc) (MLetVal x (rebuild c leaves) acc)


-- | `let y = x in b` (an alias that Inline left) becomes b with x for y, transitively
dropAliasesOf :: String -> MExpr -> MExpr
dropAliasesOf x = go Set.empty
  where
    go as e =
      case mNode e of
        MLetVal y v b | MLocal z <- mNode v, z == x || Set.member z as -> go (Set.insert y as) b
        MLocal y | Set.member y as -> e { mNode = MLocal x }
        _ -> e { mNode = mapNode (go as) (mNode e) }


boxedStruct :: Class -> Class -> Bool
boxedStruct c fc = case (c, fc) of { (CRef, CStruct _) -> True; _ -> False }


slotPattern :: Layout -> [String] -> MExpr -> MPat
slotPattern lay names body =
  MPat (lRes lay) (PTuple [ MPat c (if occurs n body then PVar n else PWild) | (c, n) <- zip (lAll lay) names ])


occurs :: String -> MExpr -> Bool
occurs n e =
  case mNode e of
    MLocal m -> m == n
    _ -> any (occurs n) (children e)


-- THE PROGRAM ----------------------------------------------------------------------------------------------------------------------------

unboxProgram :: Int -> MProgram -> UnboxResult
unboxProgram base prog0
  | not unboxOn && not statsOn = UnboxResult prog [] []
  | otherwise = UnboxResult prog' stats errs
  where
    prog = case types of { Just ty | versionCOn -> refineResults (captures (mpClones prog0)) ty prog0; _ -> prog0 }
    caps = captures clones
    types = if unboxOn && closureSlotsOn then Just (typesOf prog0) else Nothing
    -- version C first, then version B for the clones that it leaves
    plan = case types of { Just ty | versionCOn -> Just (planC base caps ty prog); _ -> Nothing }
    (workersB, refusalsB, slotsB) = analyse base caps (if isJust plan then Nothing else types) (maybe Set.empty (Map.keysSet . pcWorkers) plan) prog
    (workers, refusals, slots) =
      case plan of
        Nothing -> (workersB, refusalsB, slotsB)
        Just p ->
          let free0 = 1 + maximum (0 : [ n | d <- clones, let CloneId n = mdClone d ] ++ [ n | w <- Map.elems workersB, let CloneId n = wId w ])
              fam0 = 1 + maximum (0 : map wFam (Map.elems workersB))
              fams = Map.fromList (zip (Set.toList (Set.fromList (map cnKey (Map.elems (pcWorkers p))))) [fam0 ..])
              taken = Map.fromList
                [ (c, Worker c (CloneId n) (cnLayout cn) (Map.findWithDefault 0 (cnKey cn) fams) (maybe 0 (length . mdParams) (Map.lookup c defs)) (Just (cnKey cn)))
                | (n, (c, cn)) <- zip [free0 ..] (Map.toList (pcWorkers p)) ]
          in ( Map.union taken workersB, refusalsB ++ pcRefused p
             , Slots (pcOffers p) (Map.elems (Map.fromList [ (cnKey cn, cn) | cn <- Map.elems (pcWorkers p) ])) )
    clones = mpClones prog
    defs = Map.fromList [ (mdClone d, d) | d <- clones ]
    cx = Cx workers caps defs types (Map.fromList [ ((n, k), (u, cnLayout cn)) | (n, k) <- Set.toList (sOffers slots), (_, cn, u, _) <- slotTypes, cnKey cn == k ])
            (if isJust plan then Map.fromList [ (cnKey cn, (u, cnLayout cn)) | (_, cn, u, _) <- slotTypes ] else Map.empty)
    ((converted, slotClones), (_, counters)) = runState ((,) <$> mapM convert clones <*> mapM slotPair slotTypes) (0, Map.empty)
    newClones = kept (concat converted ++ concat slotClones)
    -- version C: a type may need no `unflat`, and no `box` when no closure returns it; a clone whose every use takes the slots needs no wrapper
    kept cs
      | not (isJust plan) = cs
      | otherwise =
          let used = Set.fromList (concat [ exprRefs b ++ mdNeeds d | d <- cs, Just b <- [mdBody d] ])
              held = Set.unions [ used, Set.fromList (Map.elems (mpMembers prog)), Map.keysSet (scWorkers slotTable), Set.fromList (Map.elems (scBox slotTable)), Set.fromList [ o | d <- cs, Just o <- [mdLifted d] ] ]
              made = Set.fromList (concat [ [u, b] | (_, _, u, b) <- slotTypes ])
              spare d = (Map.member (mdClone d) workers || Set.member (mdClone d) made) && not (Set.member (mdClone d) held) && Just (mdClone d) /= mpMain prog
          in [ d | d <- cs, not (spare d) ]
    prog' = if unboxOn && not (Map.null workers) then prog { mpClones = newClones, mpSlots = slotTable } else prog
    -- CLO-RET 2: for each type that closures return as slots its number, the clone that takes a cell apart and the one that builds it
    slotTypes = [ (i, cn, CloneId (free + 2 * i), CloneId (free + 2 * i + 1)) | (i, cn) <- zip [0 :: Int ..] (sTypes slots) ]
    free = 1 + maximum (0 : [ n | d <- clones, let CloneId n = mdClone d ] ++ [ n | w <- Map.elems workers, let CloneId n = wId w ])
    -- the closures with a typed entry: the worker and the number of the type
    typedEntries = Map.fromList [ (c, (wId w, i)) | (c, w) <- Map.toList workers, Set.member c values, Just k <- [wKey w], Set.member (wArity w, k) (sOffers slots)
                                                  , (i, cn, _, _) <- slotTypes, cnKey cn == k ]
    entered = Map.elems typedEntries
    flatUsed = Set.fromList (concat [ exprRefs b | d <- concat converted, Just b <- [mdBody d] ])
    slotTable = SlotClosures
      { scTypes = Map.fromList [ (i, rt) | (i, cn, u, _) <- slotTypes, Set.member u flatUsed || i `elem` map snd entered
                                         , rt : _ <- [[ t | (c, w) <- Map.toList workers, wKey w == Just (cnKey cn), Just t <- [Map.lookup c defs >>= mdResType] ]] ]
      , scWorkers = typedEntries
      , scUnflat = Map.fromList [ (u, i) | (i, _, u, _) <- slotTypes, Set.member u flatUsed ]
      , scBox = Map.fromList [ (i, b) | (i, _, _, b) <- slotTypes, i `elem` map snd entered ]
      , scFlat = if isJust plan then Set.fromList [ lRes (cnLayout cn) | (_, cn, _, _) <- slotTypes ] else Set.empty }
    values = Set.fromList (concat [ valueClones b | d <- clones, Just b <- [mdBody d] ])
    slotPair (_, cn, u, b) =
      do  let lay = cnLayout cn
              slotDef c what p res body = MDef { mdClone = c, mdName = "slots." ++ what ++ "." ++ fst (cnKey cn) ++ workerSuffix, mdKey = Key [], mdKind = Function, mdParams = [p]
                                               , mdResult = res, mdBody = Just body, mdInit = Nothing, mdNeeds = [], mdLifted = Nothing, mdVars = [], mdOwn = []
                                               , mdTwin = Nothing, mdCapsOwned = False, mdResType = Nothing }
              ctorAlt ct =
                do  vs <- mapM (\c -> (,) c <$> freshN "ubf") (cFields ct)
                    leaf <- leafCtor cx lay emptyEnv (cName ct) (cTag ct) (cKey ct) [ local c v | (c, v) <- vs ]
                    return (MPat CRef (PCtor (cName ct) (cTag ct) [ MPat c (PVar v) | (c, v) <- vs ]), leaf)
          -- the parameter is given to a `let` of the body: both clones own what they are called with (Ficus.Mono.Borrow)
          x <- freshN "ubx"
          y <- freshN "uby"
          alts <- mapM ctorAlt (Map.elems (lCtors lay))
          let flat = MExpr (lRes lay) (MLetVal y (local CRef x) (MExpr (lRes lay) (MCase (local CRef y) alts)))
          z <- freshN "ubx"
          t <- freshN "uby"
          cell <- cellOf lay (local (lRes lay) t)
          return [slotDef u "unflat" (x, CRef) (lRes lay) flat, slotDef b "box" (z, lRes lay) CRef (MExpr CRef (MLetVal t (local (lRes lay) z) cell))]
    convert :: MDef -> U [MDef]
    convert d =
      case (mdBody d, Map.lookup (mdClone d) workers) of
        (Just b, Just w) ->
          do  wb <- rwTL cx w emptyEnv b
              let wd = d { mdClone = wId w, mdName = mdName d ++ workerSuffix, mdResult = lRes (wLay w), mdBody = Just wb, mdOwn = [], mdTwin = Nothing, mdCapsOwned = False }
              wrap <- wrapper w d
              return [wd, wrap]
        (Just b, Nothing) -> do { b' <- rwNT cx b; return [d { mdBody = Just b' }] }
        _ -> return [d]
    wrapper w d =
      do  let lay = wLay w
          cell <- cellOf lay (MExpr (lRes lay) (MCall (MExpr CRef (MGlobal (wId w))) [ local c n | (n, c) <- mdParams d ]))
          return d { mdBody = Just cell, mdOwn = [], mdTwin = Nothing }
    errs = if not unboxOn then [] else (if checkOn then checkWorkers workers newClones else []) ++
           [ "unbox: internal error: " ++ k ++ " (" ++ show v ++ "x)" | (k, v) <- Map.toList counters, take 5 k == "ERROR" ]
    cname (CloneId n) = "c" ++ show n
    nameOf c = maybe "?" mdName (Map.lookup c defs)
    classTag' c = case c of { CRef -> "p"; CI64 -> "i"; CF64 -> "d"; CU32 -> "c"; CEnum -> "e"; CUnit -> "u"; CStruct _ -> "S" }
    stats =
      [ "FICUS_UNBOX_STATS: workers " ++ show (Map.size workers) ++ ", refused " ++ show (length refusals) ++ ", base " ++ show base ]
      ++ [ "UNBOX worker " ++ cname c ++ " " ++ nameOf c ++ " as " ++ cname (wId w) ++ " family " ++ show (wFam w) ++ " slots " ++ show (length (lAll (wLay w)))
             ++ " words " ++ show (lWords (wLay w)) ++ " classes " ++ concatMap classTag' (lAll (wLay w))
         | (c, w) <- Map.toList workers ]
      ++ [ "UNBOX slots type " ++ show i ++ " " ++ fst (cnKey cn) ++ " classes " ++ concatMap classTag' (lAll (cnLayout cn)) ++ " arities " ++ show [ n | (n, k) <- Set.toList (sOffers slots), k == cnKey cn ]
             ++ " closures " ++ show (length [ () | (_, i') <- Map.elems (scWorkers slotTable), i' == i ])
         | (i, cn, _, _) <- slotTypes ]
      ++ [ "UNBOX uses " ++ show k ++ ": slots " ++ show a ++ ", cells " ++ show b | Just p <- [plan], (k, (a, b)) <- pcTally p ]
      ++ [ "UNBOX refused " ++ cname c ++ " " ++ nameOf c ++ ": " ++ why | (c, why) <- refusals ]
      ++ [ "UNBOX counter " ++ k ++ " " ++ show v | (k, v) <- Map.toList counters ]
      ++ (if unboxOn then wrapperUses else [])
    wrapperUses =
      let uses = concat [ useKinds b | d <- newClones, Just b <- [mdBody d], not (isWrapper d) ]
          isWrapper d = any (\w -> mdClone d == wOrig w) (Map.elems workers)
          useKinds b =
            case mNode b of
              MCall h args | MGlobal g <- mNode h, Map.member g workers -> (g, "call") : concatMap useKinds args
              MGlobal g | Map.member g workers -> [(g, "value")]
              _ -> concatMap useKinds (children b)
      in [ "UNBOX wrapper uses " ++ cname g ++ " calls " ++ show (length [ () | (g', "call") <- uses, g' == g ])
             ++ " values " ++ show (length [ () | (g', "value") <- uses, g' == g ])
         | g <- Map.keys workers ]


-- | the cell for a value in slots
cellOf :: Layout -> MExpr -> U MExpr
cellOf lay slotsE =
  do  names <- forM (zip [0 :: Int ..] (lAll lay)) (\(j, _) -> freshN (if j == lTag lay then "ubt" else "ubs"))
      let vars = [ local c n | (c, n) <- zip (lAll lay) names ]
          tagV = names !! lTag lay
          alt ct =
            let leaves = splitLeaves (cFields ct) [ vars !! j | j <- cSlots ct ]
                fieldsE = [ rebuild c ls | (c, ls) <- zip (cFields ct) leaves ]
            in if null fieldsE then MExpr CRef (MCtor (cName ct) (cTag ct) (Key []))
               else MExpr CRef (MCall (MExpr CRef (MCtor (cName ct) (cTag ct) (cKey ct))) fieldsE)
          cts = Map.elems (lCtors lay)
          dispatch = case cts of
            [ct] -> alt ct
            _ -> MExpr CRef (MCase (local CEnum tagV)
                              [ (MPat CEnum (if i < length cts - 1 then PCtor (tagName ct) (cTag ct) [] else PWild), alt ct) | (i, ct) <- zip [0 :: Int ..] cts ])
      return (MExpr CRef (MCase slotsE [(slotPattern lay names dispatch, dispatch)]))


-- | FICUS_UNBOX_CHECK: a worker is referred to only as the scrutinee of a case with one tuple pattern that binds every slot with its class,
-- or as a tail leaf of a worker of the same family; every worker body leaf has the result class of the worker
checkWorkers :: Map.Map CloneId Worker -> [MDef] -> [String]
checkWorkers workers clones = concatMap check clones
  where
    byWorker = Map.fromList [ (wId w, w) | w <- Map.elems workers ]
    check d =
      case mdBody d of
        Nothing -> []
        Just b ->
          let me = Map.lookup (mdClone d) byWorker
              errs = walk (isJust me) me b
          in [ "unbox check (" ++ mdName d ++ "): " ++ e | e <- errs ]
    isW e = case mNode e of { MCall h _ | MGlobal g <- mNode h, Map.member g byWorker -> Just g; _ -> Nothing }
    walk tl me e =
      case mNode e of
        MCase s alts
          | Just g <- isW s, Just w <- Map.lookup g byWorker ->
              let ok = case alts of
                         [(MPat c (PTuple ps), _)] -> c == lRes (wLay w) && map mpRep ps == lAll (wLay w) && all plain ps
                         _ -> False
                  plain p = case mpNode p of { PVar _ -> True; PWild -> True; _ -> False }
              in [ "a worker call is not matched by one tuple pattern of its slots" | not ok ]
                 ++ concat [ walk False me a | a <- callArgs s ]
                 ++ concat [ walk tl me b | (_, b) <- alts ]
        MCall _ args
          | Just g <- isW e ->
              [ "a worker call outside a case and not in a tail position of a worker" | not tl ]
              ++ [ "a tail call of a worker of another family" | tl, Just w <- [Map.lookup g byWorker], Just w' <- [me], wFam w /= wFam w' ]
              ++ [ "a tail call whose class is not the result class" | tl, Just w' <- [me], mRep e /= lRes (wLay w') ]
              ++ concat [ walk False me a | a <- args ]
        MTuple _ | tl, Just w <- me, mRep e /= lRes (wLay w) -> ["a tail tuple of the wrong class"]
        MLetVal _ v b -> walk False me v ++ walk tl me b
        MSeq a b -> walk False me a ++ walk tl me b
        MIf bs el -> concat [ walk False me c ++ walk tl me b | (c, b) <- bs ] ++ walk tl me el
        MCase s alts -> walk False me s ++ concat [ walk tl me b | (_, b) <- alts ]
        _ -> concatMap (walk False me) (children e)
    callArgs x = case mNode x of { MCall _ as -> as; _ -> [] }


-- | FICUS_UNBOX_CHECK, after the Rc pass: every call of a worker that is let bound and matched (the form that `case f_w .. of` takes in the counted
-- program; only for a result with a reference leaf: a struct of scalars has no counts) must be matched by a branch that is an `MUnpack` of the result (the struct dies at the match: no dup of a field, no drop of a cell); a
-- worker call anywhere else must be a tail leaf of a worker. Returns (messages, number of unpacked sites)
checkCounted :: MProgram -> ([String], Int)
checkCounted prog = (kernelResults prog ++ concat errs, sum counts)
  where
    workerIds = Set.fromList [ mdClone d | d <- mpClones prog, workerSuffix `List.isSuffixOf` mdName d ]
    (errs, counts) = unzip [ (map (\e -> "unbox check (" ++ mdName d ++ ", after Rc): " ++ e) es, n) | d <- mpClones prog, Just b <- [mdBody d], let (es, n) = walk b ]
    isWorkerCall e = case mNode e of { MCall h _ | MGlobal g <- mNode h, Set.member g workerIds -> True; _ -> False }
    walk :: MExpr -> ([String], Int)
    walk e =
      case mNode e of
        MLetVal t v b
          | isWorkerCall v, refClass (mRep v), MCase sc [(_, br)] <- mNode (stripDrops b), MLocal t' <- mNode sc, t' == t ->
              let (es, n) = walk br
              in case mNode br of
                   MUnpack r _ _ inner | r == t -> let (es', n') = walk inner in (es' ++ es0 v, n' + 1)
                   _ -> (["a worker result is matched by a view branch (fields dup'd, the struct dropped)"] ++ es ++ es0 v, n)
        _ -> let rs = map walk (children e) in (concatMap fst rs, sum (map snd rs))
    es0 v = concatMap fst (map walk (children v))
    stripDrops x = case mNode x of { MDrop _ y -> stripDrops y; MDup _ y -> stripDrops y; _ -> x }


-- | E2 (E1 open point (c), docs/EFFECTS-CHECK.md section 4): no worker for a clone whose result is a kernel type (Task, Cmd, Sub,
-- Program, ProcessId, Router: runtime objects that the scheduler and the dispatch hold and apply through closures, never unions). Rule 2
-- takes only clones whose leaves are constructor applications, and a kernel type has no constructor a program can apply, so this does not
-- happen; the check makes sure. The constructors a worker's result can be are the ones its wrapper builds the cell with.
kernelResults :: MProgram -> [String]
kernelResults prog =
  [ "unbox check (" ++ mdName d ++ "): a worker for a clone whose result is the kernel type " ++ t
  | d <- mpClones prog, not (workerSuffix `List.isSuffixOf` mdName d), Just b <- [mdBody d]
  , any (`Set.member` workerIds) (calls b)
  , n <- ctors b, Just t <- [Map.lookup n ctorType], t `elem` kernelTypeIds ]
  where
    workerIds = Set.fromList [ mdClone d | d <- mpClones prog, workerSuffix `List.isSuffixOf` mdName d ]
    ctorType = Map.fromList [ (n, t) | (t, u) <- Map.toList (mpUnions prog), (n, _, _) <- usCtors u ]
    calls e = [ g | MGlobal g <- [mNode e] ] ++ concatMap calls (children e)
    ctors e = [ n | MCtor n _ _ <- [mNode e] ] ++ concatMap ctors (children e)
