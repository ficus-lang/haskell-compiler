{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.Closures
  ( maxArity
  , closureClones
  , closureClonesOf
  , closureSection
  , closureValue
  )
  where


-- Firmiana.Mono.CGen: closures (runtime/fmn_closure.h).


import Control.Monad (forM, forM_, when)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Firmiana.Mono.Effects (managerHome)
import Firmiana.Mono.Class
import Firmiana.Mono.Distinct (distinctOn)
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout

import Firmiana.Mono.CGen.Base (G(..), CG, Info(..), emit, settle, indented, local, failWith, fresh, isFunction)
import Firmiana.Mono.CGen.CText (functionName, cloneComment, abiClass, wordSel, wordMk)
import Firmiana.Mono.CGen.Values (sitePre, sitePost, adapt, adaptOwn, siteName)
import Firmiana.Mono.CGen.ClosureChain (chainLayouts, emitChain)
import Firmiana.Mono.CGen.KnownFn (closureArgs)
import qualified Firmiana.Mono.CGen.ClosureRet as ClosureRet
import qualified Firmiana.Mono.CGen.ClosureSlots as ClosureSlots
import qualified Firmiana.Mono.CGen.ClosureTail as ClosureTail



-- CLOSURES (runtime/fmn_closure.h)
--
-- A function clone used as a value (`MGlobal c` of a function, not at the head of a call) becomes a closure
-- { header, code, captured values } whose code is a static { entry, arity }. The entry function takes and
-- returns fmn_word (the uniform ABI): a struct is passed boxed, every other class in its own member of the union,
-- so the code of a closure does not depend on the key of the caller. A call whose callee is not a known clone is
-- `fmn_apN(f, mask, words)`, which checks the arity of f at run time (partial application, over-application).


maxArity :: Int
maxArity = 9


-- the function clones that are used as values, in order of first use
closureClones :: Info -> [MDef] -> [MDef]
closureClones info = closureClonesOf info (const Nothing)


-- H22-2: as closureClones, but a clone for which `named` gives the closures that its static data names is counted by those and not by its
-- body (a static value has no initialiser: the body is not compiled)
closureClonesOf :: Info -> (MDef -> Maybe [CloneId]) -> [MDef] -> [MDef]
closureClonesOf info named clones =
  distinctOn mdClone
    [ d | x <- clones, c <- maybe (maybe [] (closureRefs info) (mdBody x)) id (named x), Just d <- [Map.lookup c (iClones info)], isFunction d ]


closureRefs :: Info -> MExpr -> [CloneId]
closureRefs info e =
  case mNode e of
    -- a direct call needs no closure; a call with another number of arguments than the parameters (`.run h v`: the accessor
    -- function of one parameter applied to two arguments) goes through the closure of the function
    MCall (MExpr _ (MGlobal c)) args
      | Just d <- Map.lookup c (iClones info), isFunction d, length args == length (mdParams d) -> concatMap (closureRefs info) args
      | otherwise -> c : concatMap (closureRefs info) args
    -- E2: the manager table of the worker call needs the closures of the managers' functions
    MCall (MExpr _ (MKernel "elm/core:Platform.worker" _)) args ->
      [ c | MExpr _ (MCall (MExpr _ (MKernel k _)) margs) <- args, Just _ <- [managerHome k], MExpr _ (MGlobal c) <- margs ]
    -- RT-PERF1: a function that a kernel calls directly needs no closure
    MCall (MExpr _ (MKernel k _)) args -> concatMap (closureRefs info) (closureArgs info k args)
    MGlobal c -> [c]
    _ -> concatMap (closureRefs info) (children e)


cloName, codeName, stubName :: MDef -> String
cloName d = let CloneId n = mdClone d in "clo" ++ show n
codeName d = let CloneId n = mdClone d in "code" ++ show n
stubName d = let CloneId n = mdClone d in "entry" ++ show n


-- the captured variables as the fields of the closure object: (name, class of the variable, class of the field); a struct
-- is flattened into the object (Layout: references first, then scalars)
capLayout :: [(String, Class)] -> [(String, Class, Class)]
capLayout caps = [ (n, c, c) | (n, c) <- caps ]


capType :: [(String, Class, Class)] -> String
capType layout = "fmn_k_" ++ concatMap (\(_, _, fc) -> classTag fc) layout


capLayouts :: Info -> [MDef] -> [[(String, Class, Class)]]
capLayouts info ds =
  distinctOn capType [ l | d <- ds, let l = capLayout (Map.findWithDefault [] (mdClone d) (iCaptured info)), not (null l) ]


-- the stubs, code descriptors and static closures, after the prototypes of the clones they call
closureSection :: Info -> [MDef] -> CG ()
closureSection info ds =
  do  forM_ (distinctOn capType (capLayouts info ds ++ chainLayouts ds)) $ \l ->
        emit (objectDefWith "const fmn_code *code; " (capType l) [ fc | (_, _, fc) <- l ])
      forM_ ds $ \d ->
        do  modify' (\g -> g { gWhere = functionName d, gSite = siteName d })
            let caps = Map.findWithDefault [] (mdClone d) (iCaptured info)
            let layout = capLayout caps
            -- CLO-RET 2: the entries of a closure that returns slots are its worker's (CGen.ClosureSlots)
            slots <- ClosureSlots.entered info d
            let target = maybe d (\(w, _, _) -> w) slots
                cellBy = fmap (\(_, _, b) -> b) slots
            let ps = mdParams target
            when (null ps) $
              void' (failWith "a closure of 0 parameters")
            emit (cloneComment d)
            -- CLO-RET: with a typed entry, the body below is that entry's and `stubName` boxes its struct (ClosureRet.boxEntry)
            sigs <- gets gRets
            let sig = maybe (ClosureRet.sigOf (length ps) (mdResult d) sigs) (\(_, s, _) -> Just s) slots
                typed n = if sig == Nothing then n else n ++ "r"
                -- CLO-FIX1: a large struct goes to a place of the caller
                toOut = sig /= Nothing && ClosureTail.viaOut (mdResult target)
                (retType, outParam) = if sig == Nothing then ("fmn_word ", "") else ClosureTail.entryReturn (mdResult target)
                params = concat [ ", fmn_word a" ++ show i | (i, _) <- zip [0 :: Int ..] ps ]
            emit ("static " ++ retType ++ typed (stubName d) ++ "(fmn_ref self" ++ params ++ outParam ++ ") {")
            indented $
              do  emit "(void)self;"
                  capVals <-
                    if null layout then return []
                    else
                      do  emit (capType layout ++ " *s = (" ++ capType layout ++ " *)self;")
                          forM caps $ \(n, _) ->
                            case [ i | (i, (m, _, _)) <- zip [0 :: Int ..] layout, m == n ] of
                              i : _ -> return (fieldRead classType [ fc | (_, _, fc) <- layout ] i "s")
                              [] -> failWith "internal: a captured variable is not in the closure layout"
                  -- the entry takes every argument owned: an argument the function only borrows is dropped after the call (S3, f_entry)
                  let owns = zip3 [0 :: Int ..] ps (paramOwns target)
                  vals <- forM owns (\(i, (_, pc), o) ->
                            let w = "a" ++ show i ++ wordSel pc
                            in if o == Borrowed then adapt (abiClass pc) pc w else adaptOwn (abiClass pc) pc w)
                  let drops = [ "fmn_drop(a" ++ show i ++ ".p);" | (i, (_, pc), o) <- owns, o == Borrowed, abiClass pc == CRef ]
                  let call = functionName target ++ "(" ++ List.intercalate ", " (capVals ++ vals) ++ ")"
                  if toOut then ClosureTail.entryBody target (capVals ++ vals) drops else do
                   res <-
                    if null drops then return call
                    else do { rv <- fresh "rv"; emit (classType (mdResult target) ++ " " ++ rv ++ " = " ++ call ++ ";"); mapM_ emit drops; return rv }
                   if sig == Nothing
                    then
                      do  r <- adaptOwn (mdResult d) (abiClass (mdResult d)) res
                          emit ("return " ++ wordMk (mdResult d) r ++ ";")
                    else emit ("return " ++ ClosureSlots.returned info (mdResult target) res ++ ";")
            emit "}"
            when (sig /= Nothing) $
              ClosureRet.boxEntry cellBy (stubName d) (typed (stubName d)) (length ps) (mdResult target)
            rcMode <- gets gRc
            -- S7 part 3 (Firmiana.Mono.Twin): the entry of a call that consumes a closure object nobody else holds: the captured values are
            -- taken out of the object (their counts pass to the twin, which owns them), the object is freed (its shell only), the twin runs
            ownEntry <-
              case mdTwin target >>= \t -> Map.lookup t (iClones info) of
                Just twin | rcMode, not (null layout), length ps <= maxArity ->
                  do  emit ("static " ++ retType ++ typed (stubName d ++ "_own") ++ "(fmn_ref self" ++ params ++ outParam ++ ") {")
                      indented $
                        do  emit (capType layout ++ " *s = (" ++ capType layout ++ " *)self;")
                            capVals <- forM caps $ \(n, cc) ->
                              case [ i | (i, (m, _, _)) <- zip [0 :: Int ..] layout, m == n ] of
                                i : _ -> do { t <- fresh "cv"; emit (classType cc ++ " " ++ t ++ " = " ++ fieldRead classType [ fc | (_, _, fc) <- layout ] i "s" ++ ";"); return t }
                                [] -> failWith "internal: a captured variable is not in the closure layout"
                            emit "FMN_STAT(fmn_n_clo_steal++);"
                            emit "fmn_free_obj(self);"
                            let owns = zip3 [0 :: Int ..] (mdParams twin) (paramOwns twin)
                            vals <- forM owns (\(i, (_, pc), o) ->
                                      let w = "a" ++ show i ++ wordSel pc
                                      in if o == Borrowed then adapt (abiClass pc) pc w else adaptOwn (abiClass pc) pc w)
                            let drops = [ "fmn_drop(a" ++ show i ++ ".p);" | (i, (_, pc), o) <- owns, o == Borrowed, abiClass pc == CRef ]
                            let call = functionName twin ++ "(" ++ List.intercalate ", " (capVals ++ vals) ++ ")"
                            if toOut then ClosureTail.entryBody twin (capVals ++ vals) drops else do
                             res <-
                              if null drops then return call
                              else do { rv <- fresh "rv"; emit (classType (mdResult twin) ++ " " ++ rv ++ " = " ++ call ++ ";"); mapM_ emit drops; return rv }
                             if sig == Nothing
                              then
                                do  r <- adaptOwn (mdResult twin) (abiClass (mdResult twin)) res
                                    emit ("return " ++ wordMk (mdResult twin) r ++ ";")
                              else emit ("return " ++ ClosureSlots.returned info (mdResult twin) res ++ ";")
                      emit "}"
                      when (sig /= Nothing) $
                        ClosureRet.boxEntry cellBy (stubName d ++ "_own") (typed (stubName d ++ "_own")) (length ps) (mdResult twin)
                      return (stubName d ++ "_own")
                _ -> return "0"
            -- CLOSURE-N: a closure of more than 9 parameters has code of arity 9 that returns the closure of the rest (ClosureChain)
            (entry, arity) <-
              if length ps <= maxArity then return (stubName d, length ps)
              else do { e <- emitChain capType d (stubName d) (stubName d); return (e, maxArity) }
            let ownWord = if ownEntry == "0" then "0" else "(void (*)(void))" ++ ownEntry
                typedEntries = fmap (\s -> (s, typed (stubName d), if ownEntry == "0" then "0" else typed ownEntry)) sig
            emit (ClosureRet.descriptor rcMode (codeName d) entry arity ownWord typedEntries)
            when (null layout) $
              emit ("static fmn_clo " ++ cloName d ++ " = { { FMN_IMMORTAL, FMN_TAG_CLOSURE, 0, 0 }, &" ++ codeName d ++ " };")
            emit ""
            settle
  where void' act = act >> return ()


-- a closure value of a function clone: the static object, or a new object holding the captured values
closureValue :: Info -> MDef -> CG String
closureValue info d =
  let layout = capLayout (Map.findWithDefault [] (mdClone d) (iCaptured info))
  in
  if null layout
    then return ("(&" ++ cloName d ++ ".h)")
    else
      do  o <- fresh "k"
          let t = capType layout
          let fcs = [ fc | (_, _, fc) <- layout ]
          ms <- sitePre ("closure " ++ mdName d)
          emit (t ++ " *" ++ o ++ " = (" ++ t ++ " *)fmn_alloc(sizeof(" ++ t ++ "), FMN_TAG_CLOSURE, " ++ show (nptrOf fcs) ++ ");")
          sitePost ms o
          emit (o ++ "->code = &" ++ codeName d ++ ";")
          forM_ (zip [0 :: Int ..] layout) $ \(i, (n, _, _)) ->
            local n >>= \x -> mapM_ emit (fieldStores fcs i o x)
          return ("(&" ++ o ++ "->h)")
