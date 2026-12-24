{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.CGen.Closures
  ( maxArity
  , closureClones
  , closureClonesOf
  , closureSection
  , closureValue
  )
  where


-- Ficus.Mono.CGen: closures (runtime/fic_closure.h).


import Control.Monad (forM, forM_, when)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Ficus.Mono.Effects (managerHome)
import Ficus.Mono.Class
import Ficus.Mono.Ir
import Ficus.Mono.Layout

import Ficus.Mono.CGen.Base (G(..), CG, Info(..), emit, indented, local, failWith, fresh, isFunction)
import Ficus.Mono.CGen.CText (functionName, cloneComment, abiClass, wordSel, wordMk)
import Ficus.Mono.CGen.Values (sitePre, sitePost, adapt, adaptOwn, siteName)
import Ficus.Mono.CGen.ClosureChain (chainLayouts, emitChain)
import Ficus.Mono.CGen.KnownFn (closureArgs)
import qualified Ficus.Mono.CGen.ClosureRet as ClosureRet
import qualified Ficus.Mono.CGen.ClosureSlots as ClosureSlots



-- CLOSURES (runtime/fic_closure.h)
--
-- A function clone used as a value (`MGlobal c` of a function, not at the head of a call) becomes a closure
-- { header, code, captured values } whose code is a static { entry, arity }. The entry function takes and
-- returns fic_word (the uniform ABI): a struct is passed boxed, every other class in its own member of the union,
-- so the code of a closure does not depend on the key of the caller. A call whose callee is not a known clone is
-- `fic_apN(f, mask, words)`, which checks the arity of f at run time (partial application, over-application).


maxArity :: Int
maxArity = 9


-- the function clones that are used as values, in order of first use
closureClones :: Info -> [MDef] -> [MDef]
closureClones info = closureClonesOf info (const Nothing)


-- H22-2: as closureClones, but a clone for which `named` gives the closures that its static data names is counted by those and not by its
-- body (a static value has no initialiser: the body is not compiled)
closureClonesOf :: Info -> (MDef -> Maybe [CloneId]) -> [MDef] -> [MDef]
closureClonesOf info named clones =
  List.nubBy (\a b -> mdClone a == mdClone b)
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
capType layout = "fic_k_" ++ concatMap (\(_, _, fc) -> classTag fc) layout


capLayouts :: Info -> [MDef] -> [[(String, Class, Class)]]
capLayouts info ds =
  List.nubBy (\a b -> capType a == capType b) [ l | d <- ds, let l = capLayout (Map.findWithDefault [] (mdClone d) (iCaptured info)), not (null l) ]


-- the stubs, code descriptors and static closures, after the prototypes of the clones they call
closureSection :: Info -> [MDef] -> CG ()
closureSection info ds =
  do  forM_ (List.nubBy (\a b -> capType a == capType b) (capLayouts info ds ++ chainLayouts ds)) $ \l ->
        emit (objectDefWith "const fic_code *code; " (capType l) [ fc | (_, _, fc) <- l ])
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
                retType = if sig == Nothing then "fic_word " else classType (mdResult target) ++ " "
                params = concat [ ", fic_word a" ++ show i | (i, _) <- zip [0 :: Int ..] ps ]
            emit ("static " ++ retType ++ typed (stubName d) ++ "(fic_ref self" ++ params ++ ") {")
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
                  let drops = [ "fic_drop(a" ++ show i ++ ".p);" | (i, (_, pc), o) <- owns, o == Borrowed, abiClass pc == CRef ]
                  let call = functionName target ++ "(" ++ List.intercalate ", " (capVals ++ vals) ++ ")"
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
            -- S7 part 3 (Ficus.Mono.Twin): the entry of a call that consumes a closure object nobody else holds: the captured values are
            -- taken out of the object (their counts pass to the twin, which owns them), the object is freed (its shell only), the twin runs
            ownEntry <-
              case mdTwin target >>= \t -> Map.lookup t (iClones info) of
                Just twin | rcMode, not (null layout), length ps <= maxArity ->
                  do  emit ("static " ++ retType ++ typed (stubName d ++ "_own") ++ "(fic_ref self" ++ params ++ ") {")
                      indented $
                        do  emit (capType layout ++ " *s = (" ++ capType layout ++ " *)self;")
                            capVals <- forM caps $ \(n, cc) ->
                              case [ i | (i, (m, _, _)) <- zip [0 :: Int ..] layout, m == n ] of
                                i : _ -> do { t <- fresh "cv"; emit (classType cc ++ " " ++ t ++ " = " ++ fieldRead classType [ fc | (_, _, fc) <- layout ] i "s" ++ ";"); return t }
                                [] -> failWith "internal: a captured variable is not in the closure layout"
                            emit "FIC_STAT(fic_n_clo_steal++);"
                            emit "fic_free_obj(self);"
                            let owns = zip3 [0 :: Int ..] (mdParams twin) (paramOwns twin)
                            vals <- forM owns (\(i, (_, pc), o) ->
                                      let w = "a" ++ show i ++ wordSel pc
                                      in if o == Borrowed then adapt (abiClass pc) pc w else adaptOwn (abiClass pc) pc w)
                            let drops = [ "fic_drop(a" ++ show i ++ ".p);" | (i, (_, pc), o) <- owns, o == Borrowed, abiClass pc == CRef ]
                            let call = functionName twin ++ "(" ++ List.intercalate ", " (capVals ++ vals) ++ ")"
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
              emit ("static fic_clo " ++ cloName d ++ " = { { FIC_IMMORTAL, FIC_TAG_CLOSURE, 0, 0 }, &" ++ codeName d ++ " };")
            emit ""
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
          emit (t ++ " *" ++ o ++ " = (" ++ t ++ " *)fic_alloc(sizeof(" ++ t ++ "), FIC_TAG_CLOSURE, " ++ show (nptrOf fcs) ++ ");")
          sitePost ms o
          emit (o ++ "->code = &" ++ codeName d ++ ";")
          forM_ (zip [0 :: Int ..] layout) $ \(i, (n, _, _)) ->
            local n >>= \x -> mapM_ emit (fieldStores fcs i o x)
          return ("(&" ++ o ++ "->h)")
