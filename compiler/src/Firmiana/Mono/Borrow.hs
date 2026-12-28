{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Borrow
  ( OwnCtx(ocFresh)
  , ownCtx
  , inferBorrow
  , ownedVars
  , viewExpr
  , recursiveTypes
  , viewRoot
  )
  where


-- Firmiana, stage (iv) slice S3: borrow inference (docs/STAGE4-PLAN.md, sections 4 and 13).
--
-- Per clone, which reference parameters are *borrowed*: the function only looks at them, the caller keeps the value alive for the
-- whole call and no count is passed. A parameter is OWNED (the function consumes a count) when the body
--
--   * uses it in an owned position: returns it, stores it in a constructor, record, tuple, list or closure, binds it with a `let`,
--     passes it to an owned parameter of a known call, to a closure call or to an owned kernel argument; or
--   * passes it, in a self tail call (a loop), to a borrowed parameter a value that does not stay alive for the whole call: the loop
--     has no "after" in which an owned temporary could be dropped (3.6).
--
-- Everything else is borrowed. Starting from "all borrowed" the inference only ever turns parameters into owned ones, so a plain
-- iteration over all clones reaches the fixed point (the order of the clones does not matter; mutual recursion is covered).
-- A pattern variable that is consumed does NOT make the scrutinee owned (Lean does: it prepares constructor reuse, which is S4).
--
-- `ownedVars` is also the question the Rc pass asks of a case branch: which of the variables the pattern binds are consumed (those
-- get a count of their own at the start of the branch; the others are views into the scrutinee, which stays alive).


import qualified Data.Graph as Graph
import Data.List (zip4)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.BorrowCalls (callerRule, callFacts, isPassed, morePassed, startPassed)
import qualified Firmiana.Mono.BorrowFacts as BorrowFacts
import Firmiana.Mono.BorrowGrow (growOwned)
import Firmiana.Mono.BorrowPath (groupTailOwned, pathRule)
import Firmiana.Mono.BorrowUses (Uses(..), ownedNow, usesOf, viewExpr)
import Firmiana.Mono.Class
import Firmiana.Mono.Free
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (updateKernels)
import Firmiana.Mono.Layout (objSizeClass)
import Firmiana.Mono.Program (modelSeeds)
import Firmiana.Mono.Reuse
import Firmiana.Mono.ReuseTree (cellArgs, treesOn, treeReuses)
import Firmiana.Mono.ReuseYield (freshClones, holdFresh)


data OwnCtx =
  OwnCtx
    { ocClones :: Map.Map CloneId MDef
    , ocCaps :: Map.Map CloneId [(String, Class)]
    , ocFresh :: Set.Set CloneId               -- REUSE-2 2c: the clones whose result is always a new object (Firmiana.Mono.ReuseYield)
    }


ownCtx :: Set.Set CloneId -> Map.Map CloneId [(String, Class)] -> [MDef] -> OwnCtx
ownCtx fresh caps clones = OwnCtx (Map.fromList [ (mdClone d, d) | d <- clones ]) caps fresh


-- | the clones with `mdOwn` inferred; `root` (the `main` value) is left alone
inferBorrow :: Map.Map String UnionShape -> Maybe CloneId -> Map.Map CloneId [(String, Class)] -> [MDef] -> [MDef]
inferBorrow unions root caps clones0
  | hybridRule && pathRule () =
      -- PERF-borrow: the fixed point with the path rule lies below the one without it, which is therefore found by going on from there
      -- REUSE-2 2c: and it is the one without the two rules of that slice, so that `keepTails` sees what any of the three made borrowed
      let narrow = go byCalls cands True everyClone started
      in inOrder (keepTails (go False candsBefore False everyClone narrow) narrow)
  | otherwise = inOrder (go byCalls cands False everyClone started)
  where
    started = Map.fromList [ (mdClone d, start d) | d <- clones0 ]
    -- (the test evaluates the inference here, in its row of FIRMIANA_TIMINGS)
    inOrder defs = if Map.null defs then [] else [ Map.findWithDefault d (mdClone d) defs | d <- clones0 ]
    keepTails before defs =
      let cs = inOrder defs
          more = groupTailOwned sccs before (tailBadOthers (OwnCtx defs caps fresh)) cs
          own d = d { mdOwn = [ if Set.member (mdClone d, i) more then Owned else o | (i, o) <- zip [0 ..] (paramOwns d) ] }
      in if Set.null more then defs else
           let owners = Set.map fst more
           in keepTails before (go byCalls cands True owners (List.foldl' (\m c -> Map.adjust own c m) defs (Set.toList owners)))
    recTypes = recursiveTypes unions
    -- the constructors (name, tag, number of arguments) of these types
    recCtors = Set.fromList [ (n, k, length fs) | (t, u) <- Map.toList unions, Set.member t recTypes, (n, k, fs) <- usCtors u ]
    sccs = sccOf clones0
    -- a call that hands a parameter a value of another class (a struct where a box is expected) makes a fresh box that only an owner drops
    byId = Map.fromList [ (mdClone d, d) | d <- clones0 ]
    mismatched = Set.fromList [ (c, i) | d <- clones0, Just body <- [mdBody d], (c, i) <- mismatches body ]
    mismatches e =
      concatMap mismatches (children e) ++
      (case mNode e of
         MCall h args
           | MGlobal c <- mNode h, Just d <- Map.lookup c byId, mdKind d == Function, length args == length (mdParams d) ->
               [ (c, i) | (i, a, (_, pc)) <- zip3 [0 :: Int ..] args (mdParams d), mRep a /= pc ]
         _ -> [])
    -- E1 step 3 (D-fx-3 amended): the model parameter of the program's `update` is owned whatever its body does (the seed), and it is
    -- an extra root of the update rule
    seeds = modelSeeds root clones0
    updates = Set.union seeds (if updateRule then updateParamsFrom seeds clones0 else Set.empty)
    start d = d { mdOwn = [ if refClass c && not (Set.member (mdClone d, i) mismatched) then Borrowed else Owned | (i, (_, c)) <- zip [0 :: Int ..] (mdParams d) ] }
    fresh = freshClones clones0
    -- the parameters that the reuse rule would own (a property of the bodies alone); REUSE-2 2c: it owns those of them that some call
    -- passes an owned value (Firmiana.Mono.BorrowCalls), which is found along with the ownership. STR-4: the same for the parameters that
    -- the result appends to, or to a part of which (Firmiana.Mono.BorrowGrow)
    cands = candsWith fresh
    candsBefore = if Set.null fresh then cands else candsWith Set.empty          -- no token yields (Firmiana.Mono.ReuseYield)
    candsWith fr = Map.fromList [ (mdClone d, ns) | d <- clones0, mdKind d == Function, let ns = Set.union (if reuseRule then reuseOwned fr caps d else Set.empty) (Map.findWithDefault Set.empty (mdClone d) grown), not (Set.null ns) ]
    grown = growOwned caps clones0
    byCalls = callerRule () && not (Map.null cands)
    facts = callFacts caps clones0
    -- `able`: the candidates to go by. One round after another until no parameter changes; `changed`: the clones that the round before changed. What `step` finds for a
    -- clone depends on the clone, on those its body names and on what its callers pass, so a clone for which none of it changed keeps
    -- what it has. CS-5: `defs` are the clones as they are, and a round takes only those that have something to find; what depends on
    -- the bodies alone is found once (Firmiana.Mono.BorrowFacts)
    go useCalls able onPath changed defs =
      if useCalls
        then rounds able onPath (Just (startPassed facts defs)) (Set.union changed (Map.keysSet able)) defs
        else rounds able onPath Nothing changed defs
    rounds able onPath passed changed defs =
      let ctx = OwnCtx defs caps fresh
          due = List.foldl' (\set c -> List.foldl' (flip Set.insert) set (Map.findWithDefault [] c readers)) changed (Set.toList changed)
          new = [ d' | c <- Set.toList due, Just d <- [Map.lookup c defs], Just d' <- [step able onPath passed ctx d] ]
          changed' = Set.fromList (map mdClone new)
          defs' = List.foldl' (\m d -> Map.insert (mdClone d) d m) defs new
      in if null new then defs else
         case passed of
           Nothing -> rounds able onPath Nothing changed' defs'
           Just p -> let (p', news) = morePassed facts defs' changed' p in rounds able onPath (Just p') (Set.union changed' news) defs'
    everyClone = Set.fromList (map mdClone clones0)
    readers = readersOf clones0
    ctx0 = OwnCtx byId caps fresh
    bodyFacts = Map.fromList [ (mdClone d, BorrowFacts.factsOf (rules d) d body) | d <- clones0, hasStep d, Just body <- [mdBody d] ]
    hasStep d = mdKind d == Function && Just (mdClone d) /= root && any (refClass . snd) (mdParams d)
    rules d = BorrowFacts.Rules (ownedUses ctx0) projRule (if hybridRule then hybridParts recCtors sccs caps d else Set.empty) (handedTo sccs caps)
    updatesOf = Map.fromListWith Set.union [ (c, Set.singleton n) | (c, n) <- Set.toList updates ]
    -- the clone when a parameter of it became owned
    step able onPath passed ctx d =
      case Map.lookup (mdClone d) bodyFacts of
        Just fs | Borrowed `elem` paramOwns d ->
          let open = Set.fromList [ n | ((n, _), Borrowed) <- zip (mdParams d) (paramOwns d) ]
              found = Set.unions [ BorrowFacts.consumed (ocClones ctx) onPath open fs, if BorrowFacts.selfCall fs then tailBad ctx d else Set.empty, reused able passed d
                                 , Map.findWithDefault Set.empty (mdClone d) updatesOf ]
              now = [ if o == Owned || Set.member n found then Owned else Borrowed | ((n, _), o) <- zip (mdParams d) (paramOwns d) ]
          in if now == paramOwns d then Nothing else Just d { mdOwn = now }
        _ -> Nothing
    reused able passed d =
      case (Map.lookup (mdClone d) able, passed) of
        (Nothing, _) -> Set.empty
        (Just ns, Nothing) -> ns
        (Just ns, Just p) -> Set.fromList [ n | (i, (n, _)) <- zip [0 ..] (mdParams d), Set.member n ns, isPassed p (mdClone d) i ]


-- | the clones whose bodies name a clone
readersOf :: [MDef] -> Map.Map CloneId [CloneId]
readersOf clones =
  Map.fromListWith (++) [ (r, [mdClone d]) | d <- clones, r <- Set.toList (Set.fromList (maybe [] exprRefs (mdBody d))) ]


-- OWNED POSITIONS


-- | the variables an expression uses in an owned position (its value is consumed), by the conventions of the Rc pass
ownedVars :: OwnCtx -> MExpr -> Set.Set String
ownedVars ctx = ownedNow (ocClones ctx) . ownedUses ctx


-- | the same before it is known which parameters are owned (CS-5, Firmiana.Mono.BorrowUses)
ownedUses :: OwnCtx -> MExpr -> Uses
ownedUses ctx e =
  let us = usesOf (ocClones ctx) (ocCaps ctx) e
  in if stealRule then us { usAlways = Set.union (calledOnce e) (usAlways us) } else us


{-# NOINLINE stealRule #-}
-- | S6: the rule below is on unless `FIRMIANA_NO_STEAL_RULE=1` (or `FIRMIANA_NO_STEAL=1`, which also turns the owning calls off, `Rc.stealOn`).
-- It was off by default for one build (elmfic64): an array carried in a runtime partial application was then copied on every step.
stealRule :: Bool
stealRule = unsafePerformIO (do { a <- lookupEnv "FIRMIANA_NO_STEAL"; b <- lookupEnv "FIRMIANA_NO_STEAL_RULE"; return (a /= Just "1" && b /= Just "1") })


-- | S6, unique PAP stealing (docs/STAGE4-S6.md): the variables that the expression only CALLS, at most once on every path and at least
-- once: the call can consume the function value (`fmn_ap<n>_own`), so a parameter or a pattern variable used like this is owned and a
-- partial application that nobody else holds gives its arguments to the function. A function value that is called several times (the
-- function of `List.map`) or also passed on stays as it was.
calledOnce :: MExpr -> Set.Set String
calledOnce e0
  | Set.null called = Set.empty
  | otherwise = Map.keysSet (Map.filter (== 1) (paths e0))
  where
    called = heads Set.empty e0
    heads set e =
      let here = case mNode e of
            MCall h _ | MLocal n <- mNode h, mRep h == CRef -> Set.insert n set
            _ -> set
      in List.foldl' heads here (children e)
    -- CS-5: of each called variable that the expression names, the largest number of calls on a path through it: 1, or 2 for more than
    -- one and for a use of another kind (one walk; it was one for each variable, with a search in every node)
    paths :: MExpr -> Map.Map String Int
    paths e =
      case mNode e of
        MLocal v -> only v 2
        MCall h args | MLocal v <- mNode h -> Map.unionWith (\_ _ -> 2) (only v 1) (allOf args)
        MIf bs f -> Map.unionWith plus (allOf (map fst bs)) (oneOf (f : map snd bs))
        MCase sc bs -> Map.unionWith plus (paths sc) (oneOf (map snd bs))
        MLam _ b -> Map.map (const 2) (paths b)
        _ -> allOf (children e)
    only v n = if Set.member v called then Map.singleton v n else Map.empty
    plus a b = min 2 (a + b)
    allOf es = List.foldl' (\m e -> Map.unionWith plus m (paths e)) Map.empty es
    oneOf es = List.foldl' (\m e -> Map.unionWith max m (paths e)) Map.empty es


-- | the variable a view reads (a variable, or the record a field is read from)
viewRoot :: MExpr -> Maybe String
viewRoot e =
  case mNode e of
    MLocal n -> Just n
    MAccess r _ _ -> viewRoot r
    _ -> Nothing


-- TAIL CALLS


-- | the parameters of a clone that must be owned because a self tail call hands a borrowed parameter a value that is not alive for
-- the whole call
tailBad :: OwnCtx -> MDef -> Set.Set String
tailBad ctx d = Set.fromList [ fst (mdParams d !! i) | (_, i) <- tailBadIn ctx (== mdClone d) d ]


-- | the same for the tail calls of other clones: each parameter (clone, position) that is given such a value
tailBadOthers :: OwnCtx -> MDef -> [(CloneId, Int)]
tailBadOthers ctx d = tailBadIn ctx (/= mdClone d) d


tailBadIn :: OwnCtx -> (CloneId -> Bool) -> MDef -> [(CloneId, Int)]
tailBadIn ctx wanted d =
  case mdBody d of
    Nothing -> []
    Just body -> go True env0 body
  where
    params = mdParams d
    env0 = Map.fromList [ (n, o == Borrowed) | ((n, _), o) <- zip params (paramOwns d) ]     -- stable: alive for the whole call
    stable env n = Map.findWithDefault True n env                                              -- a captured variable is borrowed too
    go tl env e =
      case mNode e of
        MIf bs f -> concat (go tl env f : [ go tl env b | (_, b) <- bs ])
        MLetVal n _ b -> go tl (Map.insert n False env) b
        MSeq _ b -> go tl env b
        MDup _ b -> go tl env b
        MDrop _ b -> go tl env b
        MSpec _ _ _ _ b -> go tl env b
        MFreeTok _ b -> go tl env b
        MCase s bs ->
          concat
            [ go tl (foldr (\(v, _) m -> Map.insert v viaScrutinee m) env (patBinders p)) b
            | (p, b) <- bs ]
          where viaScrutinee = case mNode s of { MLocal n -> stable env n; _ -> False }
        MCall h args
          | MGlobal c <- mNode h, wanted c, tl, Just callee <- Map.lookup c (ocClones ctx), mdKind callee == Function, length args == length (mdParams callee) ->
              [ (c, i) | (i, (_, pc), o, a) <- zip4 [0 ..] (mdParams callee) (paramOwns callee) args, o == Borrowed, not (stableArg env pc a) ]
          | MKernel name _ <- mNode h, name `elem` ["elm/core:Basics.and", "elm/core:Basics.or"], [_, b] <- args -> go tl env b
        _ -> []
    stableArg env pc a =
      not (refClass pc) || (mRep a == pc && stableExpr env a)
    stableExpr env a =
      case mNode a of
        MLocal n -> stable env n
        MAccess r _ _ -> stableExpr env r
        MLit _ -> True
        MCtor _ _ _ -> True
        MGlobal c -> maybe False ((== Value) . mdKind) (Map.lookup c (ocClones ctx))
        _ -> False


{-# NOINLINE reuseRule #-}
-- | S4, the default since REUSE-2 2b: a parameter is owned when a case on it is a reuse candidate. `FIRMIANA_BORROW_REUSE=0` turns the
-- rule off (the default of before; it was an experiment then, on with `FIRMIANA_BORROW_REUSE=1`)
reuseRule :: Bool
reuseRule = unsafePerformIO (fmap (/= Just "0") (lookupEnv "FIRMIANA_BORROW_REUSE"))


-- | the parameters of which a case in tail position is a candidate for constructor reuse: the pattern is one constructor (or `::`) with
-- variable arguments, the branch does not use the parameter again and builds an object of the size class of the matched cell.
-- REUSE-2: with the cell trees of slice 2a the pattern is a tree of cells, and the branch a candidate when the specialization of
-- the Rc pass would place the token of one of them (Firmiana.Mono.ReuseTree.treeReuses), after the cells of fresh call results have had
-- theirs (slice 2c, Firmiana.Mono.ReuseYield). `inferBorrow` owns those of them that some call passes an owned value (Firmiana.Mono.BorrowCalls)
reuseOwned :: Set.Set CloneId -> Map.Map CloneId [(String, Class)] -> MDef -> Set.Set String
reuseOwned fresh caps d =
  case mdBody d of
    Nothing -> Set.empty
    Just body ->
      Set.fromList
        [ n
        | (n, p, b) <- reuseCandidates body, n `elem` map fst (mdParams d)
        , let free = freeVars caps b
        , Map.notMember n free
        , if treesOn () then isJust (cellArgs p) && treeReuses (Map.keysSet free) p (holdFresh fresh caps b) else flatReuses p b ]
  where
    flatReuses p b = not (null [ () | Just cell <- [cellOfPat p], Just k <- [objSizeClass (cellFields cell)], Just _ <- [placeToken "tok" k b] ])


{-# NOINLINE hybridRule #-}
-- | The default rule since S5 (planning chat, 11 Nov): the projection rule only for recursion over recursive data (S4b, "hybrid").
-- `FIRMIANA_BORROW_S3=1` selects the S3 rule (no projection rule at all); `FIRMIANA_BORROW_PROJ=1` the full projection rule (a superset);
-- `FIRMIANA_BORROW_REUSE=1` adds the reuse-driven rule to whichever is selected.
hybridRule :: Bool
hybridRule = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_BORROW_S3"))


-- | the custom types that contain themselves (directly, through another custom type, or inside a list, tuple or record field)
recursiveTypes :: Map.Map String UnionShape -> Set.Set String
recursiveTypes unions =
  Set.fromList (concat [ ns | Graph.CyclicSCC ns <- Graph.stronglyConnComp [ (n, n, refsOf u) | (n, u) <- Map.toList unions ] ])
  where
    refsOf u = concat [ concatMap tyRefs fs | (_, _, fs) <- usCtors u ]
    tyRefs t =
      case t of
        TyCon n args -> n : concatMap tyRefs args
        TyFun a b -> tyRefs a ++ tyRefs b
        TyRecord fs -> concatMap (tyRefs . snd) fs
        TyTuple ts -> concatMap tyRefs ts
        TyUnit -> []


-- | for each clone that can reach itself through calls, a number that identifies its group of mutually recursive clones
sccOf :: [MDef] -> Map.Map CloneId Int
sccOf clones =
  Map.fromList (concat [ [ (c, i) | c <- cs ] | (i, Graph.CyclicSCC cs) <- zip [0 :: Int ..] comps ])
  where
    comps = Graph.stronglyConnComp [ (mdClone d, mdClone d, maybe [] exprRefs (mdBody d)) | d <- clones ]


-- | S4b, the hybrid rule: the parameters that Lean's projection rule would own (a pattern variable taken from them is consumed), but
-- only when (1) the parameter is matched against a recursive data type (a list pattern, or a constructor of a custom type that
-- contains itself) and (2) the parameter, or a pattern variable taken from it, is an argument of a call of a recursive function
-- (itself: it recurses over the value; or another one: it hands the parts to a recursion, as `replaceMin` does with `siftdown`).
-- A function that passes the whole parameter on gets it owned by the ordinary rule (an argument of an owned parameter). Everything else (numeric loops, arrays, records
-- and tuples, a single match in a function that does not recurse) stays borrowed.
--
-- PERF-borrow: with `onPath`, and (3) one path through the body does both (Firmiana.Mono.BorrowPath).
--
-- CS-5: here the parameters for which (1) and (2) hold, a property of the bodies; Firmiana.Mono.BorrowFacts asks the rest.
hybridParts :: Set.Set (String, Int, Int) -> Map.Map CloneId Int -> Map.Map CloneId [(String, Class)] -> MDef -> Set.Set String
hybridParts recCtors sccs caps d =
  case mdBody d of
    Just body ->
      let params = Set.fromList (map fst (mdParams d))
          recData = Set.fromList [ n | (n, p) <- matches body, Set.member n params, recPat p ]
          rootOf = roots (Map.fromList [ (n, n) | n <- Set.toList params ]) body
          toRec = Set.fromList [ q | v <- Set.toList (handedTo sccs caps body), Just q <- [Map.lookup v rootOf] ]
      in if Set.null recData then Set.empty else Set.intersection recData toRec
    _ -> Set.empty
  where
    -- every pattern variable taken (through any number of matches) from a parameter, with that parameter
    roots env e =
      case mNode e of
        MCase s bs | MLocal n <- mNode s, Just q <- Map.lookup n env ->
          Map.unions (env : roots env s : [ roots (foldr (\(v, _) m -> Map.insert v q m) env (patBinders p)) b | (p, b) <- bs ])
        _ -> Map.unions (env : map (roots env) (children e))
    matches e =
      (case mNode e of
         MCase s bs | MLocal n <- mNode s -> [ (n, p) | (p, _) <- bs ]
         _ -> [])
      ++ concatMap matches (children e)
    recPat (MPat _ node) =
      case node of
        PCons _ _ -> True
        PNil -> True
        PAlias q _ -> recPat q
        PCtor name tag ps -> Set.member (name, tag, length ps) recCtors
        _ -> False


-- | the variables that an expression gives to a recursion: in the arguments of a call of a recursive function (`sccs`), or S7 part 3:
-- captured by a closure of such a function (a stream: the thunk in the new cell holds the parts of the old one, `merge`); the closure
-- takes a count on it in any case
handedTo :: Map.Map CloneId Int -> Map.Map CloneId [(String, Class)] -> MExpr -> Set.Set String
handedTo sccs caps e0 = closures (calls Set.empty e0) e0
  where
    -- the calls of recursive functions (this one included)
    calls set e =
      let here = case mNode e of
            MCall h args | MGlobal c <- mNode h, Map.member c sccs -> List.foldl' (\s a -> Set.union (Map.keysSet (freeVars caps a)) s) set args
            _ -> set
      in List.foldl' calls here (children e)
    -- the closure values of functions of a recursive group
    closures set e
      | not hybridCloRule = set
      | otherwise =
          case mNode e of
            MCall h args | MGlobal _ <- mNode h -> List.foldl' closures set args
            MGlobal c | Map.member c sccs -> List.foldl' (\s (v, vc) -> if refClass vc then Set.insert v s else s) set (Map.findWithDefault [] c caps)
            _ -> List.foldl' closures set (children e)


{-# NOINLINE hybridCloRule #-}
-- | S7 part 3: the closure clause of the hybrid rule is on unless `FIRMIANA_NO_HYBRID_CLO=1`
hybridCloRule :: Bool
hybridCloRule = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_HYBRID_CLO"))


{-# NOINLINE updateRule #-}
-- | S6: the update rule is on unless `FIRMIANA_NO_UPDATE_RULE=1`
updateRule :: Bool
updateRule = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_UPDATE_RULE"))


-- | S6, the update rule (docs/STAGE4-S6.md): a parameter is owned when it, a pattern variable taken from it (through any number of
-- matches) or a field read from it is UPDATED: it is the array of `JsArray.unsafeSet` or `JsArray.push` (the kernels that write in place
-- when their array is unique), or an argument for a parameter that is itself updated (so the rule follows the array through
-- `Array.set`, `setHelp`, `push`, a user's wrapper type or a loop). Without it the hybrid rule leaves `Array.set arr` borrowed (a
-- single match in a function that does not recurse), the caller keeps its count and every update copies.
-- The result: the updated parameters of every clone (a fixed point over all clones, independent of the other rules).
updateParamsFrom :: Set.Set (CloneId, String) -> [MDef] -> Set.Set (CloneId, String)
updateParamsFrom seeds clones = go (Map.keysSet byId) seeds
  where
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    readers = readersOf clones
    -- CS-5: after the first round only the clones that name one with a new updated parameter can find more
    go due set =
      let new = [ x | c <- Set.toList due, Just d <- [Map.lookup c byId], mdKind d == Function, Just body <- [mdBody d]
                    , q <- found set (Map.fromList [ (n, n) | (n, pc) <- mdParams d, refClass pc ]) body, let x = (c, q), not (Set.member x set) ]
      in if null new then set else
           go (Set.fromList (concat [ Map.findWithDefault [] c readers | c <- Set.toList (Set.fromList (map fst new)) ])) (List.foldl' (flip Set.insert) set new)
    -- the parameters behind the expressions in an update position
    found set env e =
      let here =
            case mNode e of
              MCall h args
                | MKernel name _ <- mNode h, Just i <- lookup name updateKernels, i < length args -> rootsOf env (args !! i)
                | MGlobal c <- mNode h, Just d <- Map.lookup c byId, mdKind d == Function, length args == length (mdParams d) ->
                    concat [ rootsOf env a | (a, (pn, pc)) <- zip args (mdParams d), refClass pc, mRep a == pc, Set.member (c, pn) set ]
              _ -> []
          below =
            case mNode e of
              MCase s bs
                | MLocal n <- mNode s, Just q <- Map.lookup n env ->
                    concat [ found set (foldr (\(v, _) m -> Map.insert v q m) env (patBinders p)) b | (p, b) <- bs ]
              MLetVal n _ _ -> concatMap (found set (Map.delete n env)) (children e)
              _ -> concatMap (found set env) (children e)
      in here ++ below
    rootsOf env a = [ q | Just n <- [viewRoot a], Just q <- [Map.lookup n env] ]




{-# NOINLINE projRule #-}
-- | EXPERIMENT (Lean's rule): a parameter of which a consumed pattern variable is a projection is owned too
projRule :: Bool
projRule = unsafePerformIO (fmap (== Just "1") (lookupEnv "FIRMIANA_BORROW_PROJ"))
