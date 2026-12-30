{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.Functions
  ( genFunction
  , genValue
  )
  where


-- Firmiana.Mono.CGen: the C functions of clones and values.


import Control.Monad (forM, forM_, replicateM_, when)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.Maybe as Maybe
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.List as List
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout

import Firmiana.Mono.CGen.Base (G(..), CG, Info(..), emit, indented, openFunction, declare, fresh, restart, failWith)
import Firmiana.Mono.CGen.CText (functionName, valueName, localName, signature, cloneComment, condText, cString)
import Firmiana.Mono.CGen.Values (allocSitesOn, adaptOwn, unpackDrops, freeToken, dupVars, dropVars, siteName)
import Firmiana.Mono.CGen.Expr (genExpr, genTail, genOut, genCase)
import Firmiana.Mono.CGen.SpecTree (specChain)
import qualified Firmiana.Mono.CGen.ClosureSlots as ClosureSlots
import qualified Firmiana.Mono.CGen.ClosureTail as ClosureTail
import qualified Firmiana.Mono.CGen.IfChain as IfChain
import qualified Firmiana.Mono.CGen.RangeGuard as RangeGuard
import qualified Firmiana.Mono.InitSplit as InitSplit
import qualified Firmiana.Mono.MtMode as MtMode
import qualified Firmiana.Mono.CGen.StrideGuard as StrideGuard
import qualified Firmiana.Mono.CGen.VecOps as VecOps
import Firmiana.Mono.RangeGuardCheck (fastDef)
import Firmiana.Mono.Tail (jumpsOf, takeJump)
import qualified Firmiana.Mono.Unroll as Unroll


genFunction :: Info -> MDef -> CG ()
genFunction info d =
  do  modify' (\g -> g { gWhere = functionName d, gSite = siteName d })
      restart
      emit (cloneComment d)
      -- CLO-FIX1: does it write its result to a place of the caller? gRetOut belongs to this function. No part can leave it set for the next
      -- function, value or closure: it is set here, for every function, and cleared below, and nothing leaves in between (failWith only
      -- notes the message). `absorb` (CGen.Program) does not take it over from a part
      toOut <- gets (Set.member (mdClone d) . gOuts)
      let headText = if toOut then ClosureTail.outSignature info d else signature info d
      modify' (\g -> g { gRetOut = toOut, gColdAlloc = InitSplit.isPart d })
      -- GG-1 rule 1 (Firmiana.Mono.LeafInline): a leaf of a hot loop
      emit ((if Set.member (mdClone d) (iHot info) then hotInline else if ClosureSlots.outOfLine info (mdClone d) || InitSplit.isPart d then coldOut else if Set.member (mdClone d) (iMapped info) then plainInline else id) headText ++ " {")
      when allocSitesOn (emit "  FMN_ENTER();")
      -- a loop has a range guard, a stride guard (PT-1) or none: the lines of its condition, the comment, and F
      let guard = case (Map.lookup (mdClone d) (iGuards info), Map.lookup (mdClone d) (iStrides info)) of
                    (Just u, _) -> Just (RangeGuard.entryTest d u, RangeGuard.fastComment d, fastDef (iClones info) d u, Nothing)
                    (_, Just (u, fast)) -> Just (StrideGuard.entryTest d u, StrideGuard.fastComment d, fast, Unroll.unrollPlan fast u)
                    _ -> Nothing
          isCopy = Set.member (mdClone d) (iStrideCopies info)
      -- RANGE-3: the condition comes first: the lengths are those of the arguments, and nothing has happened yet
      forM_ guard (\(conds, _, _, _) -> mapM_ (emit . ("  " ++)) conds)
      modify' (\g -> g { gSelf = Just (mdClone d), gSelfParams = map fst (mdParams d) })
      mtOn <- gets gMt
      -- HOIST-1 (Firmiana.Mono.Hoist): the vectors of a loop tested once at entry. The default: a shared vector is copied here and the
      -- body's updates need no test. FIRMIANA_HOIST_DISPATCH=1 (ucDispatch): when they are unique the loop goes on in its unique clone;
      -- otherwise in this body, unchanged (no test in its self tail call: that one defeated GCC's constant propagation, gourdon +46%).
      let claim = Map.lookup (mdClone d) (iUnique info)
          entryPs = [ localName (fst (mdParams d !! i)) | i <- maybe [] ucEntry claim ]
          test = List.intercalate " && " [ MtMode.rcIsOne mtOn p | p <- entryPs ]
          callOf cu = functionName cu ++ "(" ++ List.intercalate ", " (map (localName . fst) (mdParams d)) ++ ")"
      rcMode <- gets gRc
      let dispatch = case (rcMode, claim >>= ucDispatch >>= \c -> Map.lookup c (iClones info)) of
                       (True, Just cu) | not (null entryPs) -> Just (test, callOf cu)
                       _ -> Nothing
      modify' (\g -> g { gUniq = if rcMode then maybe Set.empty ucNames claim else Set.empty, gDispatch = dispatch })
      case dispatch of
        Just (t, call) | toOut -> emit ("  if (" ++ t ++ ") { *fmn_out = " ++ call ++ "; return; }")
                       | otherwise -> emit ("  if (" ++ t ++ ") return " ++ call ++ ";")
        Nothing ->
          when rcMode $
            forM_ entryPs $ \p ->
              do  site <- gets gSite
                  emit ("  " ++ p ++ " = fmn_vector_own(" ++ p ++ ", \"" ++ fst (cString site) ++ "\");")
      -- VEC-OPS: a copy loop without a guard: one memcpy before its head (after the ownership test above)
      when (rcMode && Maybe.isNothing guard) $
        forM_ (VecOps.copyLoop (iClones info) d) (mapM_ (emit . ("  " ++)))
      -- RANGE-3: the fast loop F, the loop without the bounds tests that the claim proves. It stands in the same function (one frame of
      -- the C stack for both loops, RANGE-3 review S1) and never goes on to the loop after it: each of its paths returns or jumps to its head
      forM_ guard $ \(_, comment, fast, plan) ->
        do  emit ("  if (" ++ RangeGuard.fastBranch ++ ") {  " ++ comment)
            modify' (\g -> g { gFast = True })
            indented (genBodyWith info fast plan)
            modify' (\g -> g { gFast = False })
            emit "  }"
      -- PT-1: a helper without bounds tests is a part of a fast loop: -DFMN_CHECK tests its indices too
      modify' (\g -> g { gFast = isCopy })
      genBodyWith info d Nothing
      modify' (\g -> g { gSelf = Nothing, gUniq = Set.empty, gDispatch = Nothing, gFast = False, gRetOut = False, gColdAlloc = False })
      emit "}"
      emit ""


-- `static T f(..)` written `static inline FMN_ALWAYS_INLINE T f(..)`
hotInline :: String -> String
hotInline s = case List.stripPrefix "static " s of { Just rest -> "static inline FMN_ALWAYS_INLINE " ++ rest; Nothing -> s }


-- `static T f(..)` written `static inline T f(..)` (INLINE-1, Firmiana.Mono.CGen.MapInline)
plainInline :: String -> String
plainInline s = case List.stripPrefix "static " s of { Just rest -> "static inline " ++ rest; Nothing -> s }


-- `static T f(..)` written `static FMN_NOINLINE T f(..)`
coldOut :: String -> String
coldOut s = case List.stripPrefix "static " s of { Just rest -> "static FMN_NOINLINE " ++ rest; Nothing -> s }


-- the statements of a body; a loop around them when there is a self tail call. GG-1 rule 3 (Firmiana.Mono.Unroll): with a plan, F's turn
-- 4 times behind one test first, each copy in `do { } while (0)` (its `continue` ends the copy)
genBodyWith :: Info -> MDef -> Maybe Unroll.Plan -> CG ()
genBodyWith info d plan =
  do  saved <- gets gOut
      savedIndent <- gets gIndent
      -- the body is generated first to know whether a loop is needed
      modify' (\g -> g { gOut = [], gIndent = savedIndent + 1, gLooped = False, gJumps = jumpsOf d })
      let usedNames = maybe Set.empty usedLocals (mdBody d)
      -- FIX-samename with RANGE-3: each copy of the body starts from the parameters' names, whatever the copy before it declared
      openFunction ([ t | Just (t, _) <- [mdToken d] ] ++ map fst (Map.findWithDefault [] (mdClone d) (iCaptured info) ++ mdParams d))
      forM_ (mdParams d) $ \(n, _) ->
        when (not (Set.member n usedNames)) (emit ("(void)" ++ localName n ++ ";"))
      forM_ plan $ \p ->
        do  let x = localName (fst (mdParams d !! Unroll.upCounter p))
                end = case Unroll.upEnd p of { StrideLit n -> "INT64_C(" ++ show n ++ ")"; StrideParam i -> localName (fst (mdParams d !! i)) }
            emit ("while (" ++ x ++ " + INT64_C(" ++ show (toInteger (Unroll.unrollBy - 1) * Unroll.upStep p) ++ ") < " ++ end ++ ") {  /* unrolled by " ++ show Unroll.unrollBy ++ " */")
            replicateM_ Unroll.unrollBy $
              do  jumps <- gets gJumps
                  emit "  do {"
                  indented (indented (genRet info (Unroll.upTurn p)))
                  emit "  } while (0);"
                  modify' (\g -> g { gJumps = jumps })
            emit "}"
      forM_ (mdBody d) (genRet info)
      body <- gets gOut
      looped <- gets gLooped
      modify' (\g -> g { gOut = saved, gIndent = savedIndent })
      if looped
        then
          do  emit "  for (;;) {"
              modify' (\g -> g { gOut = map ("  " ++) body ++ gOut g })
              emit "  }"
        else modify' (\g -> g { gOut = body ++ gOut g })


-- | `alone`: not inlined into `fmn_init` (Firmiana.Mono.InitSplit)
genValue :: Info -> Bool -> MDef -> CG ()
genValue info alone d =
  do  modify' (\g -> g { gWhere = valueName d, gSite = siteName d })
      restart
      emit (cloneComment d)
      emit ((if alone then coldOut else id) ("static " ++ classType (mdResult d) ++ " " ++ valueName d ++ "(void) {"))
      when allocSitesOn (emit "  FMN_ENTER();")
      modify' (\g -> g { gSelf = Nothing, gSelfParams = [], gLooped = False, gColdAlloc = alone })
      openFunction []
      indented (maybe (return ()) (genRet info) (mdBody d))
      modify' (\g -> g { gColdAlloc = False })
      emit "}"
      emit ""


-- statements that return the value of an expression; a self tail call becomes a jump to the loop start
genRet :: Info -> MExpr -> CG ()
genRet info e =
  case mNode e of
    MIf bs final -> genIfRet bs final
    MCase scrut bs -> genCase info IfChain.Exits (genRet info) scrut bs
    MDup vs b -> do { dupVars vs; genRet info b }
    MDrop vs b -> do { dropVars vs; genRet info b }
    MUnpack s c bs b -> do { unpackDrops s c bs; genRet info b }
    MSpec s fcs bs mt b -> do { b' <- specChain s fcs bs mt b; genRet info b' }
    MFreeTok t b -> do { freeToken t; genRet info b }
    MLetVal n v b ->
      do  v' <- genExpr info v
          x <- declare n
          emit (classType (mRep v) ++ " " ++ x ++ " = " ++ v' ++ ";")
          when (take 3 n == "_pv") (emit ("(void)" ++ x ++ ";"))
          genRet info b
    MSeq a b ->
      do  a' <- genExpr info a
          emit ("(void)(" ++ a' ++ ");")
          genRet info b
    MCall (MExpr _ (MGlobal c)) args ->
      do  self <- gets gSelf
          params <- gets gSelfParams
          if Just c == self && length args == length params
            then
              do  jumps <- gets gJumps
                  case takeJump args jumps of
                    Just left -> modify' (\g -> g { gJumps = left })
                    Nothing -> failWith "internal: a jump to the head of the loop from a position that Firmiana.Mono.Tail does not list: nothing is proved for it" >> return ()
                  let pcls = maybe [] (map snd . mdParams) (Map.lookup c (iClones info))
                  let targets = pcls ++ map mRep (drop (length pcls) args)
              -- evaluate all arguments, in order, into temporaries before assigning any parameter (a value that is an expression
              -- must be computed now: a later argument may drop what it uses)
                  temps <- forM (zip3 args targets params) $ \(a, pc, p) ->
                    do  v <- genExpr info a >>= adaptOwn (mRep a) pc
                        t <- fresh "tail"
                        emit (classType pc ++ " " ++ t ++ " = " ++ v ++ ";")
                        return (p, t)
                  forM_ temps (\(p, t) -> emit (localName p ++ " = " ++ t ++ ";"))
                  emit "continue;"
                  modify' (\g -> g { gLooped = True })
            else plain
    _ -> plain
  where
    plain =
      do  toOut <- gets gRetOut
          if toOut then genOut info e else
            do  v <- genTail info e
                emit ("return " ++ ClosureSlots.returned info (mRep e) v ++ ";")
    -- COMPAT-1: one depth for the whole chain (Firmiana.Mono.CGen.IfChain)
    genIfRet branches final =
      IfChain.chain IfChain.Exits [ do { c' <- genExpr info c; return (condText c', genRet info b) } | (c, b) <- branches ] (genRet info final)


-- the names of the local variables an expression reads
usedLocals :: MExpr -> Set.Set String
usedLocals e =
  Set.unions ((case mNode e of { MLocal n -> Set.singleton n; _ -> Set.empty }) : map usedLocals (children e))
