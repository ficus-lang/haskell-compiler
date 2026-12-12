{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.CGen.Functions
  ( genFunction
  , genValue
  )
  where


-- Ficus.Mono.CGen: the C functions of clones and values.


import Control.Monad (forM, forM_, when)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified Data.List as List
import Ficus.Mono.Ir
import Ficus.Mono.Layout

import Ficus.Mono.CGen.Base (G(..), CG, Info(..), emit, indented, fresh)
import Ficus.Mono.CGen.CText (functionName, valueName, localName, signature, cloneComment, condText, cString)
import Ficus.Mono.CGen.Values (allocSitesOn, adaptOwn, unpackDrops, specCode, freeToken, dupVars, dropVars, siteName)
import Ficus.Mono.CGen.Expr (genExpr, genCase)
import qualified Ficus.Mono.CGen.IfChain as IfChain
import qualified Ficus.Mono.CGen.RangeGuard as RangeGuard
import qualified Ficus.Mono.MtMode as MtMode
import Ficus.Mono.RangeGuardCheck (fastDef)



genFunction :: Info -> MDef -> CG ()
genFunction info d =
  case Map.lookup (mdClone d) (iGuards info) of
    Nothing -> genFunctionAs info (cloneComment d) (signature info d) [] d
    -- RANGE-3: the loop without the bounds tests that the claim proves, then the loop itself, which goes over to it when they hold
    Just u ->
      do  modify' (\g -> g { gFast = True })
          genFunctionAs info (RangeGuard.fastComment d) (RangeGuard.fastSignature info d) [] (fastDef (iClones info) d u)
          modify' (\g -> g { gFast = False })
          genFunctionAs info (cloneComment d) (signature info d) (RangeGuard.entryTest info d u) d


-- `first`: the statements before everything else
genFunctionAs :: Info -> String -> String -> [String] -> MDef -> CG ()
genFunctionAs info comment sig first d =
  do  modify' (\g -> g { gWhere = functionName d, gSite = siteName d })
      emit comment
      emit (sig ++ " {")
      when allocSitesOn (emit "  FIC_ENTER();")
      forM_ first (emit . ("  " ++))
      modify' (\g -> g { gSelf = Just (mdClone d), gSelfParams = map fst (mdParams d), gLooped = False })
      mtOn <- gets gMt
      -- HOIST-1 (Ficus.Mono.Hoist): the vectors of a loop tested once at entry. The default: a shared vector is copied here and the
      -- body's updates need no test. FICUS_HOIST_DISPATCH=1 (ucDispatch): when they are unique the loop goes on in its unique clone;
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
        Just (t, call) -> emit ("  if (" ++ t ++ ") return " ++ call ++ ";")
        Nothing ->
          when rcMode $
            forM_ entryPs $ \p ->
              do  site <- gets gSite
                  emit ("  " ++ p ++ " = fic_vector_own(" ++ p ++ ", \"" ++ fst (cString site) ++ "\");")
      -- the body is generated first to know whether a loop is needed
      saved <- gets gOut
      savedIndent <- gets gIndent
      modify' (\g -> g { gOut = [], gIndent = savedIndent + 1 })
      let usedNames = maybe Set.empty usedLocals (mdBody d)
      forM_ (mdParams d) $ \(n, _) ->
        when (not (Set.member n usedNames)) (emit ("(void)" ++ localName n ++ ";"))
      case mdBody d of
        Just b -> genRet info b
        Nothing -> return ()
      body <- gets gOut
      looped <- gets gLooped
      modify' (\g -> g { gOut = saved, gIndent = savedIndent, gSelf = Nothing, gUniq = Set.empty, gDispatch = Nothing })
      if looped
        then
          do  emit "  for (;;) {"
              modify' (\g -> g { gOut = map ("  " ++) body ++ gOut g })
              emit "  }"
        else modify' (\g -> g { gOut = body ++ gOut g })
      emit "}"
      emit ""


genValue :: Info -> MDef -> CG ()
genValue info d =
  do  modify' (\g -> g { gWhere = valueName d, gSite = siteName d })
      emit (cloneComment d)
      emit ("static " ++ classType (mdResult d) ++ " " ++ valueName d ++ "(void) {")
      when allocSitesOn (emit "  FIC_ENTER();")
      modify' (\g -> g { gSelf = Nothing, gSelfParams = [], gLooped = False })
      indented (maybe (return ()) (genRet info) (mdBody d))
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
    MSpec s fcs bs mt b -> do { specCode s fcs bs mt; genRet info b }
    MFreeTok t b -> do { freeToken t; genRet info b }
    MLetVal n v b ->
      do  v' <- genExpr info v
          emit (classType (mRep v) ++ " " ++ localName n ++ " = " ++ v' ++ ";")
          when (take 3 n == "_pv") (emit ("(void)" ++ localName n ++ ";"))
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
              do  let pcls = maybe [] (map snd . mdParams) (Map.lookup c (iClones info))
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
      do  v <- genExpr info e
          emit ("return " ++ v ++ ";")
    -- COMPAT-1: one depth for the whole chain (Ficus.Mono.CGen.IfChain)
    genIfRet branches final =
      IfChain.chain IfChain.Exits [ do { c' <- genExpr info c; return (condText c', genRet info b) } | (c, b) <- branches ] (genRet info final)


-- the names of the local variables an expression reads
usedLocals :: MExpr -> Set.Set String
usedLocals e =
  Set.unions ((case mNode e of { MLocal n -> Set.singleton n; _ -> Set.empty }) : map usedLocals (children e))
