{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.Rc
  ( rcProgram
  , rcProgramStats
  , rcMutate
  , rcMutateSplit
  , rcMutateS6
  , rcMutateView
  , rcMutateUnpack
  )
  where


-- Ficus, stage (iv) slice S2: the Rc pass (docs/STAGE4-PLAN.md, section 3). Mono to Mono: it adds `MDup`, `MDrop` and `MOwn`
-- so that every reference is counted exactly once, Perceus style, with these conventions (v0: every parameter is owned):
--
--   * every expression yields an OWNED value: its consumer must consume the count (store it, pass it to an owned parameter,
--     return it, or drop it);
--   * an owned local variable is consumed by its last use (a "move", no instruction) and `dup`'d by every earlier use;
--   * a variable that is dead is dropped as early as possible: at the entry of the first expression that does not use it,
--     which is the start of a branch when it is dead only in that branch (this is what makes the result garbage free);
--   * a struct variable holds one count on each reference component and is dup'd and dropped as a whole (components are not
--     tracked separately yet);
--   * a pattern variable is a view into the scrutinee: when the branch uses it, it is dup'd at the start of the branch (so it is
--     owned like any other variable) and the scrutinee is dropped there when it is dead;
--   * kernel arguments are consumed (`o`) or borrowed (`b`) by the signature table (Ficus.Mono.Kernel); a borrowed argument that is
--     not a variable is bound to a temporary that is dropped after the call, and an owned variable whose last use is a borrowed
--     argument is dropped after the call;
--   * the captured variables of a lifted function are passed by the caller and stay borrowed in the callee; a closure object takes
--     a count on each captured reference;
--   * `MOwn e` is for an expression that only *looks at* something that stays alive (a static object, a global value, a field of a
--     struct, an element of an array): it adds the count.
--
-- Evaluation order is the one the C generator uses (arguments left to right, `let` in order, `&&` and `||` lazy: they are
-- rewritten to `if` here, so that the pass sees that the second operand is conditional).
-- The independent checker of the result is Ficus.Mono.RcCheck.


import Control.Monad (foldM, when)
import Control.Monad.State.Strict (State, evalState, execState, get, gets, modify', put, runState)
import qualified Data.List as List
import Data.Maybe (isJust)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import Ficus.Mono.Borrow
import Ficus.Mono.Class
import Ficus.Mono.Free
import Ficus.Mono.Ir
import Ficus.Mono.Kernel (kernelResultBorrowed, kernelSig, unsafeGetKernel, applyOwnKernel, takeFor, isTakeKernel)
import Ficus.Mono.Layout (leavesOf, nptrOf, objSizeClass)
import Ficus.Mono.LeafSplit (SplitFacts(..), Plan(..), planSplit, dealiasOnly, rewriteSplit, leafSplitOn)
import Ficus.Mono.Reuse
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)


type Env = Map.Map String Class          -- the owned variables of a reference class that are in scope
type Live = Set.Set String               -- the variables the rest of the computation (after the expression) uses


data RS =
  RS
    { rsN :: Int
    , rsErrors :: [String]
    , rsWhere :: String
    , rsClone :: CloneId
    , rsSplitN :: Int                        -- E1p: the counter of the split variables (`_sp<N>_<field>`), apart from `fresh`
    , rsSplits :: [(CloneId, String)]        -- E1p: one entry per split, for FICUS_SPLIT_STATS
    }


type RM a = State RS a


data Ctx =
  Ctx
    { cClones :: Map.Map CloneId MDef
    , cCaps :: Map.Map CloneId [(String, Class)]
    , cOwn :: OwnCtx                         -- the question "which variables does this expression consume?" (Ficus.Mono.Borrow)
    , cViews :: Map.Map String String        -- a pattern variable that is only a view into its scrutinee, and the owned variable that keeps it alive
    , cLate :: Map.Map String Cell           -- S6: the owned scrutinee variables whose drop becomes a drop specialization where they die (`lateSpec`)
    , cDeferred :: Set.Set String            -- S6: the pattern variables of those scrutinees: views that do not keep the scrutinee alive
    , cTwinCaps :: Set.Set String            -- E1p: the owned captured variables of a twin (never split, v1)
    , cFacts :: SplitFacts                   -- E1p: what the split analysis (Ficus.Mono.LeafSplit) needs of the program
    , cSplit :: Bool                         -- E1p: is the leaf split on (`leafSplitOn`; off in the run that only counts `fresh` names)
    }


-- | the program with counts; the root (`main = Platform.worker ...`) is left alone
rcProgram :: MProgram -> Either [String] MProgram
rcProgram = fst . rcProgramStats


