{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards, DoAndIfThenElse #-}
module Firmiana.Mono.KnownAlt
  ( knownAltProgram
  )
  where


-- Ficcus K4, known alternatives (docs/ITER-DESIGN.md section 7.1 case (3)): a loop over a function that is an `if` or `case` of a few
-- known functions is unswitched, so that every branch calls it with a known function and Known (W3, K1 to K3) and RecAbi apply.
--
-- A Mono -> Mono pass on the specializer's output, before ListFuse and Known, only with --rc. It makes no clone; it rewrites bodies.
--
--   written directly      foldl (if c then f else g) z xs     ->  if c then foldl f z xs else foldl g z xs
--
--   bound by a let        let h = if c then f else g          ->  let h@alt = if c then 0 else 1
--                         in .. foldl h z xs ..                   in .. case h@alt of 0 -> foldl f z xs; _ -> foldl g z xs ..
--                         (also in the local functions of the let's body; `h` itself is bound again, from the selector, only if it
--                         has another use)
--
-- A let whose value the specializer made a local function without parameters (a `let` that is polymorphic, also only over `number`) is
-- the same case: the function is called once, by that let, so its tree is moved into the selector and the function is dropped.
--
-- What is evaluated, and in which order, does not change: the condition is evaluated once, where it was; the other arguments of the call
-- are copied into the branches, of which one runs. The direct form moves the condition to the front of the call, so there everything
-- before it must be an atom.
--
-- A call is unswitched when Known would specialize the callee on every alternative and the callee is a loop on that parameter (it passes
-- the parameter to itself, or on to such a function: `List.foldl`, `List.map`, `Vector.foldl`, a loop of the program). A chain of
-- `List`, `Vector` and `Iter` calls is unswitched as a whole at its outermost call (`Iter.sum (Iter.map h xs)`), so that ListFuse and
-- Iter fusion still see the chain.
--
-- A call is left alone when what would be copied binds a choice itself: a local function in it is one clone for all copies and could
-- read the selector of only one of them.
--
-- Budgets: at most `maxAlts` alternatives per site (also for two choices in one chain together), at most `maxCopy` nodes added by a site,
-- and per callee at most `perOriginMax` different functions, the per-origin budget of the specializer (which makes one clone per
-- callee and function).
--
-- `FIRMIANA_NO_K4=1` switches the pass off (so does FIRMIANA_NO_KNOWN=1).


import Control.Monad (forM)
import Control.Monad.State.Strict (State, gets, modify', runState)
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust, listToMaybe, mapMaybe)
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Free (captures, patVars)
import Firmiana.Mono.Ir
import Firmiana.Mono.Known (family, headOrSelf, knownOn, mapChildrenM, nodeCount, perOriginMax, specBudget, usefulParam)
import Firmiana.Mono.KnownIter (isIterModule)


knownAltOn :: () -> Bool
knownAltOn () =
  production () && knownAltOnEnv


{-# NOINLINE knownAltOnEnv #-}
knownAltOnEnv :: Bool
knownAltOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_K4"))


maxAlts, maxCopy, loopDepth :: Int
maxAlts = 4
maxCopy = 300
loopDepth = 4


data Info = Info
  { iDefs :: Map.Map CloneId MDef                     -- the input
  , iCaps :: Map.Map CloneId [(String, Class)]
  , iRefs :: Map.Map CloneId Int                      -- how often the program refers to a clone
  }


-- | a let-bound choice that is in scope
data Alt = Alt
  { aSel :: String                -- the selector
  , aLeaves :: [MExpr]            -- the alternatives, in the order of their numbers
  , aNeeds :: Set.Set String      -- the variables the alternatives capture: a binder of one of these names ends the entry
  }


type Env = Map.Map String Alt


data St = St
  { sDefs :: Map.Map CloneId MDef
  , sSeen :: Set.Set CloneId               -- the clones walked (a local function is walked where it is first referred to)
  , sFresh :: Int
  , sUses :: Map.Map String Int            -- selector -> sites that dispatch on it
  , sPerOrig :: Map.Map CloneId (Set.Set CloneId)  -- callee -> the functions it is to be specialized on
  , sStats :: Map.Map String Int
  , sCur :: CloneId                        -- the clone being walked
  , sDropped :: Set.Set CloneId            -- the functions without parameters whose trees moved into a selector
  }


type M = State St


bump :: String -> M ()
bump key = modify' (\s -> s { sStats = Map.insertWith (+) key 1 (sStats s) })


-- | the program with its choices unswitched, and the counters (empty when no site was found: the program is then the input)
knownAltProgram :: MProgram -> (MProgram, [(String, Int)])
knownAltProgram prog
  | not (knownAltOn () && knownOn ()) = (prog, [])
  | Map.findWithDefault 0 "k4-sites" (sStats st) == 0 = (prog, Map.toList (sStats st))
  | otherwise = (prog { mpClones = out }, Map.toList (sStats st))
  where
    out = [ Map.findWithDefault d (mdClone d) (sDefs st) | d <- clones, not (Set.member (mdClone d) (sDropped st)) ]
    clones = mpClones prog
    byId = Map.fromList [ (mdClone d, d) | d <- clones ]
    info = Info byId (captures clones) (Map.fromListWith (+) [ (c, 1) | d <- clones, Just b <- [mdBody d], c <- refsIn b ])
    refsIn e = (case mNode e of { MGlobal c -> [c]; _ -> [] }) ++ concatMap refsIn (children e)
    start = St byId Set.empty 0 Map.empty Map.empty Map.empty (CloneId 0) Set.empty
    ((), st) = runState (mapM_ (visit info Map.empty . mdClone) [ d | d <- clones, mdLifted d == Nothing ]) start


visit :: Info -> Env -> CloneId -> M ()
visit info env c =
  do  seen <- gets (Set.member c . sSeen)
      case Map.lookup c (iDefs info) of
        Just d | not seen, Just b <- mdBody d ->
          do  outer <- gets sCur
              modify' (\s -> s { sSeen = Set.insert c (sSeen s), sCur = c })
              b' <- walk info (shadow (map fst (mdParams d)) env) b
              -- (the definition is read again: the walk may have given it another owner)
              modify' (\s -> s { sDefs = Map.adjust (\now -> now { mdBody = Just b' }) c (sDefs s), sCur = outer })
        _ -> return ()


