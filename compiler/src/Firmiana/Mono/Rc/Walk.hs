{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Rc.Walk
  ( rc
  )
  where


-- Firmiana.Mono.Rc: the walk that inserts the counts (one mutually recursive group).


import Control.Monad (foldM)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.List as List
import Data.Maybe (isJust)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import Firmiana.Mono.Borrow
import Firmiana.Mono.Class
import Firmiana.Mono.Free
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel (kernelResultBorrowed, kernelSig, applyOwnKernel)
import Firmiana.Mono.Layout (objSizeClass)
import Firmiana.Mono.LeafSplit (Plan(..), planSplit, dealiasOnly, rewriteSplit)
import Firmiana.Mono.Reuse

import Firmiana.Mono.Rc.ConstLet (constLet)
import Firmiana.Mono.Rc.Base (Env, Live, RS(..), RM, Ctx(..), failRc, fresh, fvOf, fvNames, neededAfter, consumedAfter, closureValue, Use(..), useOf, staticValue, staticFn, isView, isAtom, aliasLetOn, stealOn, lateOn, specOn, reuseOn, leafRange)
import Firmiana.Mono.Rc.LateArms (lateArms, settle)
import Firmiana.Mono.Rc.Reuse (lateOk, renameLocal, takeCall)
import Firmiana.Mono.Rc.StrGrow (growCall)
import Firmiana.Mono.Rc.Tree (specTree)
import Firmiana.Mono.ReuseTree (inOrder, treesOn)
import Firmiana.Mono.ReuseYield (placeYield)



-- | the expression, consuming every owned variable of `env` that is not in `live` (and using `live` without consuming it):
-- the variables of `env` that the expression does not use and `live` does not need are dropped first
rc :: Ctx -> Env -> Live -> MExpr -> RM MExpr
rc ctx env live e =
  do  let fvE = fvNames ctx e
      let dead = [ (n, c) | (n, c) <- Map.toList env, not (Set.member n fvE), not (Set.member n live) ]
      let env' = foldr (Map.delete . fst) env dead
      case [ (r, cell) | (r, _) <- dead, Just cell <- [Map.lookup r (cLate ctx)] ] of
        (r, cell) : _ -> lateSpec ctx env live e r cell
        [] | Just (ctx', counted) <- settle ctx env' live e ->
          -- REUSE-2 2e: the late scrutinee is used here together with its pattern variables: those that `e` consumes get a count
          do  e' <- rc ctx' (Map.union (Map.fromList counted) env') live e
              let e1 = if null counted then e' else MExpr (mRep e) (MDup counted e')
              return (if null dead then e1 else MExpr (mRep e) (MDrop dead e1))
        [] ->
          do  split <- trySplit ctx env' live e
              -- the dealias may take the last use of a variable away (`let n = q in ..` with `n` not used): it is dead now, start again
              let orphan e1 = or [ not (Set.member n fvE1) && not (Set.member n live) | let fvE1 = fvNames ctx e1, n <- Map.keys env' ]
              e' <- case split of
                      Just e1 | orphan e1 -> rc ctx env' live e1
                      Just e1 -> rcNode ctx env' live e1
                      Nothing -> rcNode ctx env' live e
              return (if null dead then e' else MExpr (mRep e) (MDrop dead e'))


-- | E1p, the leaf split (docs/E1P-DESIGN.md section 2): an owned struct variable `m` that dies in `e`, whose uses in `e` are field
-- reads and owned whole uses, and where that saves a count (Firmiana.Mono.LeafSplit.planSplit), is taken apart at the start of `e`:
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
              do  modify' (\s -> s { rsSplits = (rsClone s, rsWhere s) : rsSplits s })     -- counted with the splits (FIRMIANA_SPLIT_STATS, the counter reset)
                  return (Just e')
            [] -> return Nothing
        (m, fs, plan) : _ ->
          do  k <- gets rsSplitN
              modify' (\s -> s { rsSplitN = k + 1, rsSplits = (rsClone s, rsWhere s) : rsSplits s })
              let names = Map.fromList [ (i, f) | (i, f, _) <- plFields plan ]
                  -- by position (E1p review fix 1): a field called `f0` at another position cannot give a second variable of the same name
                  var i = "_sp" ++ inOrder k ++ "_" ++ show i ++ maybe "" ("_" ++) (Map.lookup i names)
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
          placed t = if reuseOn then objSizeClass (cellFields cell) >>= \k -> placeYield (ocFresh (cOwn ctx)) (cCaps ctx) cell t k e else Nothing
      tok <- if isJust (placed "?") then fmap Just fresh else return Nothing
      let e1 = maybe e id (tok >>= placed)
          env' = Map.union (Map.fromList [ (v, c) | (_, v, c) <- usedRef ]) (Map.delete r env)
      e2 <- rc ctx' env' live e1
      return (MExpr (mRep e) (if null usedRef && tok == Nothing then MDrop [(r, CRef)] e2
                              else MSpec r (cellFields cell) [ (v, c, i) | (i, v, c) <- usedRef ] tok e2))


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
      | Just v' <- takeCall ctx env live v [n] [b] -> rcNode ctx env live (node (MLetVal n v' b))
      -- INLINE-1: another name of a top level value: borrowed (Firmiana.Mono.Rc.ConstLet)
      | constLet (cClones ctx) v, not (Set.member n (fvNames ctx b)) -> rcNode ctx env live b       -- LiftConst took its uses away
      | constLet (cClones ctx) v ->
          do  b' <- rc ctx { cViews = Map.delete n (cViews ctx) } (Map.delete n env) live b
              return (node (MLetVal n v b'))
    MLetVal n v b ->
      do  let liveV = Set.union live (Set.delete n (neededAfter ctx b))
          v' <- rc ctx env liveV v
          let env1 = consumedAfter env liveV
          let env2 = if refClass (mRep v) then Map.insert n (mRep v) env1 else env1
          b' <- rc ctx env2 live b
          return (node (MLetVal n v' b'))
    MSeq a b ->
      do  let liveA = Set.union live (neededAfter ctx b)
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
    MReuse t kept x -> do { x' <- rcNode ctx env live x; return (node (MReuse t kept x')) }          -- placed by `specBranch` before the pass runs
    MFreeTok t x -> do { x' <- rc ctx env live x; return (node (MFreeTok t x')) }


  where
    -- an owned variable that is not used again, or an expression (a temporary): nothing else holds the struct
    dying r = case mNode r of
      MLocal n -> Map.member n env && not (Set.member n live)
      _ -> not (isView ctx r)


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