-- | the program with counts, and (E1p) the splits per clone: (clone, definition name, number of splits), clones without a split left out
rcProgramStats :: MProgram -> (Either [String] MProgram, [(CloneId, String, Int)])
rcProgramStats program0 =
  let clones = inferBorrow (mpUnions program0) (mpMain program0) (mpClones program0)
      program = program0 { mpClones = clones }
      caps = captures clones
      byId = Map.fromList [ (mdClone d, d) | d <- clones ]
      ctx = Ctx byId caps (ownCtx caps clones) Map.empty Map.empty Set.empty Set.empty (SplitFacts caps byId) leafSplitOn
      (clones', errs, splits) =
        evalState (do { cs <- mapM (rcDef ctx (mpMain program)) clones; es <- gets rsErrors; sp <- gets rsSplits; return (cs, es, sp) })
                  (RS 0 [] "" (CloneId 0) 0 [])
      stats = [ (c, n, length g) | g@((c, n) : _) <- List.group (reverse splits) ]
  in (if null errs then Right program { mpClones = clones' } else Left (reverse errs), stats)


rcDef :: Ctx -> Maybe CloneId -> MDef -> RM MDef
rcDef ctx root d =
  case mdBody d of
    Just body | Just (mdClone d) /= root ->
      do  modify' (\s -> s { rsWhere = mdName d, rsClone = mdClone d })
          let ownedCaps = if mdCapsOwned d then [ (n, c) | (n, c) <- Map.findWithDefault [] (mdClone d) (cCaps ctx), refClass c ] else []   -- a twin (Ficus.Mono.Twin)
          let env = Map.fromList ([ (n, c) | ((n, c), o) <- zip (mdParams d) (paramOwns d), refClass c, o == Owned ] ++ ownedCaps)
          let ctx' = ctx { cTwinCaps = Set.fromList (map fst ownedCaps) }
          s0 <- get
          body' <- rc ctx' env Set.empty body
          -- E1p: a clone with a split may use more or fewer `fresh` names; the counter goes on from where the pass without the split
          -- would have left it, so that the rc_N names of every other clone are those of the pass without the split
          s1 <- get
          when (length (rsSplits s1) /= length (rsSplits s0)) $
            put s1 { rsN = rsN (execState (rc ctx' { cSplit = False } env Set.empty body) s0) }
          return d { mdBody = Just body' }
    _ -> return d


failRc :: String -> RM ()
failRc msg =
  modify' (\s -> s { rsErrors = (msg ++ " (in " ++ rsWhere s ++ ")") : rsErrors s })


fresh :: RM String
fresh =
  do  n <- gets rsN
      modify' (\s -> s { rsN = n + 1 })
      return ("rc_" ++ show n)


fvOf :: Ctx -> MExpr -> Map.Map String Class
fvOf ctx = freeVars (cCaps ctx)


-- | the variables an expression needs: the ones it names, and the owned variable behind every view it names
fvNames :: Ctx -> MExpr -> Set.Set String
fvNames ctx e =
  let names = Map.keysSet (fvOf ctx e)
  in Set.union names (Set.fromList [ r | n <- Set.toList names, not (Set.member n (cDeferred ctx)), Just r <- [Map.lookup n (cViews ctx)] ])


-- | the expression, consuming every owned variable of `env` that is not in `live` (and using `live` without consuming it):
-- the variables of `env` that the expression does not use and `live` does not need are dropped first
rc :: Ctx -> Env -> Live -> MExpr -> RM MExpr
rc ctx env live e =
  do  let fvE = fvNames ctx e
      let dead = [ (n, c) | (n, c) <- Map.toList env, not (Set.member n fvE), not (Set.member n live) ]
      let env' = foldr (Map.delete . fst) env dead
      case [ (r, cell) | (r, _) <- dead, Just cell <- [Map.lookup r (cLate ctx)] ] of
        (r, cell) : _ -> lateSpec ctx env live e r cell
        [] ->
          do  split <- trySplit ctx env' live e
              e' <- rcNode ctx env' live (maybe e id split)
              return (if null dead then e' else MExpr (mRep e) (MDrop dead e'))


-- | E1p, the leaf split (docs/E1P-DESIGN.md section 2): an owned struct variable `m` that dies in `e`, whose uses in `e` are field
-- reads and owned whole uses, and where that saves a count (Ficus.Mono.LeafSplit.planSplit), is taken apart at the start of `e`:
-- `case m of { f = _spN_f, .. } -> e[m.f := _spN_f, m := { .. }]`. `rcCase` makes it an `MUnpack` (`unpackable`): each read field
-- takes its leaves without a dup, the other reference leaves are dropped there, and from then on the fields are ordinary owned
-- variables (the last read moves). The first candidate in name order is split here; the next one, if it still pays, in the branch.
trySplit :: Ctx -> Env -> Live -> MExpr -> RM (Maybe MExpr)
trySplit ctx env live e
  | not (cSplit ctx) = return Nothing
  | otherwise =
      let free = fvOf ctx e
          roots = Set.fromList (Map.elems (cViews ctx))
          eligible =
            [ (m, fs)
            | (m, sc@(CStruct fs)) <- Map.toList env, refClass sc, not (Set.member m live), Map.member m free
            , not (Set.member m roots), not (Map.member m (cLate ctx)), not (Set.member m (cDeferred ctx)), not (Set.member m (cTwinCaps ctx)) ]
          candidates = [ (m, fs, plan) | (m, fs) <- eligible, Just plan <- [planSplit (cFacts ctx) m fs e] ]
          -- E1p review fix 3: where no split pays, the dealias of `let x = m` (x read only by field) is still applied
          dealiased = [ e' | (m, _) <- eligible, Just e' <- [dealiasOnly (cFacts ctx) m e] ]
      in
      case candidates of
        [] ->
          case dealiased of
            e' : _ ->
              do  modify' (\s -> s { rsSplits = (rsClone s, rsWhere s) : rsSplits s })     -- counted with the splits (FICUS_SPLIT_STATS, the counter reset)
                  return (Just e')
            [] -> return Nothing
        (m, fs, plan) : _ ->
          do  k <- gets rsSplitN
              modify' (\s -> s { rsSplitN = k + 1, rsSplits = (rsClone s, rsWhere s) : rsSplits s })
              let names = Map.fromList [ (i, f) | (i, f, _) <- plFields plan ]
                  -- by position (E1p review fix 1): a field called `f0` at another position cannot give a second variable of the same name
                  var i = "_sp" ++ show k ++ "_" ++ show i ++ maybe "" ("_" ++) (Map.lookup i names)
                  body = rewriteSplit m fs plan var
                  pat = MPat (CStruct fs) (PRecord [ (i, var i, c) | (i, _, c) <- plFields plan ])
              return (Just (MExpr (mRep e) (MCase (MExpr (CStruct fs) (MLocal m)) [(pat, body)])))


-- | S6, the late drop specialization (docs/STAGE4-S6.md). `r` is an owned variable that was matched against one constructor, some arm
-- of the branch still used `r` itself (so the S4 specialization at the start of the branch was not possible) and `r` dies here, at the
-- start of `e`. Instead of dup'ing the consumed pattern variables at the start of the branch and dropping `r` here, the drop is
-- specialized here: a unique cell gives its fields to the pattern variables that `e` uses and becomes a reuse token (or is freed), a
-- shared cell gives each of them a count. This is what makes `Array.set` (which returns its array unchanged when the index is out of
-- range and rebuilds it otherwise) reuse the cell of a unique array.
lateSpec :: Ctx -> Env -> Live -> MExpr -> String -> Cell -> RM MExpr
lateSpec ctx env live e r cell =
  do  let usedNames = Map.keysSet (fvOf ctx e)
          usedRef = [ (i, v, c) | (i, v, c) <- cellVars cell, refClass c, Set.member v usedNames ]
          binders = [ v | (_, v, c) <- cellVars cell, refClass c ]
          ctx' = ctx { cLate = Map.delete r (cLate ctx), cDeferred = foldr Set.delete (cDeferred ctx) binders, cViews = foldr Map.delete (cViews ctx) binders }
          placed t = if reuseOn then objSizeClass (cellFields cell) >>= \k -> placeToken t k e else Nothing
      tok <- if isJust (placed "?") then fmap Just fresh else return Nothing
      let e1 = maybe e id (tok >>= placed)
          env' = Map.union (Map.fromList [ (v, c) | (_, v, c) <- usedRef ]) (Map.delete r env)
      e2 <- rc ctx' env' live e1
      return (MExpr (mRep e) (if null usedRef && tok == Nothing then MDrop [(r, CRef)] e2
                              else MSpec r (cellFields cell) [ (v, c, i) | (i, v, c) <- usedRef ] tok e2))


-- | can the drop of the owned scrutinee `r` be specialized where it dies (`lateSpec`)? `bset` are the reference variables its pattern
-- binds. The body is followed along its tail positions: an expression that does not name `r` is where `r` dies (anything may happen to
-- the pattern variables there); before that (a condition, the value of a `let`) `r` is not named and the pattern variables are only
-- looked at; an expression that uses `r` in another way names no pattern variable.
lateOk :: Ctx -> String -> Set.Set String -> MExpr -> Bool
lateOk ctx r bset = go
  where
    uses e = Map.member r (fvOf ctx e)
    usesB e = any (\v -> Set.member v bset) (Map.keys (fvOf ctx e))
    quiet e = not (uses e) && Set.null (Set.intersection bset (ownedVars (cOwn ctx) e))
    go e
      | not (uses e) = True
      | otherwise =
          case mNode e of
            MIf ((c, b) : rest) f -> quiet c && go b && go (if null rest then f else e { mNode = MIf rest f })     -- the rest of the chain is the else arm
            MLetVal _ v b -> quiet v && go b
            MSeq a b -> quiet a && go b
            MCase sc bs
              | MLocal n <- mNode sc -> if n == r then not (usesB e) else all (go . snd) bs
              | otherwise -> quiet sc && all (go . snd) bs
            _ -> not (usesB e)


-- | the expression (as the specializer makes it: no nodes of the Rc pass) with the local variable `a` renamed to `n`
renameLocal :: String -> String -> MExpr -> MExpr
renameLocal a n = go
  where
    go e = e { mNode = node (mNode e) }
    node x =
      case x of
        MLocal v | v == a -> MLocal n
        MCall f as -> MCall (go f) (map go as)
        MLam ps b -> MLam ps (go b)
        MIf bs f -> MIf [ (go c, go b) | (c, b) <- bs ] (go f)
        MLetVal v y b -> MLetVal v (go y) (go b)
        MSeq y z -> MSeq (go y) (go z)
        MCase sc bs -> MCase (go sc) [ (q, go b) | (q, b) <- bs ]
        MAccess y f i -> MAccess (go y) f i
        MUpdate y fs -> MUpdate (go y) [ (f, go v) | (f, v) <- fs ]
        MRecord fs -> MRecord [ (f, go v) | (f, v) <- fs ]
        MTuple xs -> MTuple (map go xs)
        MList xs -> MList (map go xs)
        MReuse t b -> MReuse t (go b)
        MFreeTok t b -> MFreeTok t (go b)
        other -> other


-- | the owned variables that are still owned after something that needed `live`
consumedAfter :: Env -> Live -> Env
consumedAfter env live = Map.filterWithKey (\n _ -> Set.member n live) env


rcNode :: Ctx -> Env -> Live -> MExpr -> RM MExpr
rcNode ctx env live e =
  let cls = mRep e
      node = MExpr cls
  in
  case mNode e of
    MLit (LString _) -> return (node (MOwn e))
    MLit _ -> return e
    MLocal n
      | not (refClass cls) -> return e
      | Map.member n env -> return (if Set.member n live then node (MDup [(n, cls)] e) else e)
      | Map.member n (cViews ctx) -> failRc ("internal: the view " ++ n ++ " is consumed") >> return e
      | otherwise -> return (node (MOwn e))                       -- a borrowed variable (captured by a lifted function)
    MGlobal c ->
      case Map.lookup c (cClones ctx) of
        Nothing -> failRc "an unknown clone" >> return e
        Just d
          | mdKind d == Value -> return (if refClass (mdResult d) || refClass cls then node (MOwn e) else e)
          | otherwise -> return (closureValue ctx env live e c)
    MKernel _ _ -> return e
    MCtor _ _ _ -> return (if refClass cls then node (MOwn e) else e)
    MCall h args -> rcCall ctx env live e h args
    MLam _ _ -> failRc "internal: a lambda reached the Rc pass" >> return e
    MIf bs final -> rcIf ctx env live cls bs final
    MLetVal n v b
      | Just v' <- takeCall ctx env live v [b] -> rcNode ctx env live (node (MLetVal n v' b))
    MLetVal n v b ->
      do  let liveV = Set.union live (Set.delete n (fvNames ctx b))
          v' <- rc ctx env liveV v
          let env1 = consumedAfter env liveV
          let env2 = if refClass (mRep v) then Map.insert n (mRep v) env1 else env1
          b' <- rc ctx env2 live b
          return (node (MLetVal n v' b'))
    MSeq a b ->
      do  let liveA = Set.union live (fvNames ctx b)
          a' <- rc ctx env liveA a
          let env1 = consumedAfter env liveA
          if refClass (mRep a)
            then
              do  t <- fresh                                       -- the value of `a` is not used: it is dropped at once
                  b' <- rc ctx (Map.insert t (mRep a) env1) live b
                  return (node (MLetVal t a' b'))
            else
              do  b' <- rc ctx env1 live b
                  return (node (MSeq a' b'))
    MCase s bs -> rcCase ctx env live cls s bs
    MAccess r f i
      | refClass cls, CStruct fs <- mRep r, i < length fs, fs !! i == cls, dying r ->
          -- the struct dies with this read: the field is taken out of it (no dup), the other components are dropped
          do  tmp <- fresh
              rcNode ctx env live (node (MCase r [(MPat (mRep r) (PRecord [(i, tmp, cls)]), node (MLocal tmp))]))
      | otherwise ->
      withCall ctx env live cls [(useOf ctx 'b' r, r)] Set.empty
        (\as -> case as of
                  [r'] -> let access = node (MAccess r' f i) in if refClass cls then node (MOwn access) else access
                  _ -> e)
    MUpdate _ _ -> failRc "a record update reached the Rc pass (not supported yet)" >> return e
    MRecord fs ->
      do  xs <- ownedArgs ctx env live (map snd fs)
          return (node (MRecord (zip (map fst fs) xs)))
    MTuple xs -> do { ys <- ownedArgs ctx env live xs; return (node (MTuple ys)) }
    MList [] -> return e
    MList xs -> do { ys <- ownedArgs ctx env live xs; return (node (MList ys)) }
    MDup _ _ -> failRc "internal: the Rc pass ran twice" >> return e
    MDrop _ _ -> failRc "internal: the Rc pass ran twice" >> return e
    MOwn _ -> failRc "internal: the Rc pass ran twice" >> return e
    MUnpack _ _ _ _ -> failRc "internal: the Rc pass ran twice" >> return e
    MSpec _ _ _ _ _ -> failRc "internal: the Rc pass ran twice" >> return e
    MReuse t x -> do { x' <- rcNode ctx env live x; return (node (MReuse t x')) }          -- placed by `specBranch` before the pass runs
    MFreeTok t x -> do { x' <- rc ctx env live x; return (node (MFreeTok t x')) }


  where
    -- an owned variable that is not used again, or an expression (a temporary): nothing else holds the struct
    dying r = case mNode r of
      MLocal n -> Map.member n env && not (Set.member n live)
      _ -> not (isView ctx r)


-- | a function used as a value: a static closure when it captures nothing; otherwise the closure object takes a count on each
-- captured reference (the variable is moved into it when this is its last use)
closureValue :: Ctx -> Env -> Live -> MExpr -> CloneId -> MExpr
closureValue ctx env live e c =
  let caps = [ (n, cc) | (n, cc) <- Map.findWithDefault [] c (cCaps ctx), refClass cc ]
      dups = [ (n, cc) | (n, cc) <- caps, not (Map.member n env) || Set.member n live ]
  in
  if null (Map.findWithDefault [] c (cCaps ctx))
    then MExpr (mRep e) (MOwn e)
    else if null dups then e else MExpr (mRep e) (MDup dups e)


-- THE CALLS

-- | how a callee treats an argument
data Use
  = UScalar                  -- not a reference: no counts
  | UOwn                     -- consumed by the callee
  | UBorrow                  -- only read by the callee: the caller keeps its count and drops it after the call when it is dead
  | UStatic                  -- a static object (string literal, constructor without fields): read as it is, no counts
  deriving (Eq)


useOf :: Ctx -> Char -> MExpr -> Use
useOf ctx letter a
  | not (refClass (mRep a)) = UScalar
  | letter == 'o' = UOwn
  | staticValue ctx a = UStatic
  | otherwise = UBorrow


-- | something that needs no count to be read: a literal string, a constructor without fields, the value of a top level definition
staticValue :: Ctx -> MExpr -> Bool
staticValue ctx x =
  case mNode x of
    MLit (LString _) -> True
    MCtor _ _ _ -> True
    MGlobal c -> maybe False ((== Value) . mdKind) (Map.lookup c (cClones ctx))
    _ -> False


-- | a variable, or a field of a variable: it can be passed to a borrowed position as it is
isView :: Ctx -> MExpr -> Bool
isView ctx a = case viewRoot a of { Just _ -> viewExpr (cClones ctx) a; Nothing -> False }


isAtom :: MExpr -> Bool
isAtom a = case mNode a of { MLocal _ -> True; MLit _ -> True; MKernel _ _ -> True; _ -> False }


-- | the arguments of a constructor, tuple, record or list: all consumed
ownedArgs :: Ctx -> Env -> Live -> [MExpr] -> RM [MExpr]
ownedArgs ctx env live args =
  do  (_, args', _, _, _) <- callArgs ctx env live [ (if refClass (mRep a) then UOwn else UScalar, a) | a <- args ] Set.empty
      return args'


-- | evaluate the arguments of a call in order. Result: the temporaries to bind before the call (in order), the arguments, the
-- temporaries that are borrowed (dropped after the call), the variables that are borrowed, and the owned variables left after the
-- arguments. `extra` are variables the call uses without consuming them (the captured variables of a lifted callee).
callArgs :: Ctx -> Env -> Live -> [(Use, MExpr)] -> Set.Set String -> RM ([(String, Class, MExpr)], [MExpr], [(String, Class)], [String], Env)
callArgs ctx env0 live uses extra =
  do  let borrowedLocals = List.nub (concat [ n : maybe [] pure (Map.lookup n (cViews ctx))
                                                | (u, a) <- uses, u == UBorrow || u == UStatic, refClass (mRep a), Just n <- [viewRoot a] ])
      let liveBase = Set.union live (Set.union extra (Set.fromList borrowedLocals))
      let needTemps = or [ True | (UBorrow, a) <- uses, not (isView ctx a) ]
      let later = drop 1 (scanr Set.union Set.empty [ fvNames ctx a | (_, a) <- uses ])
      let step (env, bs, as, ts) ((u, a), after) =
            do  let liveA = Set.union liveBase after
                let env' = consumedAfter env liveA
                case u of
                  UStatic -> return (env', bs, as ++ [a], ts)
                  UBorrow
                    | isView ctx a -> return (env', bs, as ++ [a], ts)
                    | otherwise ->
                        do  v <- rc ctx env liveA a
                            t <- fresh
                            return (env', bs ++ [(t, mRep a, v)], as ++ [MExpr (mRep a) (MLocal t)], ts ++ [(t, mRep a)])
                  _ ->
                    do  v <- rc ctx env liveA a
                        -- an owned atom that gets a count (`MDup`) is bound too: a later borrowed argument bound to a temporary
                        -- may consume the variable before the call, and the count must be taken before that (B1 of REVIEW-1)
                        let dupped = case mNode v of { MDup _ _ -> True; _ -> False }
                        if needTemps && (not (isAtom a) || dupped)
                          then do { t <- fresh; return (env', bs ++ [(t, mRep a, v)], as ++ [MExpr (mRep a) (MLocal t)], ts) }
                          else return (env', bs, as ++ [v], ts)
      (envEnd, binds, args', temps) <- foldM step (env0, [], [], []) (zip uses later)
      return (binds, args', temps, borrowedLocals, envEnd)


-- | a call that uses some arguments without consuming them: bind the temporaries, build the call from the arguments, and drop
-- afterwards what was only borrowed (the temporaries, the owned variables that are dead)
withCall :: Ctx -> Env -> Live -> Class -> [(Use, MExpr)] -> Set.Set String -> ([MExpr] -> MExpr) -> RM MExpr
withCall ctx env live cls uses extra build =
  do  (binds, args', temps, borrowedLocals, envEnd) <- callArgs ctx env live uses extra
      let drops = temps ++ [ (n, c) | n <- List.nub (borrowedLocals ++ Set.toList extra), Just c <- [Map.lookup n envEnd], not (Set.member n live) ]
      body <-
        if null drops
          then return (build args')
          else do  r <- fresh
                   return (MExpr cls (MLetVal r (build args') (MExpr cls (MDrop drops (MExpr cls (MLocal r))))))
      return (foldr (\(t, c, v) b -> MExpr cls (MLetVal t v b) `withClass` c) body binds)
  where
    withClass x _ = x


rcCall :: Ctx -> Env -> Live -> MExpr -> MExpr -> [MExpr] -> RM MExpr
rcCall ctx env live e h args =
  let cls = mRep e in
  case mNode h of
    MKernel name key -> rcKernel ctx env live e name key args
    MCtor _ _ _ ->
      if null args then return e
      else do { args' <- ownedArgs ctx env live args; return (MExpr cls (MCall h args')) }
    MGlobal c
      | Just d <- Map.lookup c (cClones ctx), mdKind d == Function, length args == length (mdParams d) ->
          let capNames = [ n | (n, cc) <- Map.findWithDefault [] c (cCaps ctx), refClass cc ]
              caps = Set.fromList (concatMap (\n -> n : maybe [] pure (Map.lookup n (cViews ctx))) capNames)     -- and the owners of the views among them
              useFor o pc a
                | not (refClass (mRep a)) = UScalar
                | o == Borrowed && mRep a == pc = if staticValue ctx a then UStatic else UBorrow
                | otherwise = UOwn
              uses = [ (useFor o pc a, a) | (a, o, (_, pc)) <- zip3 args (paramOwns d) (mdParams d) ]
          in withCall ctx env live cls uses caps (\as -> MExpr cls (MCall h as))
    _ -> rcApply ctx env live e h args


-- | a call of a function value: the function is borrowed, the arguments are consumed (`fic_apN`)
rcApply :: Ctx -> Env -> Live -> MExpr -> MExpr -> [MExpr] -> RM MExpr
rcApply ctx env live e h args =
  let cls = mRep e
      hUse = case mNode h of
        MGlobal c | Just d <- Map.lookup c (cClones ctx), mdKind d == Value -> UStatic         -- a global: read as it is
                  | null (Map.findWithDefault [] c (cCaps ctx)) -> UStatic                     -- a static closure
        _ -> if refClass (mRep h) then UBorrow else UScalar
      argUses = [ (if refClass (mRep a) then UOwn else UScalar, a) | a <- args ]
      uses = (hUse, h) : argUses
      -- S6, unique PAP stealing: the call is the last use of an owned function value (a variable that dies here, or a value that was
      -- computed for this call): the call consumes it (`fic_ap<n>_own`), so a partial application that nobody else holds gives its
      -- arguments to the function instead of sharing them
      ownHead =
        stealOn && mRep h == CRef &&
        case mNode h of
          MLocal n -> Map.member n env && not (Set.member n live) && not (any (Set.member n . fvNames ctx) args)
          MGlobal _ -> False
          _ -> not (isView ctx h)
  in if ownHead
       then withCall ctx env live cls ((UOwn, h) : argUses) Set.empty (\as -> MExpr cls (MCall (MExpr CUnit (MKernel applyOwnKernel (Key []))) as))
       else withCall ctx env live cls uses Set.empty (\as -> case as of { f : rest -> MExpr cls (MCall f rest); [] -> e })


-- | the arguments of a kernel call by the letters of its signature
rcKernel :: Ctx -> Env -> Live -> MExpr -> String -> Key -> [MExpr] -> RM MExpr
rcKernel ctx env live e name key args =
  let cls = mRep e in
  case (name, args) of
    -- Elm's && and || evaluate the second operand only when the first does not decide: that is an `if`
    ("elm/core:Basics.and", [a, b]) -> rcNode ctx env live (MExpr cls (MIf [(a, b)] (MExpr cls (MCtor "False" 0 (Key [])))))
    ("elm/core:Basics.or", [a, b]) -> rcNode ctx env live (MExpr cls (MIf [(a, MExpr cls (MCtor "True" 1 (Key [])))] b))
    _ ->
      case kernelSig name key of
        Nothing -> failRc ("the kernel function " ++ name ++ " has no ownership signature") >> return e
        Just sigText
          | length sigText /= length args ->
              failRc ("the kernel function " ++ name ++ " has a signature of " ++ show (length sigText) ++ " letters and " ++ show (length args) ++ " arguments") >> return e
          | otherwise ->
              let uses = zipWith (\l a -> (useOf ctx l a, a)) sigText args
                  kernel = MExpr (CUnit) (MKernel name key)
                  build as =
                    let call = MExpr cls (MCall (case mNode (headOf e) of { MKernel _ _ -> headOf e; _ -> kernel }) as)
                    in if kernelResultBorrowed name then MExpr cls (MOwn call) else call
              in withCall ctx env live cls uses Set.empty build
  where
    headOf x = case mNode x of { MCall h _ -> h; _ -> x }


-- IF AND CASE

-- | `if c1 then b1 else if c2 ...`: each condition is evaluated in the else branch of the one before
rcIf :: Ctx -> Env -> Live -> Class -> [(MExpr, MExpr)] -> MExpr -> RM MExpr
rcIf ctx env0 live cls branches final =
  do  (bs, final') <- go env0 branches
      return (MExpr cls (MIf bs final'))
  where
    go env [] = do { f <- rc ctx env live final; return ([], f) }
    go env ((c, b) : rest) =
      do  let afterC = Set.unions (fvNames ctx b : fvNames ctx final : [ Set.union (fvNames ctx c') (fvNames ctx b') | (c', b') <- rest ])
          let liveC = Set.union live afterC
          c' <- rc ctx env liveC c
          let env' = consumedAfter env liveC
          b' <- rc ctx env' live b
          if null rest
            then do { f <- rc ctx env' live final; return ([(c', b')], f) }
            else
              -- the rest of the chain is the else arm: what dies there is dropped (or specialized, S6) at its start, for all of it
              do  r <- rc ctx env' live (MExpr cls (MIf rest final))
                  case mNode r of
                    MIf restBs f -> return ((c', b') : restBs, f)
                    _ -> return ([(c', b')], r)


-- | a case: the scrutinee is a variable (a temporary when it is an expression). A variable the pattern binds is
--   * a VIEW into the scrutinee when the branch only looks at it: nothing is counted, and the scrutinee (the owned variable `root`
--     behind it) stays alive until the last use of the view;
--   * an owned variable (dup'd at the start of the branch, where the scrutinee is dropped if it is dead) when the branch consumes
--     it and the scrutinee is an owned variable: this keeps the scrutinee's death early, as in S2;
--   * borrowed like a captured variable (dup'd where it is consumed) when nothing owned keeps the scrutinee alive (a borrowed
--     parameter, a view).
rcCase :: Ctx -> Env -> Live -> Class -> MExpr -> [(MPat, MExpr)] -> RM MExpr
rcCase ctx env live cls s bs =
  case mNode s of
    MLocal n | any (aliased n) bs -> rcCase ctx env live cls s (map (unalias n) bs)
    -- S7 part 3: `(C a b) as x` on an owned variable `n` that dies at the match, where a lifted function captures `x` (so `x` cannot be
    -- renamed to `n`): `x` takes over the count of `n` (a `let`, a move) and the match is an ordinary constructor match on `x`, which the
    -- drop specializations (S4, S6) can take apart. Without this the alias and the consumed fields are dup'd and the cell is never reused.
    MLocal n
      | aliasLetOn, lateOn, [(p, b)] <- bs, PAlias q a <- mpNode p, a /= n, mpRep p == mRep s, mRep s == CRef, isJust (cellOfPat q)
      , Map.member n env, not (Set.member n live), not (Set.member n (fvNames ctx b)) ->
          rcNode ctx env live (MExpr cls (MLetVal a s (MExpr cls (MCase (MExpr (mRep s) (MLocal a)) [(q, b)]))))
    MLocal n -> do { bs' <- branches (rootOf n) (if Map.member n env then Just n else Nothing) env; return (MExpr cls (MCase s bs')) }
    _ | Just s' <- takeCall ctx env live s (map snd bs) -> rcCase ctx env live cls s' bs
    _ ->
      do  t <- fresh
          let liveS = Set.union live (Set.unions [ Set.difference (fvNames ctx b) (Set.fromList (map fst (patBinders p))) | (p, b) <- bs ])
          s' <- rc ctx env liveS s
          let env1 = consumedAfter env liveS
          let env2 = if refClass (mRep s) then Map.insert t (mRep s) env1 else env1
          bs' <- branches (if refClass (mRep s) then Just t else Nothing) (if refClass (mRep s) then Just t else Nothing) env2
          return (MExpr cls (MLetVal t s' (MExpr cls (MCase (MExpr (mRep s) (MLocal t)) bs'))))
  where
    -- S6: `(C a b) as x` on a variable `n`: `x` is another name of `n` (when no lifted function captures `x`), so that the branch is
    -- an ordinary constructor match that can be specialized. Not when `n` is a view (a pattern variable of an enclosing case that
    -- `viewBranch` or `lateBranch` left uncounted): the rename would make the branch consume `n`, which `ownedVars` never saw (R2b 1)
    aliased n (p, b) =
      case mpNode p of
        PAlias _ a -> lateOn && a /= n && not (Map.member n (cViews ctx)) && mpRep p == mRep s
                      && and [ a `notElem` map fst (Map.findWithDefault [] c (cCaps ctx)) | c <- exprRefs b ]
        _ -> False
    unalias n (p, b) =
      case mpNode p of
        PAlias q a | aliased n (p, b) -> (q, renameLocal a n b)
        _ -> (p, b)
    -- the owned variable that keeps the scrutinee alive, if there is one
    rootOf n
      | Just r <- Map.lookup n (cViews ctx) = Just r
      | Map.member n env = Just n
      | otherwise = Nothing
    branches root self envB =
      mapM (\(p, b) ->
              case unpackable self b p of
                Just (r, sc, bound) ->
                  -- a struct that dies at this match: the variables take over their components, the rest is dropped (no dup, no drop of the whole)
                  do  let env' = Map.union (Map.fromList [ (v, c) | (v, c, _) <- bound ]) (Map.delete r envB)
                      b' <- rc ctx env' live b
                      return (p, MExpr (mRep b) (MUnpack r sc bound b'))
                Nothing ->
                  do  spec <- specBranch self envB p b
                      case spec of
                        Just r -> return r
                        Nothing ->
                          case lateBranch self envB p b of
                            Just ctx' -> do { b' <- rc ctx' envB live b; return (p, b') }
                            Nothing -> viewBranch root envB p b)
           bs
    -- the struct scrutinee is an owned variable that nothing uses after the match, and the pattern binds a variable to each field
    unpackable self b p =
      case (self, mRep s, mpNode p) of
        (Just r, sc@(CStruct fs), pn)
          | not (Set.member r live), not (Set.member r (fvNames ctx b)), Just fields <- fieldVars pn fs ->
              Just (r, sc, [ (v, c, leafRange fs i) | (i, v, c) <- fields, refClass c, Set.member v (Map.keysSet (fvOf ctx b)) ])
        _ -> Nothing
    fieldVars pn fs =
      fmap concat $
        case pn of
          PTuple ps | length ps == length fs -> sequence [ plain i fc q | (i, fc, q) <- zip3 [0 :: Int ..] fs ps ]
          PRecord rs -> sequence [ plain i fc (MPat c (PVar v)) | (i, v, c) <- rs, i < length fs, let fc = fs !! i ]
          _ -> Nothing
    plain i fc q =
      case mpNode q of
        PVar v | mpRep q == fc -> Just [(i, v, fc)]
        PWild -> Just []
        _ -> Nothing
    -- S4 drop specialization and reuse (docs/STAGE4-PLAN.md, 14): the scrutinee is an owned variable that dies at the match and the pattern
    -- is one constructor (or `::`) with variable arguments. The used pattern variables then all own a count (no views: the cell has to be
    -- dead at the start of the branch), and the branch becomes `MSpec`: unique cell: the fields are moved out and the cell kept as a reuse
    -- token when the branch builds an object of its size class (or freed); shared cell: the used fields are dup'd and the cell loses a
    -- count. Without a token this is only done when the branch consumes every used variable anyway (S3 dup'd them and dropped the cell: the
    -- same counts, fused); a branch that only looks at a variable keeps the S3 view.
    specBranch self envB p b =
      case (self, mRep s, cellOfPat p) of
        (Just r, CRef, Just cell)
          | specOn, Map.member r envB, not (Set.member r live), not (Set.member r (fvNames ctx b)), all fieldOk usedRef,
            isJust (placed "?" cell) || (allConsumed && not (null usedRef)) ->
              do  tok <- if isJust (placed "?" cell) then fmap Just fresh else return Nothing
                  let b1 = maybe b id (tok >>= \t -> placed t cell)
                  let env' = Map.union (Map.fromList [ (v, c) | (_, v, c) <- usedRef ]) (Map.delete r envB)
                  b2 <- rc ctx env' live b1
                  return (Just (p, MExpr (mRep b) (MSpec r (cellFields cell) [ (v, c, i) | (i, v, c) <- usedRef ] tok b2)))
          where
            usedNames = Map.keysSet (fvOf ctx b)
            usedRef = [ (i, v, c) | (i, v, c) <- cellVars cell, refClass c, Set.member v usedNames ]
            fieldOk (i, _, c) = c == cellFields cell !! i
            consumed = ownedVars (cOwn ctx) b
            allConsumed = all (\(_, v, _) -> Set.member v consumed) usedRef
            placed t ce = if reuseOn then objSizeClass (cellFields ce) >>= \k -> placeToken t k b else Nothing
        _ -> return Nothing
    -- S6: the scrutinee is an owned variable that some arm of the branch still uses, and the branch consumes pattern variables: they
    -- stay views until the scrutinee dies, and its drop is specialized there (`lateSpec`)
    lateBranch self envB p b =
      case (self, mRep s, cellOfPat p) of
        (Just r, CRef, Just cell)
          | specOn, lateOn, Map.member r envB, not (Set.member r live), Set.member r (fvNames ctx b)
          , all (\(i, _, c) -> c == cellFields cell !! i) usedRef
          , not (null [ v | (_, v, _) <- usedRef, Set.member v (ownedVars (cOwn ctx) b) ])
          , lateOk ctx r (Set.fromList binders) b ->
              Just ctx { cViews = foldr (\v m -> Map.insert v r m) (cViews ctx) binders
                       , cDeferred = foldr Set.insert (cDeferred ctx) binders
                       , cLate = Map.insert r cell (cLate ctx) }
          where
            usedNames = Map.keysSet (fvOf ctx b)
            usedRef = [ (i, v, c) | (i, v, c) <- cellVars cell, refClass c, Set.member v usedNames ]
            binders = [ v | (_, v, c) <- cellVars cell, refClass c ]
        _ -> Nothing
    viewBranch root envB p b =
              do  let used = Map.keysSet (fvOf ctx b)
                  let consumed = ownedVars (cOwn ctx) b
                  let binders = [ (v, c) | (v, c) <- patBinders p, refClass c, Set.member v used ]
                  let dups = [ (v, c) | (v, c) <- binders, Just _ <- [root], Set.member v consumed ]
                  let views = [ v | (v, _) <- binders, Just _ <- [root], not (Set.member v consumed) ]
                  let ctx' = ctx { cViews = foldr (\v m -> maybe m (\r -> Map.insert v r m) root) (cViews ctx) views }
                  b' <- rc ctx' (Map.union (Map.fromList dups) envB) live b
                  return (p, if null dups then b' else MExpr (mRep b) (MDup dups b'))


-- S6, TAKE (docs/STAGE4-S6.md). `unsafeGet i a` gives a counted copy of the element, so while the array holds its reference the element
-- is shared and an update of it copies (`Array.setHelp`: the subtree is read, updated, and stored back at the same index). When
--   * `a` is an owned variable and the element is a plain reference,
--   * `i` is a variable or a literal,
--   * in `rest` (what is evaluated after the read) every use of `a` is the array of `unsafeSet i _ a` with the same `i`, whose stored
--     value does not use `a`, with at most one such update on a path and at least one in all,
-- the read becomes `unsafeTake i a`: the element is moved out of a unique array, which then holds a placeholder at `i` that nothing can
-- see (the update overwrites it, a path without the update only drops the array). `a` is only borrowed by the take.
takeCall :: Ctx -> Env -> Live -> MExpr -> [MExpr] -> Maybe MExpr
takeCall ctx env live v rest =
  case mNode v of
    MCall h [i, a]
      | takeOn, MKernel name key <- mNode h, Just (takeName, setName) <- takeFor name, elemOk name key
      -- the array must die at its update: when it is used after the whole expression (an inlined `Vector.update` of a vector that the
      -- caller still holds) the update gets a count first, and the take would empty a vector that is shared afterwards
      , MLocal t <- mNode a, Map.member t env, not (Set.member t live), indexAtom i
      , Just counts <- mapM (updatesOf setName t i) rest, maximum (0 : counts) == 1 ->
          Just v { mNode = MCall h { mNode = MKernel takeName key } [i, a] }
    _ -> Nothing
  where
    -- a JsArray holds words: only a plain reference is taken. A Vector (V1) holds its elements flat: a reference, or a struct with
    -- reference components (a struct of scalars is copied by the read, there is nothing to take)
    elemOk name key
      | name == unsafeGetKernel = key == Key [ByClass CRef] && mRep v == CRef
      | otherwise = CRef `elem` leavesOf (mRep v)
    indexAtom i = case mNode i of { MLocal _ -> True; MLit _ -> True; _ -> False }
    sameAtom i j = case (mNode i, mNode j) of { (MLocal x, MLocal y) -> x == y; (MLit x, MLit y) -> x == y; _ -> False }
    uses t e = Map.member t (fvOf ctx e)
    -- the largest number of updates of `t` at `i` on a path through `e`; Nothing when `t` is used in another way
    updatesOf :: String -> String -> MExpr -> MExpr -> Maybe Int
    updatesOf setName t i e
      | not (uses t e) = Just 0
      | MCall h [j, x, a] <- mNode e, MKernel name _ <- mNode h, name == setName, MLocal t' <- mNode a, t' == t =
          if sameAtom i j && not (uses t x) then Just 1 else Nothing
      | otherwise =
          let one = updatesOf setName t i
              atMostOne r = case r of { Just k | k <= 1 -> r; _ -> Nothing }
          in atMostOne $
             case mNode e of
               MIf bs f -> do { cs <- mapM (one . fst) bs; xs <- mapM (one . snd) bs; y <- one f; return (sum cs + maximum (y : xs)) }
               MCase sc bs -> do { c <- one sc; xs <- mapM (one . snd) bs; return (c + maximum (0 : xs)) }
               _ | null (children e) -> Nothing
                 | otherwise -> fmap sum (mapM one (children e))


{-# NOINLINE aliasLetOn #-}
-- | S7 part 3: the alias of a dying owned scrutinee becomes the owner (`rcCase`); off with `FICUS_NO_ALIAS_LET=1`
aliasLetOn :: Bool
aliasLetOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_ALIAS_LET"))


{-# NOINLINE stealOn #-}
stealOn :: Bool
stealOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_STEAL"))


{-# NOINLINE lateOn #-}
lateOn :: Bool
lateOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_LATE_SPEC"))


{-# NOINLINE takeOn #-}
takeOn :: Bool
takeOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_TAKE"))


-- the S4 switches (experiments and the fault tests: the default is on, as the pass is meant to be used)
{-# NOINLINE specOn #-}
specOn :: Bool
specOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_SPEC"))


{-# NOINLINE reuseOn #-}
reuseOn :: Bool
reuseOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_REUSE"))


-- | the indices (among the reference leaves of a struct with these fields) of the leaves of field i
leafRange :: [Class] -> Int -> [Int]
leafRange fs i =
  let before = nptrOf (take i fs)
  in [before .. before + nptrOf [fs !! i] - 1]


-- FAULT INJECTION (the tests of the checker)

-- | the program with the n-th site removed: a program that the checker must reject, because everything the pass inserts is needed.
-- The sites, counting in order through the clones: every `MDup`, `MDrop` and `MUnpack`, and (S4) every drop specialization (the whole
-- `MSpec`: counts and token are gone), the token of an `MSpec` (the later `MReuse` and `MFreeTok` then name a token that does not exist),
-- every `MReuse` (the token is never used: the cell leaks) and every `MFreeTok`. With `reuseOnly` only the S4 sites are counted.
-- `Nothing` when there are not that many sites.
rcMutate :: Bool -> Int -> MProgram -> Maybe MProgram
rcMutate reuseOnly n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    -- is this the site to remove? (a site of the other kind is not counted when `reuseOnly`)
    hit :: Bool -> State Int Bool
    hit s4 =
      if reuseOnly && not s4 then return False
      else do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MDup vs b -> site False (MDup vs) b e
        MDrop vs b -> site False (MDrop vs) b e
        MReuse t b -> do { h <- hit True; b' <- mut b; return (if h then b' else e { mNode = MReuse t b' }) }
        MFreeTok t b -> do { h <- hit True; b' <- mut b; return (if h then b' else e { mNode = MFreeTok t b' }) }
        MSpec s fcs bs mt b ->
          do  gone <- hit True
              noTok <- maybe (return False) (const (hit True)) mt
              b' <- mut b
              return (if gone then b' else e { mNode = MSpec s fcs bs (if noTok then Nothing else mt) b' })
        node -> do { node' <- mutNode node; return e { mNode = node' } }
    site s4 con b e =
      do  h <- hit s4
          b' <- mut b
          return (if h then b' else e { mNode = con b' })
    pair f x = do { x' <- mut x; return (f, x') }
    mutNode node =
      case node of
        MCall f as -> do { f' <- mut f; as' <- mapM mut as; return (MCall f' as') }
        MLam ps b -> do { b' <- mut b; return (MLam ps b') }
        MIf bs f -> do { bs' <- mapM (\(c, b) -> do { c' <- mut c; b' <- mut b; return (c', b') }) bs; f' <- mut f; return (MIf bs' f') }
        MLetVal v x b -> do { x' <- mut x; b' <- mut b; return (MLetVal v x' b') }
        MSeq a b -> do { a' <- mut a; b' <- mut b; return (MSeq a' b') }
        MCase sc bs -> do { sc' <- mut sc; bs' <- mapM (\(pt, b) -> do { b' <- mut b; return (pt, b') }) bs; return (MCase sc' bs') }
        MAccess r f i -> do { r' <- mut r; return (MAccess r' f i) }
        MUpdate r fs -> do { r' <- mut r; fs' <- mapM (\(f, x) -> pair f x) fs; return (MUpdate r' fs') }
        MRecord fs -> do { fs' <- mapM (\(f, x) -> pair f x) fs; return (MRecord fs') }
        MTuple xs -> MTuple <$> mapM mut xs
        MList xs -> MList <$> mapM mut xs
        MOwn b -> MOwn <$> mut b
        MUnpack s c bs b -> do { h <- hit False; b' <- mut b; return (if h then mNode b' else MUnpack s c bs b') }
        other -> return other


-- | S6 fault injection (`FICUS_RC_MUTATE=sK`): the K-th S6 site is broken, and the checker must reject the program. The sites: a take
-- (its index becomes a literal that no update uses, so the placeholder could be seen) and an owning call (it becomes an ordinary call,
-- which does not consume the function value).
rcMutateS6 :: Int -> MProgram -> Maybe MProgram
rcMutateS6 n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MCall h [i, a] | MKernel name _ <- mNode h, isTakeKernel name ->
          do  broken <- hit
              return (if broken then e { mNode = MCall h [i { mNode = MLit (LInt 4095) }, a] } else e)
        MCall h (f : rest) | MKernel name _ <- mNode h, name == applyOwnKernel ->
          do  broken <- hit
              rest' <- mapM mut rest
              return (if broken then e { mNode = MCall f rest' } else e { mNode = MCall h (f : rest') })
        node -> do { node' <- kids node; return e { mNode = node' } }
    kids node =
      case node of
        MCall f as -> do { f' <- mut f; as' <- mapM mut as; return (MCall f' as') }
        MIf bs f -> do { bs' <- mapM (\(c, b) -> do { c' <- mut c; b' <- mut b; return (c', b') }) bs; f' <- mut f; return (MIf bs' f') }
        MLetVal v x b -> do { x' <- mut x; b' <- mut b; return (MLetVal v x' b') }
        MSeq a b -> do { a' <- mut a; b' <- mut b; return (MSeq a' b') }
        MCase sc bs -> do { sc' <- mut sc; bs' <- mapM (\(pt, b) -> do { b' <- mut b; return (pt, b') }) bs; return (MCase sc' bs') }
        MAccess r f i -> do { r' <- mut r; return (MAccess r' f i) }
        MRecord fs -> do { fs' <- mapM (\(f, x) -> do { x' <- mut x; return (f, x') }) fs; return (MRecord fs') }
        MTuple xs -> MTuple <$> mapM mut xs
        MList xs -> MList <$> mapM mut xs
        MDup vs b -> MDup vs <$> mut b
        MDrop vs b -> MDrop vs <$> mut b
        MOwn b -> MOwn <$> mut b
        MUnpack sv c bs b -> MUnpack sv c bs <$> mut b
        MSpec sv fcs bs mt b -> MSpec sv fcs bs mt <$> mut b
        MReuse t b -> MReuse t <$> mut b
        MFreeTok t b -> MFreeTok t <$> mut b
        other -> return other


-- | E1p fault injection (`FICUS_RC_MUTATE=pK`): the K-th fault at a split site (an `MUnpack` of a split: its case binds `_sp` variables),
-- which the checker must reject. Per site, in this order:
--   1. a field dropped twice: the first variable that takes leaves is dropped at the start of the unpack's body (and still used there);
--   2. the drop of an unused field skipped: a reference field the split does not bind is taken by a variable nothing uses (a leak);
--      only where the struct has such a field;
--   3. a field moved and also read: the body first reads a reference field of the struct itself, which the unpack has consumed.
rcMutateSplit :: Int -> MProgram -> Maybe MProgram
rcMutateSplit n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    isSplit fs = not (null fs) && all (\(_, v, _) -> "_sp" `List.isPrefixOf` v) fs
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MCase sc [(p@(MPat pc (PRecord fs)), MExpr bc (MUnpack s c@(CStruct cfs) bs b))] | isSplit fs ->
          do  b1 <- mut b
              let refFields = [ (i, fc) | (i, fc) <- zip [0 :: Int ..] cfs, refClass fc ]
                  unbound = [ (i, fc) | (i, fc) <- refFields, i `notElem` [ j | (j, _, _) <- fs ] ]
              m1 <- case bs of { (v, vc, _) : _ -> fmap (\h -> if h then Just (bs, fs, MExpr bc (MDrop [(v, vc)] b1)) else Nothing) hit; [] -> return Nothing }
              m2 <- case unbound of
                      (i, fc) : _ -> fmap (\h -> if h then Just (bs ++ [("_spmut", fc, leafRange cfs i)], fs ++ [(i, "_spmut", fc)], b1) else Nothing) hit
                      [] -> return Nothing
              m3 <- case refFields of
                      (i, fc) : _ ->
                        fmap (\h -> if h then Just (bs, fs, MExpr bc (MLetVal "_spmut" (MExpr fc (MOwn (MExpr fc (MAccess (MExpr c (MLocal s)) "f" i))))
                                                                     (MExpr bc (MDrop [("_spmut", fc)] b1))))
                                    else Nothing) hit
                      [] -> return Nothing
              let (bs', fs', b') = case (m1, m2, m3) of
                    (Just r, _, _) -> r
                    (_, Just r, _) -> r
                    (_, _, Just r) -> r
                    _ -> (bs, fs, b1)
              sc' <- mut sc
              return e { mNode = MCase sc' [(p { mpNode = PRecord fs', mpRep = pc }, MExpr bc (MUnpack s c bs' b'))] }
        node -> do { node' <- kids node; return e { mNode = node' } }
    kids node =
      case node of
        MCall f as -> do { f' <- mut f; as' <- mapM mut as; return (MCall f' as') }
        MIf bs f -> do { bs' <- mapM (\(c, b) -> do { c' <- mut c; b' <- mut b; return (c', b') }) bs; f' <- mut f; return (MIf bs' f') }
        MLetVal v x b -> do { x' <- mut x; b' <- mut b; return (MLetVal v x' b') }
        MSeq a b -> do { a' <- mut a; b' <- mut b; return (MSeq a' b') }
        MCase sc bs -> do { sc' <- mut sc; bs' <- mapM (\(pt, b) -> do { b' <- mut b; return (pt, b') }) bs; return (MCase sc' bs') }
        MAccess r f i -> do { r' <- mut r; return (MAccess r' f i) }
        MRecord fs -> do { fs' <- mapM (\(f, x) -> do { x' <- mut x; return (f, x') }) fs; return (MRecord fs') }
        MTuple xs -> MTuple <$> mapM mut xs
        MList xs -> MList <$> mapM mut xs
        MDup vs b -> MDup vs <$> mut b
        MDrop vs b -> MDrop vs <$> mut b
        MOwn b -> MOwn <$> mut b
        MUnpack sv c bs b -> MUnpack sv c bs <$> mut b
        MSpec sv fcs bs mt b -> MSpec sv fcs bs mt <$> mut b
        MReuse t b -> MReuse t <$> mut b
        MFreeTok t b -> MFreeTok t <$> mut b
        other -> return other


-- | R2b 2, fault injection (`FICUS_RC_MUTATE=vK`): the K-th count that keeps the root of a borrowed view alive across an owned argument
-- of the same call is removed. The site: `let r = call in drop [.., n, ..] r`, where `n` is the root of a view the call borrows (the head
-- of a call of a function value; an argument of a kernel at a letter other than `o`), and an owned argument of the call dups `n` (the
-- `liveBase` dup of `callArgs`). The fault removes that dup and the drop of `n` after the call: the counts still balance, but the owned
-- argument now takes the last count of `n` before the call reads the view (a use after free). The checker must reject it.
rcMutateView :: Int -> MProgram -> Maybe MProgram
rcMutateView n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MLetVal r (MExpr vc (MCall h args)) (MExpr bc (MDrop drops body@(MExpr _ (MLocal r')))) | r == r' ->
          do  args' <- mapM mut args
              let (roots, ownedIx) = guarded h args'
              let go [] as ds = return (as, ds)
                  go (x : xs) as ds
                    | x `elem` map fst ds, Just (i, a') <- firstDup x [ (i, a) | (i, a) <- zip [0 :: Int ..] as, i `elem` ownedIx ] =
                        do  broken <- hit
                            if broken
                              then return ([ if j == i then a' else a | (j, a) <- zip [0 ..] as ], deleteFirst x ds)
                              else go xs as ds
                    | otherwise = go xs as ds
              (args2, drops2) <- go (List.nub roots) args' drops
              let call = MExpr vc (MCall h args2)
              return e { mNode = MLetVal r call (if null drops2 then body else MExpr bc (MDrop drops2 body)) }
        node -> do { node' <- descendRc mut node; return e { mNode = node' } }
    -- the roots of the views the call borrows, and the positions of its owned arguments
    guarded h args =
      case mNode h of
        MKernel name key
          | name == applyOwnKernel -> ([], [])
          | Just sig <- kernelSig name key, length sig == length args ->
              ( [ x | (l, a) <- zip sig args, l /= 'o', refClass (mRep a), Just x <- [viewRoot a] ]
              , [ i | (i, l, a) <- zip3 [0 ..] sig args, l == 'o' || not (refClass (mRep a)) ] )
          | otherwise -> ([], [])
        MLocal _ -> (maybe [] pure (viewRoot h), [0 .. length args - 1])
        MAccess _ _ _ -> (maybe [] pure (viewRoot h), [0 .. length args - 1])
        _ -> ([], [])
    firstDup x cands =
      case [ (i, a') | (i, a) <- cands, let (a', found) = removeDup x a, found ] of
        r : _ -> Just r
        [] -> Nothing
    deleteFirst x ds = case break ((== x) . fst) ds of { (pre, _ : post) -> pre ++ post; _ -> ds }
    removeDup :: String -> MExpr -> (MExpr, Bool)
    removeDup x e0 = runState (rm e0) False
      where
        rm :: MExpr -> State Bool MExpr
        rm e =
          do  done <- get
              if done then return e else
                case mNode e of
                  MDup vs b | x `elem` map fst vs ->
                    do  put True
                        let vs' = deleteFirst x vs
                        return (if null vs' then b else e { mNode = MDup vs' b })
                  node -> do { node' <- descendRc rm node; return e { mNode = node' } }


-- | R2b 3, fault injection (`FICUS_RC_MUTATE=uK`): at the K-th `MUnpack` that binds two variables of the same class, their leaf ranges
-- are swapped. The counts are the same, but each variable takes the leaves of the other's field (wrong values, or a leaf dropped while a
-- variable still reads it). The checker must reject it.
rcMutateUnpack :: Int -> MProgram -> Maybe MProgram
rcMutateUnpack n program =
  let (clones', total) = runState (mapM mutDef (mpClones program)) 0
  in if total > n then Just program { mpClones = clones' } else Nothing
  where
    hit :: State Int Bool
    hit = do { k <- get; put (k + 1); return (k == n) }
    mutDef d =
      case mdBody d of
        Nothing -> return d
        Just b -> do { b' <- mut b; return d { mdBody = Just b' } }
    mut :: MExpr -> State Int MExpr
    mut e =
      case mNode e of
        MUnpack s c bs b ->
          do  b' <- mut b
              case [ (i, j) | (i, (_, ci, xi)) <- zip [0 :: Int ..] bs, (j, (_, cj, xj)) <- zip [0 ..] bs, i < j, ci == cj, xi /= xj ] of
                (i, j) : _ ->
                  do  broken <- hit
                      let ix k = let (_, _, x) = bs !! k in x
                          swap k (v, vc, x) = if k == i then (v, vc, ix j) else if k == j then (v, vc, ix i) else (v, vc, x)
                      return e { mNode = MUnpack s c (if broken then zipWith swap [0 ..] bs else bs) b' }
                [] -> return e { mNode = MUnpack s c bs b' }
        node -> do { node' <- descendRc mut node; return e { mNode = node' } }


-- | the sub-expressions of a node (the Rc nodes included) replaced
descendRc :: Applicative f => (MExpr -> f MExpr) -> MNode -> f MNode
descendRc go node =
  case node of
    MCall f as -> MCall <$> go f <*> traverse go as
    MLam ps b -> MLam ps <$> go b
    MIf bs f -> MIf <$> traverse (\(c, b) -> (,) <$> go c <*> go b) bs <*> go f
    MLetVal v x b -> MLetVal v <$> go x <*> go b
    MSeq a b -> MSeq <$> go a <*> go b
    MCase sc bs -> MCase <$> go sc <*> traverse (\(p, b) -> (,) p <$> go b) bs
    MAccess r f i -> (\r' -> MAccess r' f i) <$> go r
    MUpdate r fs -> MUpdate <$> go r <*> traverse (\(f, x) -> (,) f <$> go x) fs
    MRecord fs -> MRecord <$> traverse (\(f, x) -> (,) f <$> go x) fs
    MTuple xs -> MTuple <$> traverse go xs
    MList xs -> MList <$> traverse go xs
    MDup vs b -> MDup vs <$> go b
    MDrop vs b -> MDrop vs <$> go b
    MUnpack s c bs b -> MUnpack s c bs <$> go b
    MSpec s fcs bs mt b -> MSpec s fcs bs mt <$> go b
    MReuse t b -> MReuse t <$> go b
    MFreeTok t b -> MFreeTok t <$> go b
    MOwn b -> MOwn <$> go b
    other -> pure other