-- a binder ends the entries that use its name
shadow :: [String] -> Env -> Env
shadow ns env
  | Map.null env = env
  | otherwise = Map.filterWithKey (\k a -> not (any (\n -> n == k || Set.member n (aNeeds a)) ns)) env


walk :: Info -> Env -> MExpr -> M MExpr
walk info env e =
  case mNode e of
    MGlobal c | Just d <- Map.lookup c (iDefs info), mdLifted d /= Nothing -> do { visit info env c; return e }
    MCall _ _ -> unswitch info env 1 e
    MLetVal n v b ->
      do  v' <- walk info env v
          let inner = shadow [n] env
          found <- gets (\s -> choiceBound info (sDefs s) v')
          case found of
            Just (tree, thunk, leaves) | needs <- Set.fromList (concatMap (capturedBy info) leaves), not (Set.member n needs) ->
              do  k <- gets sFresh
                  modify' (\s -> s { sFresh = k + 1 })
                  let sel = n ++ "@alt" ++ show k
                  b' <- walk info (Map.insert n (Alt sel leaves needs) inner) b
                  used <- gets (Map.member sel . sUses)
                  if not used then return e { mNode = MLetVal n v' b' }
                  else
                    do  mapM_ dropThunk thunk
                        alive <- gets (\s -> usesName (sDefs s) n b')
                        let again = dispatch sel (mRep v') leaves
                            body = if alive then MExpr (mRep b') (MLetVal n again b') else b'
                        return e { mNode = MLetVal sel (selectorOf tree) body }
            _ -> do { b' <- walk info inner b; return e { mNode = MLetVal n v' b' } }
    MCase s bs ->
      do  s' <- walk info env s
          bs' <- forM bs (\(p, b) -> do { b' <- walk info (shadow (patVars p) env) b; return (p, b') })
          return e { mNode = MCase s' bs' }
    MLam ps b -> do { b' <- walk info (shadow (map fst ps) env) b; return e { mNode = MLam ps b' } }
    _ -> mapChildrenM (walk info env) e


-- | the choice a let binds: the value is the tree itself, or a call of a local function without parameters that only this let calls and
-- whose body is the tree. With the tree: that function, and the alternatives.
choiceBound :: Info -> Map.Map CloneId MDef -> MExpr -> Maybe (MExpr, Maybe CloneId, [MExpr])
choiceBound info defs v
  | Just (leaves, False) <- choiceOf info v = Just (v, Nothing, leaves)
  | MCall h [] <- mNode v, MGlobal z <- mNode h
  , Just d <- Map.lookup z defs, mdKind d == Function, null (mdParams d), mdLifted d /= Nothing
  , Map.lookup z (iRefs info) == Just 1
  , Just tree <- mdBody d, mRep tree == mRep v, Just (leaves, False) <- choiceOf info tree = Just (tree, Just z, leaves)
  | otherwise = Nothing


-- the tree of `z` now stands in the clone being walked: the local functions of `z` belong to that clone, and `z` goes
dropThunk :: CloneId -> M ()
dropThunk z =
  modify' (\s -> s { sDefs = Map.map (\d -> if mdLifted d == Just z then d { mdLifted = Just (sCur s) } else d) (sDefs s)
                   , sDropped = Set.insert z (sDropped s) })


-- `case sel of 0 -> x0; 1 -> x1; _ -> x2`
dispatch :: String -> Class -> [MExpr] -> MExpr
dispatch sel rep xs =
  MExpr rep (MCase (MExpr CI64 (MLocal sel)) (zip pats xs))
  where
    pats = [ MPat CI64 (PLit (LInt (fromIntegral i))) | i <- [0 .. length xs - 2] ] ++ [ MPat CI64 PWild ]


-- | is the name used by the expression or by a local function it refers to?
usesName :: Map.Map CloneId MDef -> String -> MExpr -> Bool
usesName defs n e0 = go Set.empty [e0]
  where
    go _ [] = False
    go seen (e : es) =
      case mNode e of
        MLocal x | x == n -> True
        MGlobal c | not (Set.member c seen), Just d <- Map.lookup c defs, mdLifted d /= Nothing, Just b <- mdBody d ->
          go (Set.insert c seen) (b : es)
        _ -> go seen (children e ++ es)


-- CHOICES


-- a function that Known can substitute: a function clone, or a top level value that is one
isFunctionAtom :: Info -> MExpr -> Bool
isFunctionAtom info x =
  case mNode x of
    MGlobal c | Just d <- Map.lookup c (iDefs info) ->
      isFn d || (mdKind d == Value && Just True == (mdBody d >>= \b -> case mNode b of { MGlobal t -> fmap isFn (Map.lookup t (iDefs info)); _ -> Nothing }))
    _ -> False
  where
    isFn d = mdKind d == Function && isJust (mdBody d) && not (null (mdParams d))


capturedBy :: Info -> MExpr -> [String]
capturedBy info x = case mNode x of
  MGlobal c -> map fst (Map.findWithDefault [] c (iCaps info))
  _ -> []


-- | an `if`/`case` tree whose leaves are 2 to `maxAlts` functions: the leaves in order, and whether a leaf captures a variable that a
-- pattern of the tree binds (such a tree cannot be replaced by a number)
choiceOf :: Info -> MExpr -> Maybe ([MExpr], Bool)
choiceOf info e0
  | mRep e0 /= CRef = Nothing
  | isBranching e0, Just (leaves, esc) <- go e0, length leaves >= 2, length leaves <= maxAlts = Just (leaves, esc)
  | otherwise = Nothing
  where
    isBranching e = case mNode e of { MIf _ _ -> True; MCase _ _ -> True; _ -> False }
    go e = case mNode e of
      MIf bs el -> fmap merge (mapM go (map snd bs ++ [el]))
      MCase _ bs -> fmap merge (mapM branch bs)
      _ | isFunctionAtom info e -> Just ([e], False)
      _ -> Nothing
    branch (p, b) =
      fmap (\(ls, esc) -> (ls, esc || any (`elem` patVars p) (concatMap (capturedBy info) ls))) (go b)
    merge rs = (concatMap fst rs, any snd rs)


-- | the tree with every leaf replaced, from the left, by the next of the given expressions, at the class `rep`
refill :: Class -> [MExpr] -> MExpr -> MExpr
refill rep xs0 = refillBy rep next xs0
  where
    next e xs = case xs of
      x : rest -> (x, rest)
      [] -> (e, [])


-- | `refill` with the replacement of each leaf taken from a state
refillBy :: Class -> (MExpr -> s -> (MExpr, s)) -> s -> MExpr -> MExpr
refillBy rep next s0 e0 = fst (go e0 s0)
  where
    go e xs = case mNode e of
      MIf bs el ->
        let (bs', xs1) = goList (\(c, b) ys -> let (b', ys') = go b ys in ((c, b'), ys')) bs xs
            (el', xs2) = go el xs1
        in (MExpr rep (MIf bs' el'), xs2)
      MCase s bs ->
        let (bs', xs1) = goList (\(p, b) ys -> let (b', ys') = go b ys in ((p, b'), ys')) bs xs
        in (MExpr rep (MCase s bs'), xs1)
      _ -> next e xs
    goList _ [] xs = ([], xs)
    goList f (a : as) xs = let (a', xs1) = f a xs; (as', xs2) = goList f as xs1 in (a' : as', xs2)


selectorOf :: MExpr -> MExpr
selectorOf = \e -> refillBy CI64 (\_ i -> (MExpr CI64 (MLit (LInt i)), i + 1)) 0 e


-- SITES


-- | a place where a call (or a chain of calls) takes a choice
data Site = Site
  { siCallee :: CloneId                  -- the function that takes it
  , siChoice :: Either Alt MExpr         -- let-bound, or written there
  , siLeaves :: [MExpr]
  , siFill :: MExpr -> MExpr             -- the whole call with this expression in the place of the choice
  }


-- the module of a definition id (`elm/core:List.map` -> List)
moduleOf :: String -> String
moduleOf name =
  case break (== ':') name of
    (_, ':' : rest) | '.' `elem` rest -> reverse (drop 1 (dropWhile (/= '.') (reverse rest)))
    _ -> ""


chainModule :: MDef -> Bool
chainModule d = moduleOf (mdName d) `elem` ["List", "Vector"] || isIterModule (mdName d)


-- | the first choice in the call, or in a call of its chain, in evaluation order
siteOf :: Info -> Env -> MExpr -> Maybe Site
siteOf info env = go True True
  where
    -- `top`: this is the outermost call; `pure0`: everything evaluated before this call, inside the outermost one, is an atom
    go top pure0 e =
      case mNode e of
        MCall h args
          | MGlobal g <- mNode h, Just d <- Map.lookup g (iDefs info), mdKind d == Function, length (mdParams d) == length args ->
              listToMaybe (mapMaybe (at top e h d g) [ (i, before, a, after, pure0 && all atom before) | (i, before, a, after) <- splits args ])
        _ -> Nothing
    at top e h d g (i, before, a, after, pureHere) =
      let fill x = e { mNode = MCall h (before ++ x : after) }
          here ch leaves
            | accepts top d g i leaves = Just (Site g ch leaves fill)
            | otherwise = Nothing
      in case mNode a of
           MLocal x | Just alt <- Map.lookup x env -> here (Left alt) (aLeaves alt)
           MCall _ _ | chainModule d, Just s <- go False pureHere a, Map.lookup (siCallee s) (iDefs info) `satisfies` chainModule ->
             Just s { siFill = fill . siFill s }
           _ | pureHere, Just (leaves, _) <- choiceOf info a -> here (Right a) leaves
           _ -> Nothing
    satisfies m f = maybe False f m
    splits xs = [ (i, take i xs, xs !! i, drop (i + 1) xs) | i <- [0 .. length xs - 1] ]
    atom x = case mNode x of
      MLit _ -> True
      MLocal _ -> True
      MGlobal _ -> True
      MCtor _ _ _ -> True
      _ -> False
    -- an inner call of a chain takes the choice when it is an adapter of `Iter` (the consumer outside it then sees the fused chain) or a loop
    accepts top d g i leaves =
      (not top && isIterModule (mdName d) && useful d g i) || loopOn d g i leaves
    useful d g i =
      let (p, c) = mdParams d !! i
      in c == CRef && usefulParam p (bodiesOf g d)
    bodiesOf g d = [ b | x <- d : family (iDefs info) g, Just b <- [mdBody x] ]
    -- the conditions under which Known specializes the callee on every leaf, and the callee loops on the parameter
    loopOn d g i leaves =
      let (p, _) = mdParams d !! i
          bodies = bodiesOf g d
          fits leaf = null (capturedBy info leaf) || headOrSelf g (map fst (mdParams d)) p bodies
      in useful d g i && sum (map nodeCount bodies) <= specBudget && loops info loopDepth g i && all fits leaves


-- | the function passes its i-th parameter to itself, or on (also inside a local function) to a function that does
loops :: Info -> Int -> CloneId -> Int -> Bool
loops info depth g i
  | depth <= 0 = False
  | otherwise =
      case Map.lookup g (iDefs info) of
        Just d | i < length (mdParams d) ->
          let p = fst (mdParams d !! i)
              fam = family (iDefs info) g
              calls = concat [ callsIn b | x <- d : fam, Just b <- [mdBody x] ]
              carries a = case mNode a of
                MLocal x -> x == p
                MGlobal l -> any (\x -> mdClone x == l) fam && p `elem` map fst (Map.findWithDefault [] l (iCaps info))
                _ -> False
              onward = [ (h, j) | (h, as) <- calls, (j, a) <- zip [0 ..] as, carries a ]
          in any (\(h, j) -> (h == g && j == i) || (h /= g && loops info (depth - 1) h j)) onward
        _ -> False
  where
    callsIn e = (case mNode e of
                   MCall h as | MGlobal c <- mNode h -> [(c, as)]
                   _ -> []) ++ concatMap callsIn (children e)


-- the patterns of a choice that is written in place move around the rest of the call: they must not bind a name that it uses
captureFree :: Info -> Site -> Bool
captureFree info site =
  case siChoice site of
    Left _ -> True
    Right choice -> not (any (\n -> usesName (iDefs info) n rest) (treeBinders choice))
  where
    rest = siFill site (MExpr CUnit (MLit LUnit))
    treeBinders x = case mNode x of
      MIf bs el -> concatMap (treeBinders . snd) bs ++ treeBinders el
      MCase _ bs -> concatMap (\(p, b) -> patVars p ++ treeBinders b) bs
      _ -> []


bindsChoice :: Info -> Map.Map CloneId MDef -> MExpr -> Bool
bindsChoice info defs x =
  (case mNode x of
     MLetVal _ v _ -> isJust (choiceBound info defs v)
     _ -> False)
  || any (bindsChoice info defs) (children x)


-- | unswitch the call `e`; `fan` is the number of copies the enclosing sites of the same call have made
unswitch :: Info -> Env -> Int -> MExpr -> M MExpr
unswitch info env fan e =
  case siteOf info env e of
    Nothing -> mapChildrenM (walk info env) e
    Just site ->
      do  used <- gets (Map.findWithDefault Set.empty (siCallee site) . sPerOrig)
          defs <- gets sDefs
          let n = length (siLeaves site)
              wanted = Set.union used (Set.fromList [ c | x <- siLeaves site, MGlobal c <- [mNode x] ])
          if not (captureFree info site) then refuse "k4-refused-name-capture"
          else if bindsChoice info defs (siFill site (MExpr CUnit (MLit LUnit))) then refuse "k4-refused-inner-choice"
          else if fan * n > maxAlts then refuse "k4-refused-alternatives"
          else if (n - 1) * nodeCount e > maxCopy then refuse "k4-refused-size"
          else if Set.size wanted > perOriginMax then refuse "k4-refused-per-origin-budget"
          else do
            modify' (\s -> s { sPerOrig = Map.insert (siCallee site) wanted (sPerOrig s) })
            bump "k4-sites"
            calls <- mapM (unswitch info env (fan * n) . siFill site) (siLeaves site)
            case siChoice site of
              Left alt ->
                do  modify' (\s -> s { sUses = Map.insertWith (+) (aSel alt) 1 (sUses s) })
                    return (dispatch (aSel alt) (mRep e) calls)
              Right choice ->
                do  choice' <- walk info env choice
                    return (refill (mRep e) calls choice')
  where
    refuse why = do { bump why; mapChildrenM (walk info env) e }