-- | a call of a function value: the function is borrowed, the arguments are consumed (`fmn_apN`)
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
      -- computed for this call): the call consumes it (`fmn_ap<n>_own`), so a partial application that nobody else holds gives its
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
    -- STR-4: `++` consumes the operands that die in it
    _ | Just grow <- growCall ctx env live name key args ->
      rcKernel ctx env live (MExpr cls (MCall (MExpr CUnit (MKernel grow (Key []))) args)) grow (Key []) args
    _ ->
      case kernelSig name key of
        Nothing -> failRc ("the kernel function " ++ name ++ " has no ownership signature") >> return e
        Just sigText
          | length sigText /= length args ->
              failRc ("the kernel function " ++ name ++ " has a signature of " ++ show (length sigText) ++ " letters and " ++ show (length args) ++ " arguments") >> return e
          | otherwise ->
              let uses = zipWith (\l a -> (if staticFn ctx name a then UStatic else useOf ctx l a, a)) sigText args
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
      do  let afterC = Set.unions (neededAfter ctx b : neededAfter ctx final : [ Set.union (neededAfter ctx c') (neededAfter ctx b') | (c', b') <- rest ])
          let liveC = Set.union live afterC
          c' <- rc ctx env liveC c
          let env' = consumedAfter env liveC
          b' <- rc ctx { cConds = (c, b) : cConds ctx } env' live b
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
    _ | Just s' <- takeCall ctx env live s (concat [ map fst (patBinders p) | (p, _) <- bs ]) (map snd bs) -> rcCase ctx env live cls s' bs
    _ ->
      do  t <- fresh
          let liveS = Set.union live (Set.unions [ Set.difference (neededAfter ctx b) (Set.fromList (map fst (patBinders p))) | (p, b) <- bs ])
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
                  do  spec <- if treesOn () then treeBranch self envB p b else specBranch self envB p b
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
    -- REUSE-2 2a (Firmiana.Mono.Rc.Tree): the same for a pattern that is a tree of cells (inner constructor patterns, literals and
    -- enumeration constants as tests); a pattern of S4 is a tree of one cell
    treeBranch self envB p b =
      case (self, mRep s) of
        (Just r, CRef) -> specTree rc ctx envB live r p b
        _ -> return Nothing
    -- S6: the scrutinee is an owned variable that some arm of the branch still uses, and the branch consumes pattern variables: they
    -- stay views until the scrutinee dies, and its drop is specialized there (`lateSpec`)
    lateBranch self envB p b =
      case (self, mRep s, cellOfPat p) of
        (Just r, CRef, Just cell)
          | specOn, lateOn, Map.member r envB, not (Set.member r live), Set.member r (fvNames ctx b)
          , all (\(i, _, c) -> c == cellFields cell !! i) usedRef
          , not (null [ v | (_, v, _) <- usedRef, Set.member v (ownedVars (cOwn ctx) b) ])
          , lateOk ctx r (Set.fromList binders) b || lateArms ctx r cell b ->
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
