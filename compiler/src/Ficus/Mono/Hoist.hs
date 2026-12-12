{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.Hoist
  ( hoistProgram
  , hoistEnabled
  )
  where


-- HOIST-1 (decided rev 556; S6 elisions ii and i, docs/notes/HOIST-1.md): the test of the count of a vector, lifted out of loops.
--
-- A checked update tests the count of its vector every time (count 1: write in place; otherwise copy). In a self tail loop whose owned
-- vector parameter goes, updated, to its own tail call and is never shared inside the loop, the count is a loop invariant: the loop
-- tests it once at entry (shared: copy it once there, as the first update would have) and its updates need no test. The update of a
-- hot loop is often in a function the loop calls (GOURDON: markStride -> markBit -> Vector.update), so the pass also makes UNIQUE
-- CLONES: a copy of a function whose vector parameter every caller passes unique (`ucAssumed`); a call with a unique vector goes to it.
-- A fresh vector (made by `withCapacity` or `repeat` in the function, elision i) is a root too: its updates and the calls it is
-- passed to are treated the same way.
--
-- Runs on the counted program (after Ficus.Mono.Rc), before the checker. Its result is a set of claims (`mpUnique`) and the unique
-- clones; Ficus.Mono.HoistCheck verifies every claim independently (inside Ficus.Mono.RcCheck); the C generator writes `KnownUnique`
-- updates where the checker's `uniqueExpr` holds, and the test at entry (`fic_vector_own`) for `ucEntry`.
--
-- The search: a FAMILY is a root (a parameter tested at entry, an assumed parameter, a fresh `let`) and the locals derived from it by
-- updates, `let` aliases and calls of unique clones with a unique result. A use that may share a family member (see HoistCheck) drops
-- its root and the clone is walked again. Unique clones are KEYS (clone, assumed positions), found when a family member is passed to
-- an owned reference parameter; a key starts valid with a unique result (optimistic) and is invalidated, or loses its unique result,
-- by its own walk, until nothing changes (a greatest fixpoint). Roots tested at entry are kept only when they BENEFIT (an update is
-- reached, directly or through unique clones) and are SEEN TO BE VECTORS (HoistCheck's evidence rule); fresh roots only when they
-- benefit. FICUS_NO_HOIST=1 turns the pass off.


import Control.Monad (forM, when, zipWithM)
import Control.Monad.State.Strict (State, gets, modify', runState)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Ficus.Mono.Class
import Ficus.Mono.Free (captures, freeVars, patVars)
import Ficus.Mono.HoistCheck (familyUpdate, freshKernel, borrowOk, vectorArg, Pos(..), nonRetaining)
import Ficus.Mono.Ir
import Ficus.Mono.Kernel (vectorKernelId)


-- | the default: a loop copies a shared vector at entry (the rev 556 form); FICUS_HOIST_DISPATCH=1: it dispatches to its unique clone
-- instead (see Ir.UniqueClaim; measured slower: the second copy of each loop defeats GCC's inlining and constant propagation)
hoistCopy :: Bool
hoistCopy = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_HOIST_DISPATCH"))
{-# NOINLINE hoistCopy #-}


-- | FICUS_NO_HOIST=1: no claims, no unique clones (every update tests the count, as before HOIST-1)
hoistEnabled :: Bool
hoistEnabled = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_HOIST"))
{-# NOINLINE hoistEnabled #-}


data Root = RParam Int | RFresh String
  deriving (Eq, Ord, Show)


type KeyU = (CloneId, [Int])


data Status = Valid Bool | Invalid
  deriving (Eq, Show)


-- what one walk of a body found
data St =
  St
    { stFam :: Map.Map String Root          -- the family members and their roots
    , stFail :: Set.Set Root                -- roots whose family is shared somewhere
    , stUpd :: Set.Set Root                 -- roots with a direct update
    , stCalls :: [(Root, KeyU)]             -- calls redirected to a unique clone, by the root of the argument
    , stVec :: Set.Set Root                 -- roots whose parameter itself is a vector argument of a Vector kernel
    , stVecVia :: [(Root, KeyU, Int)]       -- roots whose parameter itself is passed to a unique clone, at that position
    , stNew :: Set.Set KeyU                 -- keys met that the table does not have yet
    , stExitsU :: Bool                      -- every exit is unique
    }


data Cx =
  Cx
    { cxSelf :: CloneId
    , cxOut :: CloneId                      -- the id the body is written for (a unique clone's own id; the clone's for an entry walk)
    , cxRootPos :: [Int]
    , cxParamNames :: Map.Map String Int    -- root parameter names
    , cxDropped :: Set.Set Root
    , cxTable :: Map.Map KeyU Status
    , cxIds :: Map.Map KeyU CloneId         -- the ids of the unique clones (the final rewrite; empty while searching)
    , cxFinal :: Bool                       -- the final rewrite: only the keys in cxIds exist
    }


data Env =
  Env
    { eById :: Map.Map CloneId MDef
    , eCaps :: Map.Map CloneId [(String, Class)]
    , eMain :: Maybe CloneId
    , eNr :: Set.Set (CloneId, Int)        -- the borrowed parameters that never keep their argument (HoistCheck.nonRetaining)
    }


type W a = State St a


-- | the program with its uniqueness claims and unique clones (unchanged when the pass is off or finds nothing)
hoistProgram :: MProgram -> MProgram
hoistProgram program
  | not hoistEnabled = program
  | otherwise =
      let clones = mpClones program
          caps = captures clones
          env = Env (Map.fromList [ (mdClone d, d) | d <- clones ]) caps (mpMain program) (nonRetaining clones caps)
          origins = [ d | d <- clones, Just (mdClone d) /= mpMain program, mdKind d == Function, Maybe.isJust (mdBody d), distinctBinders d ]
          (table, dropped) = search env origins
          -- the final walks: the clones themselves, then the unique clones they reach
          firstId = 1 + maximum (0 : [ n | d <- clones, let CloneId n = mdClone d ])
          -- the loops that test at entry: dispatching (the default) needs the loop's own unique clone
          entryRoots d = [ i | RParam i <- Set.toList (activeRoots env table dropped d Nothing) ]
          dispatchKey d =
            case entryRoots d of
              [] -> Nothing
              rs | Just (Valid _) <- Map.lookup (mdClone d, rs) table -> Just (mdClone d, rs)
              _ -> Nothing
          dispatching = if hoistCopy then Map.empty else Map.fromList [ (mdClone d, k) | d <- origins, Just k <- [dispatchKey d] ]
          plainOrigins = [ d | d <- origins, hoistCopy || null (entryRoots d) ]
          reach = reachable env plainOrigins (Map.elems dispatching) table dropped
          ids = Map.fromList (zip reach (map CloneId [firstId ..]))
          origRes = Map.fromList
                      ([ (mdClone d, (b', claim))
                       | d <- plainOrigins
                       , let (b', st) = walkClone env table (Just ids) dropped d Nothing (mdClone d)
                             claim = UniqueClaim (entryRoots d) [] (Map.keysSet (stFam st)) False Nothing
                       , not (Map.null (stFam st)) ]
                       ++ [ (c, (b, UniqueClaim rs [] Set.empty False (Map.lookup k ids)))
                          | (c, k@(_, rs)) <- Map.toList dispatching, Just d <- [Map.lookup c (eById env)], Just b <- [mdBody d] ])
          uniqueDefs = [ (c, d { mdClone = cu, mdBody = Just b', mdTwin = Nothing, mdCapsOwned = False }, UniqueClaim [] a (Map.keysSet (stFam st)) ur Nothing)
                       | (key@(c, a), cu) <- Map.toList ids, Just d <- [Map.lookup c (eById env)]
                       , let (b', st) = walkClone env table (Just ids) dropped d (Just a) cu
                             ur = Map.lookup key table == Just (Valid True) ]
          byOrigin = Map.fromListWith (flip (++)) [ (c, [d]) | (c, d, _) <- uniqueDefs ]
          clones' = concat [ (case Map.lookup (mdClone d) origRes of { Just (b', _) -> d { mdBody = Just b' }; Nothing -> d })
                             : Map.findWithDefault [] (mdClone d) byOrigin
                           | d <- clones ]
          claims = Map.union (Map.map snd origRes) (Map.fromList [ (mdClone d, u) | (_, d, u) <- uniqueDefs ])
      in program { mpClones = clones', mpUnique = claims }


-- are the names bound in the clone (parameters, lets, patterns, lambdas, unpacks) all different? (the claims are by name)
distinctBinders :: MDef -> Bool
distinctBinders d =
  let ns = map fst (mdParams d) ++ maybe [] binders (mdBody d) in length ns == Set.size (Set.fromList ns)
  where
    binders e =
      (case mNode e of
         MLetVal n _ _ -> [n]
         MCase _ bs -> concatMap (patVars . fst) bs
         MLam ps _ -> map fst ps
         MUnpack _ _ bs _ -> [ n | (n, _, _) <- bs ]
         MSpec _ _ bs _ _ -> [ n | (n, _, _) <- bs ]
         _ -> [])
      ++ concatMap binders (children e)


-- may this clone have a unique copy? (a function of its own: not main, not a closure with captured variables, not a twin)
keyable :: Env -> CloneId -> Bool
keyable env c =
  case Map.lookup c (eById env) of
    Just d -> Just c /= eMain env && mdKind d == Function && Maybe.isJust (mdBody d) && not (mdCapsOwned d)
              && null (Map.findWithDefault [] c (eCaps env)) && distinctBinders d
    Nothing -> False


-- the candidate entry roots of a clone: its owned reference parameters, when it is a self tail loop
entryCandidates :: MDef -> [Int]
entryCandidates d =
  case mdBody d of
    Just b | selfTail b -> [ i | (i, ((_, c), o)) <- zip [0 ..] (zip (mdParams d) (paramOwns d)), c == CRef, o == Owned ]
    _ -> []
  where
    n = length (mdParams d)
    selfTail e =
      case mNode e of
        MIf bs f -> any (selfTail . snd) bs || selfTail f
        MCase _ bs -> any (selfTail . snd) bs
        MLetVal _ _ b -> selfTail b
        MSeq _ b -> selfTail b
        MDup _ b -> selfTail b
        MDrop _ b -> selfTail b
        MUnpack _ _ _ b -> selfTail b
        MSpec _ _ _ _ b -> selfTail b
        MFreeTok _ b -> selfTail b
        MCall (MExpr _ (MGlobal c)) args -> c == mdClone d && length args == n
        _ -> False


-- the roots a walk starts from (parameters; the fresh roots are found by the walk)
activeRoots :: Env -> Map.Map KeyU Status -> Map.Map (CloneId, Maybe [Int]) (Set.Set Root) -> MDef -> Maybe [Int] -> Set.Set Root
activeRoots _ _ dropped d assumed =
  let ps = maybe (entryCandidates d) id assumed
      gone = Map.findWithDefault Set.empty (mdClone d, assumed) dropped
  in Set.fromList [ RParam i | i <- ps, not (Set.member (RParam i) gone) ]


-- THE SEARCH: the table of keys and the roots dropped, per (clone, key positions or Nothing for the clone itself)
search :: Env -> [MDef] -> (Map.Map KeyU Status, Map.Map (CloneId, Maybe [Int]) (Set.Set Root))
search env origins = loop Map.empty Map.empty
  where
    loop table dropped =
      let -- every walk of this round, each repeated with the drops of its own failures until it has none
          walks = [ ((mdClone d, Nothing), settleWalk env table dropped d Nothing) | d <- origins, hasWork d ]
                  ++ [ ((c, Just a), settleWalk env table dropped d (Just a))
                     | ((c, a), Valid _) <- Map.toList table, Just d <- [Map.lookup c (eById env)] ]
          dropped1 = Map.unionWith Set.union dropped (Map.fromList [ (k, gone) | (k, (gone, _)) <- walks, not (Set.null gone) ])
          entryKeys = if hoistCopy then Set.empty
                      else Set.fromList [ (c, rs) | ((c, Nothing), (gone, st)) <- walks
                                                  , let rs = List.nub (List.sort [ i | RParam i <- Map.elems (stFam st), not (Set.member (RParam i) gone) ])
                                                  , not (null rs) ]
          news = Set.union (Set.filter (\k -> not (Map.member k table)) entryKeys) (Set.unions [ stNew st | (_, (_, st)) <- walks ])
          table1 = Map.union (Map.mapWithKey statusOf table)
                             (Map.fromList [ (k, if keyable env (fst k) then Valid True else Invalid) | k <- Set.toList news ])
          statusOf (c, a) st0 =
            case lookup (c, Just a) walks of
              Just (gone, st)
                | any (\i -> Set.member (RParam i) gone) a -> Invalid
                | st0 == Valid True -> Valid (stExitsU st)
              _ -> st0
          settled = table1 == table && dropped1 == dropped
      in if not settled then loop table1 dropped1
         else
           -- once the keys have settled: drop the entry roots without benefit or evidence, and the fresh roots without benefit
           -- (T5-A7: two analyses of the whole program, computed only here)
           let finalWalks = [ (k, st) | (k, (_, st)) <- walks ]
               ben = benefit env finalWalks table
               ev = vecEvidence finalWalks table
               useless = Map.fromList
                           [ (k, bad)
                           | (k@(_, Nothing), st) <- finalWalks
                           , let bad = Set.fromList [ r | r <- List.nub (Map.elems (stFam st))
                                                        , not (Set.member (k, r) ben) || (isParam r && not (Set.member (k, r) ev))
                                                          || not (firstIterOk env (fst k) r) ]
                           , not (Set.null bad) ]
               dropped2 = Map.unionWith Set.union dropped useless
           in if dropped2 == dropped then (table, dropped)
              else loop table dropped2
    hasWork d = not (null (entryCandidates d)) || maybe False hasFresh (mdBody d)
    hasFresh e = isFresh e || any hasFresh (children e)
    isFresh v = case mNode v of { MCall (MExpr _ (MKernel k _)) _ -> freshKernel k; _ -> False }
    isParam r = case r of { RParam _ -> True; _ -> False }


-- HOIST-1b (rev 563): the copy at entry is made only where the first iteration is sure to need it. Every path through the body
-- (to an exit or to the self tail call) must update the vector, or leave by tests that do not read it: a loop bounded by its
-- counters (reverseTo i j, markStride byte to) copies at entry, but a search whose exit or skip depends on the vector's contents
-- (clearUntil: exit when v[i] < 0; write only on a match) keeps today's test in each update, so a loop that exits before its
-- first update copies nothing. An update: a Vector update kernel at the vector's position, or the vector passed to an owned
-- reference parameter of a clone. Reading: a test that mentions the vector (except in Vector.length) or a local computed from it.
-- Only the copy form.
firstIterOk :: Env -> CloneId -> Root -> Bool
firstIterOk env c r =
  case (r, Map.lookup c (eById env)) of
    (RParam i, Just d) | hoistCopy, Just body <- mdBody d, i < length (mdParams d) ->
      go (Set.singleton (fst (mdParams d !! i))) False body
    _ -> True
  where
    mentions names e = any (`Set.member` names) (Map.keys (freeVars (eCaps env) e))
    -- a test reads the contents of the vector; its length is a bound like a counter (fill i v: i >= Vector.length v)
    readsVec names e =
      case mNode e of
        MCall (MExpr _ (MKernel k _)) [MExpr _ (MLocal _)] | k == vectorKernelId "length" -> False
        MLocal x -> Set.member x names
        MGlobal g -> any ((`Set.member` names) . fst) (Map.findWithDefault [] g (eCaps env))
        _ -> any (readsVec names) (children e)
    updates names e =
      (case mNode e of
         MCall (MExpr _ (MKernel k _)) args
           | Just j <- familyUpdate k, j < length args -> mentions names (args !! j)
         MCall (MExpr _ (MGlobal g)) args
           | Just callee <- Map.lookup g (eById env) ->
               or [ mentions names a | (a, ((_, cl), o)) <- zip args (zip (mdParams callee) (paramOwns callee)), cl == CRef, o == Owned ]
         _ -> False)
      || any (updates names) (children e)
    go names rd e =
      case mNode e of
        MIf bs f ->
          let conds = map fst bs
              rds = [ rd || any (readsVec names) (take n conds) | n <- [1 .. length conds] ]
          in and [ go names rdi b | (rdi, (_, b)) <- zip rds bs ] && go names (rd || any (readsVec names) conds) f
        MCase sc brs ->
          let m = readsVec names sc
              names' p = if m then Set.union names (Set.fromList (patVars p)) else names
          in and [ go (names' p) (rd || m) b | (p, b) <- brs ]
        MLetVal x rhs body
          | updates names rhs -> True
          | otherwise -> go (if mentions names rhs then Set.insert x names else names) rd body
        MSeq a b -> updates names a || go names rd b
        MDup _ b -> go names rd b
        MDrop _ b -> go names rd b
        MFreeTok _ b -> go names rd b
        MUnpack _ _ _ b -> go names rd b
        MSpec _ _ _ _ b -> go names rd b
        _ -> updates names e || not rd


-- one walk, repeated with its failed roots dropped (a key's failed assumed root is reported: the key is invalid)
settleWalk :: Env -> Map.Map KeyU Status -> Map.Map (CloneId, Maybe [Int]) (Set.Set Root) -> MDef -> Maybe [Int] -> (Set.Set Root, St)
settleWalk env table dropped d assumed = go (Map.findWithDefault Set.empty (mdClone d, assumed) dropped)
  where
    go gone =
      let (_, st) = walkClone env table Nothing (Map.insert (mdClone d, assumed) gone dropped) d assumed (mdClone d)
          failed = Set.difference (stFail st) (Set.insert (RFresh "") gone)
          assumedFail = [ i | Just a <- [assumed], i <- a, Set.member (RParam i) failed ]
      in if Set.null failed || not (null assumedFail) then (Set.union gone failed, st) else go (Set.union gone failed)


-- the roots (per walk) that reach an update, directly or through the unique clones they are passed to (least fixpoint)
-- With the copy at entry, an entry root does not benefit from a call of a loop that tests the same vector at its own entry (the
-- callee copies it if it must, and only when it is called): a copy at the caller's entry would be made even when the callee is not
-- called (fannkuch's flips: 9! extra copies).
benefit :: Env -> [((CloneId, Maybe [Int]), St)] -> Map.Map KeyU Status -> Set.Set ((CloneId, Maybe [Int]), Root)
benefit env walks table = grow Set.empty
  where
    keyBen s (c, a) = any (\i -> Set.member ((c, Just a), RParam i) s) a && Map.lookup (c, a) table /= Just Invalid
    ownsEntry (c, a) = hoistCopy && maybe False (\d -> any (`elem` entryCandidates d) a) (Map.lookup c (eById env))
    grow s =
      let s' = Set.fromList [ (k, r) | (k, st) <- walks, r <- Set.toList (Set.fromList (Map.elems (stFam st)))
                                     , Set.member r (stUpd st)
                                       || any (\(r2, key) -> r2 == r && keyBen s key && not (snd k == Nothing && ownsEntry key)) (stCalls st) ]
      in if s' == s then s else grow s'


-- the parameter roots seen to be vectors (HoistCheck's evidence rule, on the walks)
vecEvidence :: [((CloneId, Maybe [Int]), St)] -> Map.Map KeyU Status -> Set.Set ((CloneId, Maybe [Int]), Root)
vecEvidence walks table = grow Set.empty
  where
    grow s =
      let s' = Set.fromList [ (k, r) | (k, st) <- walks, r <- Set.toList (Set.fromList (Map.elems (stFam st)))
                                     , Set.member r (stVec st)
                                       || any (\(r2, (c, a), j) -> r2 == r && Map.lookup (c, a) table /= Just Invalid
                                                                  && Set.member ((c, Just a), RParam j) s) (stVecVia st) ]
      in if s' == s then s else grow s'


-- the keys the final bodies call (from the clones themselves and the loops' own unique clones, then transitively)
reachable :: Env -> [MDef] -> [KeyU] -> Map.Map KeyU Status -> Map.Map (CloneId, Maybe [Int]) (Set.Set Root) -> [KeyU]
reachable env origins loops table dropped = go Set.empty (loops ++ [ k | d <- origins, k <- callsOf d Nothing ])
  where
    callsOf d assumed =
      let (_, st) = walkClone env table Nothing dropped d assumed (mdClone d) in [ k | (_, k) <- stCalls st ]
    go seen [] = Set.toList seen
    go seen (k : rest)
      | Set.member k seen = go seen rest
      | otherwise =
          case (Map.lookup k table, Map.lookup (fst k) (eById env)) of
            (Just (Valid _), Just d) -> go (Set.insert k seen) (callsOf d (Just (snd k)) ++ rest)
            _ -> go seen rest


-- THE WALK of one body: the rewritten body (calls redirected to unique clones) and what it found
walkClone :: Env -> Map.Map KeyU Status -> Maybe (Map.Map KeyU CloneId) -> Map.Map (CloneId, Maybe [Int]) (Set.Set Root) -> MDef -> Maybe [Int] -> CloneId -> (MExpr, St)
walkClone env table mids dropped d assumed out =
  let ids = maybe Map.empty id mids
      final = Maybe.isJust mids
      roots = activeRoots env table dropped d assumed
      gone = Map.findWithDefault Set.empty (mdClone d, assumed) dropped
      params = mdParams d
      rootPos = [ i | RParam i <- Set.toList roots ]
      fam0 = Map.fromList [ (fst (params !! i), RParam i) | i <- rootPos ]
      cx = Cx (mdClone d) out rootPos (Map.fromList [ (fst (params !! i), i) | i <- rootPos ]) gone table ids final
      st0 = St fam0 Set.empty Set.empty [] Set.empty [] Set.empty True
      body = maybe (MExpr CRef (MLit LUnit)) id (mdBody d)
      ((b', _), st) = runState (walk env cx d PTail body) st0
  in (b', st)


-- the walk of an expression: the rewritten expression and the root of its value (Nothing: not known unique). `pos`: where the value
-- goes (HoistCheck.Pos: returned, consumed, or elsewhere); the last part of a container is in the position of the container (the
-- shape of CGen's genRet for the tail position).
walk :: Env -> Cx -> MDef -> Pos -> MExpr -> W (MExpr, Maybe Root)
walk env cx d pos e =
  case mNode e of
    MIf bs f ->
      do  bs' <- forM bs (\(c, x) -> do { (c', _) <- sub False c; x' <- walk env cx d pos x; return (c', x') })
          (f', rf) <- walk env cx d pos f
          return (e { mNode = MIf [ (c, x) | (c, (x, _)) <- bs' ] f' }, allSame (map (snd . snd) bs' ++ [rf]))
    MCase s bs ->
      do  (s', _) <- sub False s
          bs' <- forM bs (\(p, x) -> do { x' <- walk env cx d pos x; return (p, x') })
          return (e { mNode = MCase s' [ (p, x) | (p, (x, _)) <- bs' ] }, if null bs then Nothing else allSame (map (snd . snd) bs'))
    MLetVal n v b ->
      do  (v', r) <- sub True v
          famLet cx n r
          (b', rb) <- walk env cx d pos b
          return (e { mNode = MLetVal n v' b' }, rb)
    MSeq a b ->
      do  (a', _) <- sub False a
          (b', rb) <- walk env cx d pos b
          return (e { mNode = MSeq a' b' }, rb)
    MDup vs b ->
      do  mapM_ (failName . fst) vs
          (b', _) <- walk env cx d pos b
          return (e { mNode = MDup vs b' }, Nothing)
    MDrop vs b -> do { (b', rb) <- walk env cx d pos b; return (e { mNode = MDrop vs b' }, rb) }
    MFreeTok t b -> do { failName t; (b', rb) <- walk env cx d pos b; return (e { mNode = MFreeTok t b' }, rb) }
    MUnpack s c bs b -> do { failName s; (b', _) <- walk env cx d pos b; return (e { mNode = MUnpack s c bs b' }, Nothing) }
    MSpec s fcs bs mt b -> do { failName s; (b', _) <- walk env cx d pos b; return (e { mNode = MSpec s fcs bs mt b' }, Nothing) }
    _ ->
      do  (e', r) <- node env cx d pos e
          -- an exit (a tail expression that is not the loop): is the result unique?
          when (pos == PTail && not (selfTailCall cx d e)) (modify' (\s -> s { stExitsU = stExitsU s && Maybe.isJust r }))
          return (e', r)
  where
    sub ok x = walk env cx d (if ok then POk else PNo) x


allSame :: [Maybe Root] -> Maybe Root
allSame rs = case rs of { r : _ | all Maybe.isJust rs -> r; _ -> Nothing }


selfTailCall :: Cx -> MDef -> MExpr -> Bool
selfTailCall cx d x =
  case mNode x of
    MCall (MExpr _ (MGlobal c)) args -> c == cxSelf cx && length args == length (mdParams d)
    _ -> False


-- the nodes that are not tail containers: calls, structures, leaves
node :: Env -> Cx -> MDef -> Pos -> MExpr -> W (MExpr, Maybe Root)
node env cx d pos e =
  case mNode e of
    MLocal n -> do { fam <- gets stFam; when (pos == PNo) (failName n); return (e, Map.lookup n fam) }
    MLit _ -> return (e, Nothing)
    MKernel _ _ -> return (e, Nothing)
    MCtor _ _ _ -> return (e, Nothing)
    MGlobal c -> do { capsHit env c; return (e, Nothing) }
    MCall (MExpr hr (MKernel k key)) args ->
      do  args' <- zipWithM (\j a -> sub (borrowOk k key j) a) [0 :: Int ..] args
          mapM_ (\(j, a) -> case mNode a of
                               MLocal x | vectorArg k j, Just i <- Map.lookup x (cxParamNames cx) ->
                                 modify' (\s -> s { stVec = Set.insert (RParam i) (stVec s) })
                               _ -> return ()) (zip [0 ..] args)
          let e' = e { mNode = MCall (MExpr hr (MKernel k key)) (map fst args') }
          case familyUpdate k of
            Just i | i < length args' ->
              do  let r = snd (args' !! i)
                  maybe (return ()) (\r0 -> modify' (\s -> s { stUpd = Set.insert r0 (stUpd s) })) r
                  return (e', r)
            _ -> return (e', if freshKernel k then Just (RFresh "") else Nothing)
    MCall (MExpr hr (MGlobal c)) args | Just callee <- Map.lookup c (eById env) ->
      do  capsHit env c
          let n = length (mdParams callee)
              owns = paramOwns callee
              full = length args == n
              ownedAt j = j < n && length args <= n && owns !! j == Owned
          args' <- zipWithM (\j a -> sub (ownedAt j || (full && Set.member (c, j) (eNr env))) a) [0 ..] args
          let roots = map snd args'
              plainCall = return (e { mNode = MCall (MExpr hr (MGlobal c)) (map fst args') }, Nothing)
          if pos == PTail && selfTailCall cx d e
            then
              do  -- the loop: every root parameter gets a unique value again
                  mapM_ (\i -> when (Maybe.isNothing (roots !! i)) (failRoot (RParam i))) (cxRootPos cx)
                  return (e { mNode = MCall (MExpr hr (MGlobal (cxOut cx))) (map fst args') }, Nothing)
            else
              do  let ps = [ j | (j, Just _) <- zip [0 ..] roots, full, ownedAt j, snd (mdParams callee !! j) == CRef ]
                      key = (c, ps)
                  if null ps then plainCall else
                    case Map.lookup key (cxTable cx) of
                      Just Invalid -> plainCall
                      _ | cxFinal cx, not (Map.member key (cxIds cx)) -> plainCall
                      status ->
                        do  when (Maybe.isNothing status) (modify' (\s -> s { stNew = Set.insert key (stNew s) }))
                            let rs = [ r | j <- ps, Just r <- [roots !! j] ]
                            modify' (\s -> s { stCalls = [ (r, key) | r <- rs ] ++ stCalls s })
                            mapM_ (\j -> case mNode (args !! j) of
                                           MLocal x | Just i <- Map.lookup x (cxParamNames cx) ->
                                             modify' (\s -> s { stVecVia = (RParam i, key, j) : stVecVia s })
                                           _ -> return ()) ps
                            let target = Map.findWithDefault c key (cxIds cx)
                                unique = status /= Just (Valid False)       -- a key not in the table yet is optimistic
                            return (e { mNode = MCall (MExpr hr (MGlobal target)) (map fst args') }, if unique then Maybe.listToMaybe rs else Nothing)
    MCall f@(MExpr _ (MCtor _ _ _)) args ->
      do  args' <- mapM (sub True) args
          return (e { mNode = MCall f (map fst args') }, Nothing)
    MCall f args ->
      do  (f', _) <- sub False f
          args' <- mapM (sub False) args
          return (e { mNode = MCall f' (map fst args') }, Nothing)
    MLam _ b ->
      do  fam <- gets stFam
          mapM_ failName [ x | x <- Map.keys (freeVars (eCaps env) b), Map.member x fam ]
          return (e, Nothing)
    MAccess r f i -> do { (r', _) <- sub False r; return (e { mNode = MAccess r' f i }, Nothing) }
    -- the fields of a structure are owned: a vector stored there is consumed
    MUpdate r fs ->
      do  (r', _) <- sub False r
          fs' <- mapM (\(f, x) -> do { (x', _) <- sub True x; return (f, x') }) fs
          return (e { mNode = MUpdate r' fs' }, Nothing)
    MRecord fs -> do { fs' <- mapM (\(f, x) -> do { (x', _) <- sub True x; return (f, x') }) fs; return (e { mNode = MRecord fs' }, Nothing) }
    MTuple xs -> do { xs' <- mapM (sub True) xs; return (e { mNode = MTuple (map fst xs') }, Nothing) }
    MList xs -> do { xs' <- mapM (sub True) xs; return (e { mNode = MList (map fst xs') }, Nothing) }
    MOwn x -> do { failLocal x; (x', _) <- walk env cx d PNo x; return (e { mNode = MOwn x' }, Nothing) }
    MReuse t b -> do { failName t; (b', _) <- walk env cx d POk b; return (e { mNode = MReuse t b' }, Nothing) }
    _ -> walk env cx d PNo e
  where
    sub ok x = walk env cx d (if ok then POk else PNo) x


-- a `let`: the name joins the family of its value (a fresh value starts a root of its own, unless that root was dropped)
famLet :: Cx -> String -> Maybe Root -> W ()
famLet cx n r =
  case r of
    Just (RFresh "") | Set.member (RFresh n) (cxDropped cx) -> return ()
                     | otherwise -> modify' (\s -> s { stFam = Map.insert n (RFresh n) (stFam s) })
    Just r0 -> modify' (\s -> s { stFam = Map.insert n r0 (stFam s) })
    Nothing -> return ()


failRoot :: Root -> W ()
failRoot r = modify' (\s -> s { stFail = Set.insert r (stFail s) })


failName :: String -> W ()
failName n = do { fam <- gets stFam; maybe (return ()) failRoot (Map.lookup n fam) }


failLocal :: MExpr -> W ()
failLocal x = case mNode x of { MLocal n -> failName n; _ -> return () }


capsHit :: Env -> CloneId -> W ()
capsHit env c =
  do  fam <- gets stFam
      mapM_ failName [ n | (n, _) <- Map.findWithDefault [] c (eCaps env), Map.member n fam ]
