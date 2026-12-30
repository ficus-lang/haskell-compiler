{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.Expr
  ( genExpr
  , genTail
  , genOut
  , genCase
  )
  where


-- Firmiana.Mono.CGen: expressions, statements, case, calls and kernel calls (one mutually recursive group).


import Control.Monad (foldM, forM, forM_, unless, when)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified AST.Extern as Extern
import qualified Firmiana.Mono.Extern as MonoExtern
import qualified Firmiana.Mono.ExternAsync as ExternAsync
import qualified Firmiana.Mono.ExternTask as ExternTask
import qualified Firmiana.Mono.Cell as Cell
import qualified Firmiana.Mono.FfiMap as FfiMap
import qualified Firmiana.Mono.VecStore as VecStore
import qualified Firmiana.Mono.VecView as VecView
import qualified Firmiana.Mono.Utf8 as Utf8
import Firmiana.Mono.CGen.LazyShape (lazyShape)
import qualified Firmiana.Mono.CGen.ColdStore as ColdStore
import qualified Firmiana.Mono.CGen.RecCopy as RecCopy
import Firmiana.Mono.Effects (Direction(..), leafHome, portOf)
import Firmiana.Mono.ManagerTable (pairIndex, mgrIndex)
import Firmiana.Mono.WasmHost (isHostKernel)
import Firmiana.Mono.WebHttp (httpSendKernelId)
import Firmiana.Mono.WebFile (fileCallName)
import Firmiana.Mono.Class
import qualified Firmiana.Mono.VDom as VDom
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout
import qualified Firmiana.Mono.Sized as Sized
import qualified Firmiana.Mono.Derived as Derived
import qualified Firmiana.Mono.CaseSwitch as CaseSwitch

import Firmiana.Mono.CGen.Base (G(..), CG, Info(..), emit, indented, scoped, declare, local, failWith, fresh, isFunction, HKey(..), helper, needObj, needClass, clsOf, ctorsOf)
import Firmiana.Mono.CGen.CText (constText, functionName, globalName, unusedOk, boxedClass, abiClass, wordSel, wordMk, literal, cString, Num'(..), numberOf, isNumLit, condText)
import Firmiana.Mono.CGen.JsonEq (jdEqable)
import Firmiana.Mono.CGen.Values (setWhat, structFields, adapt, adaptOwn, unpackDrops, freeToken, dupVars, dropVars, dupVars', variable, allocObj, allocObjCold, nullary, nullaryOwned, allocObjAt)
import Firmiana.Mono.CGen.VectorHelpers (vecTag, UpdateCheck(..), updateCheck, checkedUpdate, vecElem, vecStore, vecHasRefs, vecDesc, sortMode, kernelValue)
import Firmiana.Mono.CGen.Compare (eqExpr, cmpExpr, hashExpr)
import Firmiana.Mono.CGen.Pattern (compilePat)
import qualified Firmiana.Mono.CGen.PatLoad as PatLoad
import Firmiana.Mono.CGen.KeepCell (reuseKept)
import Firmiana.Mono.CGen.SpecTree (specChain)
import Firmiana.Mono.CGen.Closures (closureValue)
import Firmiana.Mono.CGen.KnownFn (knownMap)
import Firmiana.Mono.CGen.ClosureChain (chainedApply)
import qualified Firmiana.Mono.CGen.ClosureRet as ClosureRet
import qualified Firmiana.Mono.CGen.ClosureSlots as ClosureSlots
import qualified Firmiana.Mono.CGen.ClosureTail as ClosureTail
import Firmiana.Mono.CGen.Ports (portEncode, justOf)
import qualified Firmiana.Mono.CGen.IfChain as IfChain
import qualified Firmiana.Mono.CGen.VecOps as VecOps
import Firmiana.Mono.CGen.Helpers (showStmt)
import qualified Firmiana.Mono.MtMode as MtMode



-- EXPRESSIONS


atom :: MExpr -> Bool
atom e =
  case mNode e of
    MLit _ -> True
    MLocal _ -> True
    MKernel _ _ -> True
    _ -> False


-- a full call of a clone; `first`: the token
directCall :: Info -> Class -> MDef -> [String] -> [MExpr] -> CG String
directCall info cls d first args =
  do  given <- directArgs info d first args
      adaptOwn (mdResult d) cls (functionName d ++ "(" ++ List.intercalate ", " given ++ ")")


directArgs :: Info -> MDef -> [String] -> [MExpr] -> CG [String]
directArgs info d first args =
  do  vals <- atomsTo info (zip args (map snd (mdParams d)))
      caps <- mapM (local . fst) (Map.findWithDefault [] (mdClone d) (iCaptured info))
      return (first ++ caps ++ vals)


-- a C expression for the value; statements it needs are emitted first
genExpr :: Info -> MExpr -> CG String
genExpr info e =
  case mNode e of
    MLit l -> literal (mRep e) l
    MLocal n -> local n
    MDup vs b -> do { dupVars vs; genExpr info b }
    MDrop vs b -> do { dropVars vs; genExpr info b }
    MUnpack s c bs b -> do { unpackDrops s c bs; genExpr info b }
    MSpec s fcs bs mt b -> scoped (do { b' <- specChain s fcs bs mt b; genExpr info b' })       -- REUSE-2 2a: with the specializations of its inner cells
    MFreeTok t b -> do { freeToken t; genExpr info b }
    MReuse t kept x ->
      case mNode x of
        MCall (MExpr _ (MCtor nm tag (Key parts))) args ->
          do  let cs = [ c | ByClass c <- parts ]
              vals <- atomsTo info (zip args cs)
              setWhat ("ctor " ++ nm ++ " (reuse)")
              token <- local t
              if null kept then allocObjAt (Just token) cs (show tag ++ "u") vals else reuseKept token kept cs (show tag ++ "u") vals
        MCall (MExpr _ (MKernel "elm/core:List.cons" (Key [ByClass c]))) [h, tl] ->
          do  vals <- atomsTo info [(h, c), (tl, CRef)]
              setWhat "list cell (reuse)"
              token <- local t
              if null kept then allocObjAt (Just token) [c, CRef] "1u" vals else reuseKept token kept [c, CRef] "1u" vals
        -- REUSE-2 2f (Firmiana.Mono.Rc.TokenCall): a call of a copy with a token parameter
        MCall (MExpr _ (MGlobal c)) args | Just d <- Map.lookup c (iClones info), Just _ <- mdToken d, length args == length (mdParams d) ->
          do  token <- local t
              directCall info (mRep x) d [token] args
        _ -> failWith "internal: a reuse of something that is not a constructor application"
    MOwn b ->
      do  -- R2b 5: `adapt` would put a struct (a global value, a field) into a new box here, and the count added below would go on that
          -- fresh box (count 2, its components never counted: a leak per use). The Rc pass is not known to make this; fail loudly.
          let boxedRead = case mNode b of
                MGlobal c | Just d <- Map.lookup c (iClones info), not (isFunction d) -> isStruct (mdResult d) && mRep b == CRef
                MAccess r _ i | CStruct fs <- mRep r, i < length fs -> isStruct (fs !! i) && mRep b == CRef
                _ -> False
              isStruct k = case k of { CStruct _ -> True; _ -> False }
          when boxedRead (failWith "internal: an Own of a struct that is boxed where it is read (R2b 5: the box, not the struct, would get the count)" >> return ())
          v <- genExpr info b
          t <- variable (mRep b) v
          dupVars' (mRep b) t
          return t
    MGlobal c ->
      case Map.lookup c (iClones info) of
        Just d | not (isFunction d) -> adapt (mdResult d) (mRep e) (maybe (globalName d) id (constText info d))
        Just d -> closureValue info d
        Nothing -> failWith "internal: a reference to an unknown clone"
    MKernel name key -> kernelValue info name key
    MCall (MExpr _ (MKernel name key)) args -> kernelCall info (mRep e) name key args
    -- CLO-RET 2: the slots of what a call of a function value returns (CGen.ClosureSlots)
    MCall (MExpr _ (MGlobal c)) [x] | Just (d, ty) <- ClosureSlots.unflat info c -> ClosureSlots.slotsOf info (genExpr info) (slotsCall info d) (slotsCall info d) d ty x
    MCall (MExpr _ (MGlobal c)) args | Just d <- Map.lookup c (iClones info), isFunction d, length args == length (mdParams d) ->
      directCall info (mRep e) d [] args
    MCall (MExpr _ (MCtor nm tag (Key parts))) args ->
      do  let cs = [ c | ByClass c <- parts ]
          vals <- atomsTo info (zip args cs)
          setWhat ("ctor " ++ nm)
          allocObj cs tag vals
    MCall h args -> unknownCall info e h args
    MCtor _ tag (Key []) ->
      if mRep e == CEnum then return (show tag) else nullary tag
    MList xs ->
      do  let cs = boxedClass . mRep
          vals <- atomsTo info [ (x, cs x) | x <- xs ]
          nil <- nullaryOwned 0
          -- R2c-small 6: a long literal builds its cells through a call that is not inlined (compile time of the C compiler)
          let alloc = if length xs > longListCells then allocObjCold else allocObj
          foldM (\acc (x, v) -> setWhat "list literal cell" >> alloc [cs x, CRef] 1 [v, acc]) nil (reverse (zip xs vals))
    MCase scrut bs ->
      do  t <- fresh "t"
          emit (classType (mRep e) ++ " " ++ t ++ ";")
          genCase info IfChain.Joins (\b -> genExpr info b >>= \v -> emit (t ++ " = " ++ v ++ ";")) scrut bs
          return t
    MAccess r _ i ->
      case mRep r of
        CStruct fs ->
          do  r' <- genExpr info r
              adapt (fs !! i) (mRep e) ("(" ++ r' ++ ").f" ++ show i)
        _ -> failWith "internal: a field access on a value that is not a struct"
    -- VEC-OPS: the range test of `get` and `update` as one unsigned comparison
    MIf _ _ | Just (i, len) <- VecOps.unsignedTest e ->
      do  i' <- genExpr info i
          len' <- genExpr info len
          t <- fresh "t"
          emit (classType (mRep e) ++ " " ++ t ++ " = ((uint64_t)(" ++ i' ++ ") < (uint64_t)(" ++ len' ++ "));")
          return t
    MIf bs final ->
      do  t <- fresh "t"
          emit (classType (mRep e) ++ " " ++ t ++ ";")
          ifChain t bs final
          return t
    MLetVal n v b ->
      do  v' <- genExpr info v
          scoped $
            do  x <- declare n
                emit (classType (mRep v) ++ " " ++ x ++ " = " ++ v' ++ ";")
                when (take 3 n == "_pv") (emit ("(void)" ++ x ++ ";"))      -- a hoisted polymorphic value may be unused
                genExpr info b
    MSeq a b ->
      do  a' <- genExpr info a
          emit ("(void)(" ++ a' ++ ");")
          genExpr info b
    MTuple xs ->
      do  vals <- atomsTo info (zip xs (structFields (mRep e) xs))
          return ("(" ++ classType (mRep e) ++ "){ " ++ (if null vals then "0" else List.intercalate ", " vals) ++ " }")
    MRecord fs ->
      do  vals <- atomsTo info (zip (map snd fs) (structFields (mRep e) (map snd fs)))
          return ("(" ++ classType (mRep e) ++ "){ " ++ (if null vals then "0" else List.intercalate ", " vals) ++ " }")
    _ -> failWith "this expression form is not supported by the C generator yet"
  where
    -- COMPAT-1: one depth for the whole chain (Firmiana.Mono.CGen.IfChain)
    ifChain t branches final =
      IfChain.chain IfChain.Joins [ do { c' <- genExpr info c; return (condText c', assign t b) } | (c, b) <- branches ] (assign t final)
    assign t x = genExpr info x >>= \v -> emit (t ++ " = " ++ v ++ ";")


-- | a list literal of more elements than this has its cells allocated by `fmn_alloc_cold`
longListCells :: Int
longListCells = 128


-- a call of a value that is not a known clone: the function is evaluated first, then the arguments in order
unknownCall :: Info -> MExpr -> MExpr -> [MExpr] -> CG String
unknownCall info e h args = closureCall ClosureRet.testedCall False info (mRep e) Nothing h args


-- | an expression whose value the function returns at once: as genExpr, but a call of a function value returns inside its test (CLO-FIX1,
-- CGen.ClosureTail)
genTail :: Info -> MExpr -> CG String
genTail info e =
  case mNode e of
    MCall (MExpr _ (MKernel "firmiana:applyOwn" _)) (f : args) -> closureCall tailTested True info (mRep e) Nothing f args
    MCall (MExpr _ (MKernel _ _)) _ -> genExpr info e
    MCall (MExpr _ (MCtor _ _ _)) _ -> genExpr info e
    MCall (MExpr _ (MGlobal c)) [x] | Just (d, ty) <- ClosureSlots.unflat info c ->
      ClosureSlots.slotsOf info (genExpr info) (slotsCall info d) (slotsCallWith tailTested info d) d ty x
    MCall (MExpr _ (MGlobal c)) args | Just d <- Map.lookup c (iClones info), isFunction d, length args == length (mdParams d) -> genExpr info e
    MCall h args -> closureCall tailTested False info (mRep e) Nothing h args
    _ -> genExpr info e


-- the tested call whose result is the slots that `unflat`, the clone `d`, takes out of a cell
slotsCall :: Info -> MDef -> Bool -> Int -> MExpr -> [MExpr] -> CG String
slotsCall = slotsCallWith ClosureRet.testedCall


slotsCallWith :: Tested -> Info -> MDef -> Bool -> Int -> MExpr -> [MExpr] -> CG String
slotsCallWith tested info d own sig f = closureCall tested own info (mdResult d) (Just (sig, functionName d)) f


-- | the end of a function that writes its result to the caller's place (CGen.ClosureTail)
genOut :: Info -> MExpr -> CG ()
genOut info e =
  do  outs <- gets gOuts
      case mNode e of
        MCall (MExpr _ (MGlobal c)) args | Set.member c outs, Just d <- Map.lookup c (iClones info), length args == length (mdParams d), mdToken d == Nothing, mdResult d == mRep e ->
          do  given <- directArgs info d [] args
              emit (ClosureTail.outCall d given "fmn_out")
        _ -> genTail info e >>= ClosureTail.storeOut (mRep e)
      emit "return;"


tailTested :: Tested
tailTested = ClosureTail.testedReturn ClosureRet.testedCall


-- ClosureRet.testedCall or tailTested
type Tested = Bool -> Class -> Int -> String -> [String] -> CG String -> CG String


-- `own`: the call consumes the function value (S6, `fmn_ap<n>_own`: a unique partial application gives up its arguments)
-- `slots` (CLO-RET 2): the result is wanted as slots: the rsig for them, and `unflat`, for a closure that returns a cell
closureCall :: Tested -> Bool -> Info -> Class -> Maybe (Int, String) -> MExpr -> [MExpr] -> CG String
closureCall tested own info cls slots h args =
  if null args
    then failWith "a call of a function value with 0 arguments"
    else
      do  hv <- genExpr info h
          hr <- if atom h then return hv else
                  do  t <- fresh "h"
                      emit ("fmn_ref " ++ t ++ " = " ++ hv ++ ";")
                      return t
          vals <- atomsTo info [ (a, abiClass (mRep a)) | a <- args ]
          -- CLO-RET: does the closure have a typed entry for this number of arguments and this struct?
          sig <- maybe (gets (ClosureRet.sigOf (length args) cls . gRets)) (return . Just . fst) slots
          fn <- if sig == Nothing then return hr else variable CRef hr     -- the tested call reads it several times
          -- CLOSURE-N: more than 9 arguments are applied in chunks of 9 (ClosureChain)
          let call = chainedApply own fn [ (abiClass (mRep a) == CRef, wordMk (mRep a) v) | (a, v) <- zip args vals ]
              boxed = case slots of
                Just (_, unflat) -> return (unflat ++ "(" ++ call ++ wordSel CRef ++ ")")
                Nothing -> adaptOwn (abiClass cls) cls (call ++ wordSel cls)
          case sig of
            Just n -> tested own cls n fn [ wordMk (mRep a) v | (a, v) <- zip args vals ] boxed
            Nothing -> boxed


-- arguments in order, each converted to the class the receiver holds it in (`adapt`);
-- anything that is not an atom goes to a temporary first
atomsTo :: Info -> [(MExpr, Class)] -> CG [String]
atomsTo info args =
  forM args $ \(a, target) ->
    do  v <- genExpr info a
        v' <- adaptOwn (mRep a) target v
        if atom a && mRep a == target
          then return v'
          else
            do  t <- fresh "a"
                emit (classType target ++ " " ++ t ++ " = " ++ v' ++ ";")
                return t


atoms :: Info -> [MExpr] -> CG [String]
atoms info args = atomsTo info [ (a, mRep a) | a <- args ]


-- a case: the scrutinee goes to a temporary, the branches are tried in order, each pattern gives
-- a condition and the variables it binds
genCase :: Info -> IfChain.Ends -> (MExpr -> CG ()) -> MExpr -> [(MPat, MExpr)] -> CG ()
genCase info ends finish scrut branches =
  do  v <- genExpr info scrut
      s <- fresh "s"
      emit (classType (mRep scrut) ++ " " ++ s ++ " = " ++ v ++ ";")
      emit ("(void)" ++ s ++ ";")
      case CaseSwitch.plan (mRep scrut) (map fst branches) of
        Just p -> modify' (\g -> g { gSwitch = True }) >> CaseSwitch.emitSwitch emit indented indented (mRep scrut) s p (arm s)
        Nothing -> go s branches
  where
    -- CASE-sw: the conditions and the bindings and body of branch i; `dropTop` leaves out its top-level tag test
    arm s dropTop i =
      do  let (pat, body) = branches !! i
          (conds, binds) <- compilePat s (mRep scrut) pat
          return ( if dropTop then drop 1 conds else conds
                 , do  let used = PatLoad.usedNames (iCaptured info) body       -- REUSE-2 2d: a volatile load only for a variable the branch uses
                           armLoad = PatLoad.armLoad [ n | (n, _, _) <- binds ] body       -- 2c: and only in a branch that builds a cell from them
                       forM_ binds $ \(n, c, path) ->
                         unless (PatLoad.skipLoad used n path) $
                         do  x <- declare n
                             emit (classType c ++ " " ++ x ++ " = " ++ armLoad path ++ ";")
                             emit ("(void)" ++ x ++ ";")
                       finish body )
    -- COMPAT-1: one depth for the whole chain (Firmiana.Mono.CGen.IfChain)
    go _ [] = emit "FMN_UNREACHABLE();"
    go s branches' = IfChain.chain ends (map (branch s) branches') (emit "FMN_UNREACHABLE();")
    branch s (pat, body) =
      do  (conds, binds) <- compilePat s (mRep scrut) pat
          return ( if null conds then "1" else List.intercalate " && " conds
                 , do  let used = PatLoad.usedNames (iCaptured info) body       -- REUSE-2 2d: a volatile load only for a variable the branch uses
                           armLoad = PatLoad.armLoad [ n | (n, _, _) <- binds ] body       -- 2c: and only in a branch that builds a cell from them
                       forM_ binds $ \(n, c, path) ->
                         unless (PatLoad.skipLoad used n path) $
                         do  x <- declare n
                             emit (classType c ++ " " ++ x ++ " = " ++ armLoad path ++ ";")
                             emit ("(void)" ++ x ++ ";")
                       finish body )


-- the primitives of Elm.Kernel.JsArray (runtime/fmn_jsarray.h): the elements are words of the key's class (a struct is boxed
-- there: `atomsTo` converts the arguments, `adapt` the results)
jsArrayCall :: Info -> Class -> String -> Key -> [MExpr] -> CG String
jsArrayCall info cls op key args =
  case (op, key, args) of
    ("singleton", Key [ByClass c], [x]) ->
      do  avs <- atomsTo info [(x, c)]
          let x' = avs !! 0
          return ("fmn_ja_singleton(" ++ vecTag c ++ ", " ++ wordMk c x' ++ ")")
    ("length", _, [a]) -> do { avs <- atomsTo info [(a, CRef)]; return ("fmn_ja_length(" ++ (avs !! 0) ++ ")") }
    ("initialize", Key [ByClass c], [n, off, f]) ->
      do  vs <- atomsTo info [(n, CI64), (off, CI64), (f, CRef)]
          return ("fmn_ja_initialize(" ++ vecTag c ++ ", " ++ List.intercalate ", " vs ++ ")")
    ("initializeFromList", Key [ByClass c], [mx, ls]) ->
      do  avs <- atomsTo info [(mx, CI64), (ls, CRef)]
          let mx' = avs !! 0
              ls' = avs !! 1
          h <- helper (HFromList c)
          needObj [c, CRef]
          needClass info cls
          rest <- fresh "rest"
          arr <- fresh "arr"
          emit ("fmn_ref " ++ rest ++ ";")
          emit ("fmn_ref " ++ arr ++ " = " ++ h ++ "(" ++ mx' ++ ", " ++ ls' ++ ", &" ++ rest ++ ");")
          rcMode <- gets gRc
          when rcMode (emit ("fmn_dup(" ++ rest ++ ");"))               -- the rest of the list is a borrowed tail of `ls`
          return ("(" ++ classType cls ++ "){ " ++ arr ++ ", " ++ rest ++ " }")
    ("unsafeGet", Key [ByClass c], [i, a]) ->
      do  vs <- atomsTo info [(i, CI64), (a, CRef)]
          adapt c cls ("fmn_ja_get(" ++ List.intercalate ", " vs ++ ")" ++ wordSel c)
    ("unsafeTake", Key [ByClass c], [i, a]) ->          -- S6 (only made by the Rc pass, for a plain reference element): the result is owned
      do  vs <- atomsTo info [(i, CI64), (a, CRef)]
          adaptOwn c cls ("fmn_ja_take(" ++ List.intercalate ", " vs ++ ")" ++ wordSel c)
    ("unsafeSet", Key [ByClass c], [i, x, a]) ->
      do  avs <- atomsTo info [(i, CI64), (x, c), (a, CRef)]
          let i' = avs !! 0
              x' = avs !! 1
              a' = avs !! 2
          rcMode <- gets gRc
          if rcMode
            then checkedUpdate CheckCount c i' (wordMk c x') a'      -- an Array update always tests the count (HOIST-1 is Vector only)
            else return ("fmn_ja_set(" ++ i' ++ ", " ++ wordMk c x' ++ ", " ++ a' ++ ")")       -- no counts: every update copies
    ("push", Key [ByClass c], [x, a]) ->
      do  avs <- atomsTo info [(x, c), (a, CRef)]
          let x' = avs !! 0
              a' = avs !! 1
          return ("fmn_ja_push(" ++ wordMk c x' ++ ", " ++ a' ++ ")")
    (fold, Key [ByClass ca, ByClass cb], [f, acc, a]) | fold `elem` ["foldl", "foldr"] ->
      do  avs <- atomsTo info [(f, CRef), (acc, cb), (a, CRef)]
          let f' = avs !! 0
              acc' = avs !! 1
              a' = avs !! 2
          adaptOwn cb cls ("fmn_ja_" ++ fold ++ "(" ++ f' ++ ", " ++ maskOf [ca, cb] ++ ", " ++ wordMk cb acc' ++ ", " ++ a' ++ ")" ++ wordSel cb)
    ("map", Key [ByClass ca, ByClass cb], [f, a]) ->
      do  avs <- atomsTo info [(f, CRef), (a, CRef)]
          let f' = avs !! 0
              a' = avs !! 1
          return ("fmn_ja_map(" ++ vecTag cb ++ ", " ++ f' ++ ", " ++ maskOf [ca] ++ ", " ++ a' ++ ")")
    ("indexedMap", Key [ByClass ca, ByClass cb], [f, off, a]) ->
      do  avs <- atomsTo info [(f, CRef), (off, CI64), (a, CRef)]
          let f' = avs !! 0
              off' = avs !! 1
              a' = avs !! 2
          return ("fmn_ja_indexedmap(" ++ vecTag cb ++ ", " ++ f' ++ ", " ++ maskOf [CI64, ca] ++ ", " ++ off' ++ ", " ++ a' ++ ")")
    ("slice", _, [from, to, a]) ->
      do  vs <- atomsTo info [(from, CI64), (to, CI64), (a, CRef)]
          return ("fmn_ja_slice(" ++ List.intercalate ", " vs ++ ")")
    ("appendN", _, [n, d, s]) ->
      do  vs <- atomsTo info [(n, CI64), (d, CRef), (s, CRef)]
          return ("fmn_ja_appendn(" ++ List.intercalate ", " vs ++ ")")
    _ -> failWith ("the kernel function Elm.JsArray." ++ op ++ " (with " ++ show (length args) ++ " arguments) is not supported by the C generator yet")
  where
    -- bit i set when argument i of the closure is a reference
    maskOf cs = show (sum [ 2 ^ i | (i, c) <- zip [0 :: Int ..] cs, boxedClass c == CRef ] :: Int) ++ "u"


vectorCall :: Info -> Class -> String -> Key -> [MExpr] -> CG String
vectorCall info cls op key args =
  do  let c = vecElem info key
          st = vecStore info key
          ty = VecStore.storeType st c        -- G30: the C type of a stored element (the class's, or a sized type's natural one)
          esize = "(uint32_t)sizeof(" ++ ty ++ ")"
          at v i = "FMN_VECTOR_AT(" ++ v ++ ", " ++ ty ++ ", " ++ i ++ ")"
      desc <- vecDesc info c
      rcMode <- gets gRc
      mtOn <- gets gMt
      w <- gets gSite
      let wh = "\"" ++ fst (cString w) ++ "\""
          -- the vector of an update in a variable of its own (the result of the update)
          target a = do { t <- fresh "upd"; emit ("fmn_ref " ++ t ++ " = " ++ a ++ ";"); return t }
          -- the element to store, in a variable of the stored type (the slow path takes its address and copies esize bytes)
          stored x = do { t <- fresh "vx"; emit (ty ++ " " ++ t ++ " = " ++ VecStore.toStore st x ++ ";"); return t }
          -- a read element in a variable of its class (widened when it is stored narrow)
          -- (VEC-REC: a flat record field by field, Firmiana.Mono.CGen.RecCopy)
          readTo g x =
            case RecCopy.fieldwise c g x of
              Just copy -> emit copy
              Nothing -> emit (classType c ++ " " ++ g ++ unusedOk c ++ " = " ++ VecStore.fromStore st c x ++ ";")
          -- RANGE-3: in a fast loop -DFMN_CHECK tests the index of a write too (a read's is tested by FMN_VECTOR_GET)
          checkedIndex t i = do { fast <- gets gFast; when fast (emit ("(void)FMN_VECTOR_GET(" ++ t ++ ", " ++ ty ++ ", " ++ i ++ ");")) }
          unique check t = case check of { CheckCount -> MtMode.rcIsOne mtOn t ++ " && "; KnownUnique -> "" }
          subject check t = case check of { CheckCount -> t; KnownUnique -> "FMN_CHECK_UNIQUE(" ++ t ++ ")" }
      case (op, args) of
        ("withCapacity", [n]) ->
          do  vs <- atomsTo info [(n, CI64)]
              return ("fmn_vector_new(" ++ (vs !! 0) ++ ", " ++ esize ++ ", " ++ desc ++ ")")
        ("length", [v]) ->
          do  vs <- atomsTo info [(v, CRef)]
              return ("FMN_VECTOR_LEN(" ++ (vs !! 0) ++ ")")
        ("unsafeGet", [i, v]) ->
          do  vs <- atomsTo info [(i, CI64), (v, CRef)]
              g <- fresh "vg"
              readTo g ("FMN_VECTOR_GET(" ++ (vs !! 1) ++ ", " ++ ty ++ ", " ++ (vs !! 0) ++ ")")
              adapt c cls g
        ("unsafeTake", [i, v]) ->                 -- only made by the Rc pass: the result is owned
          do  vs <- atomsTo info [(i, CI64), (v, CRef)]
              let i' = vs !! 0
                  v' = vs !! 1
              g <- fresh "vg"
              readTo g ("FMN_VECTOR_GET(" ++ v' ++ ", " ++ ty ++ ", " ++ i' ++ ")")
              when (rcMode && vecHasRefs c) $
                do  emit ("if (" ++ MtMode.rcIsOne mtOn v' ++ ") { " ++ concat [ p ++ " = fmn_nil(); " | p <- refPaths c (at v' i') ] ++ "}")
                    emit ("else { " ++ concat [ "fmn_dup(" ++ p ++ "); " | p <- refPaths c g ] ++ "}")
              adapt c cls g
        ("set", [i, x, v]) ->
          do  vs <- atomsTo info [(i, CI64), (x, c), (v, CRef)]
              let i' = vs !! 0
              val <- stored (vs !! 1)
              t <- target (vs !! 2)
              if rcMode
                then
                  do  uq <- gets gUniq
                      let check = updateCheck (iUnique info) uq v
                          write =
                            if vecHasRefs c
                              then ty ++ " old_" ++ t ++ " = " ++ at t i' ++ "; " ++ at t i' ++ " = " ++ val ++ "; "
                                   ++ concat [ "fmn_drop(" ++ p ++ "); " | p <- refPaths c ("old_" ++ t) ]
                              else at t i' ++ " = " ++ val ++ "; "
                      emit ("if (" ++ unique check t ++ "FMN_VECTOR_IN_RANGE(" ++ subject check t ++ ", " ++ i' ++ ")) { " ++ write ++ "FMN_STAT(fmn_n_inplace++); }")
                      emit (ColdStore.coldSet st c ty t i' val wh)      -- H22-8: a narrow element's slow path stores a copy
                else emit (t ++ " = fmn_vector_set(" ++ i' ++ ", &" ++ val ++ ", " ++ t ++ ", " ++ wh ++ ");")     -- no counts: every update copies
              return t
        -- FIX3: the same as `set` and `swap` for an index that the overlay has tested: no range test on the fast path (the slow
        -- path, a shared vector, is the checked runtime function)
        ("unsafeSet", [i, x, v]) ->
          do  vs <- atomsTo info [(i, CI64), (x, c), (v, CRef)]
              let i' = vs !! 0
              val <- stored (vs !! 1)
              t <- target (vs !! 2)
              emit "/* Vector.unsafeSet */"
              checkedIndex t i'
              if rcMode
                then
                  do  uq <- gets gUniq
                      let check = updateCheck (iUnique info) uq v
                          uniq = case check of { CheckCount -> MtMode.rcIsOne mtOn t; KnownUnique -> "FMN_CHECK_UNIQUE(" ++ t ++ ")" }
                          write =
                            if vecHasRefs c
                              then ty ++ " old_" ++ t ++ " = " ++ at t i' ++ "; " ++ at t i' ++ " = " ++ val ++ "; "
                                   ++ concat [ "fmn_drop(" ++ p ++ "); " | p <- refPaths c ("old_" ++ t) ]
                              else at t i' ++ " = " ++ val ++ "; "
                      case check of
                        KnownUnique -> emit ("{ (void)" ++ uniq ++ "; " ++ write ++ "FMN_STAT(fmn_n_inplace++); }")     -- HOIST-1: no test
                        CheckCount ->
                          do  emit ("if (" ++ uniq ++ ") { " ++ write ++ "FMN_STAT(fmn_n_inplace++); }")
                              emit (ColdStore.coldSet st c ty t i' val wh)      -- H22-8
                else emit (t ++ " = fmn_vector_set(" ++ i' ++ ", &" ++ val ++ ", " ++ t ++ ", " ++ wh ++ ");")
              return t
        ("unsafeSwap", [i, j, v]) ->
          do  vs <- atomsTo info [(i, CI64), (j, CI64), (v, CRef)]
              let i' = vs !! 0
                  j' = vs !! 1
              t <- target (vs !! 2)
              emit "/* Vector.unsafeSwap */"
              checkedIndex t i'
              checkedIndex t j'
              if rcMode
                then
                  do  uq <- gets gUniq
                      let check = updateCheck (iUnique info) uq v
                          uniq = case check of { CheckCount -> MtMode.rcIsOne mtOn t; KnownUnique -> "FMN_CHECK_UNIQUE(" ++ t ++ ")" }
                          body = ty ++ " sw_" ++ t ++ " = " ++ at t i' ++ "; " ++ at t i' ++ " = " ++ at t j' ++ "; " ++ at t j' ++ " = sw_" ++ t ++ "; FMN_STAT(fmn_n_inplace++); }"
                      case check of
                        KnownUnique -> emit ("{ (void)" ++ uniq ++ "; " ++ body)       -- HOIST-1: no test
                        CheckCount ->
                          do  emit ("if (" ++ uniq ++ ") { " ++ body)
                              emit ("else " ++ t ++ " = fmn_vector_swap(" ++ i' ++ ", " ++ j' ++ ", " ++ t ++ ", " ++ wh ++ ");")
                else emit (t ++ " = fmn_vector_swap(" ++ i' ++ ", " ++ j' ++ ", " ++ t ++ ", " ++ wh ++ ");")
              return t
        -- FIX3: a fill loop (gcc makes a memset or vector stores of it for RAW elements); the element is moved into the vector, the
        -- other n - 1 places hold their own counts; n <= 0 gives the empty vector and releases the element
        ("repeat", [n, x]) ->
          do  vs <- atomsTo info [(n, CI64), (x, c)]
              cnt <- fresh "rn"
              emit "/* Vector.repeat */"
              val <- stored (vs !! 1)
              t <- fresh "rp"
              emit ("int64_t " ++ cnt ++ " = " ++ (vs !! 0) ++ ";")
              emit ("fmn_ref " ++ t ++ " = fmn_vector_new(" ++ cnt ++ " > 0 ? " ++ cnt ++ " : 0, " ++ esize ++ ", " ++ desc ++ ");")
              let refs = vecHasRefs c
              emit ("if (" ++ cnt ++ " > 0) {")
              indented $
                do  emit ("int64_t k_" ++ t ++ ";")
                    emit ("for (k_" ++ t ++ " = 0; k_" ++ t ++ " < " ++ cnt ++ "; k_" ++ t ++ "++) " ++ at t ("k_" ++ t) ++ " = " ++ val ++ ";")
                    emit ("FMN_VECTOR_LEN(" ++ t ++ ") = " ++ cnt ++ ";")
                    when (rcMode && refs) $
                      emit ("for (k_" ++ t ++ " = 1; k_" ++ t ++ " < " ++ cnt ++ "; k_" ++ t ++ "++) { " ++ concat [ "fmn_dup(" ++ p ++ "); " | p <- refPaths c val ] ++ "}")
              if rcMode && refs
                then emit ("} else { " ++ concat [ "fmn_drop(" ++ p ++ "); " | p <- refPaths c val ] ++ "}")
                else emit "}"
              return t
        ("swap", [i, j, v]) ->
          do  vs <- atomsTo info [(i, CI64), (j, CI64), (v, CRef)]
              let i' = vs !! 0
                  j' = vs !! 1
              t <- target (vs !! 2)
              if rcMode
                then
                  do  uq <- gets gUniq
                      let check = updateCheck (iUnique info) uq v
                      emit ("if (" ++ unique check t ++ "FMN_VECTOR_IN_RANGE(" ++ subject check t ++ ", " ++ i' ++ ") && FMN_VECTOR_IN_RANGE(" ++ t ++ ", " ++ j' ++ ")) { "
                            ++ ty ++ " sw_" ++ t ++ " = " ++ at t i' ++ "; " ++ at t i' ++ " = " ++ at t j' ++ "; " ++ at t j' ++ " = sw_" ++ t ++ "; FMN_STAT(fmn_n_inplace++); }")
                      emit ("else " ++ t ++ " = fmn_vector_swap(" ++ i' ++ ", " ++ j' ++ ", " ++ t ++ ", " ++ wh ++ ");")
                else emit (t ++ " = fmn_vector_swap(" ++ i' ++ ", " ++ j' ++ ", " ++ t ++ ", " ++ wh ++ ");")
              return t
        ("push", [x, v]) ->
          do  vs <- atomsTo info [(x, c), (v, CRef)]
              val <- stored (vs !! 0)
              t <- target (vs !! 1)
              if rcMode
                then
                  do  uq <- gets gUniq
                      let check = updateCheck (iUnique info) uq v
                      emit ("if (" ++ unique check t ++ "FMN_VECTOR_ROOM(" ++ subject check t ++ ")) { "
                            ++ at t ("FMN_VECTOR_LEN(" ++ t ++ ")") ++ " = " ++ val ++ "; FMN_VECTOR_LEN(" ++ t ++ ")++; FMN_STAT(fmn_n_inplace++); }")
                      emit (ColdStore.coldPush st c ty t val wh)
                else emit (t ++ " = fmn_vector_push(&" ++ val ++ ", " ++ t ++ ", " ++ wh ++ ");")
              return t
        ("slice", [from, to, v]) ->
          do  vs <- atomsTo info [(from, CI64), (to, CI64), (v, CRef)]
              return ("fmn_vector_slice(" ++ List.intercalate ", " vs ++ ")")
        ("append", [a, b]) ->
          do  vs <- atomsTo info [(a, CRef), (b, CRef)]
              return ("fmn_vector_append(" ++ List.intercalate ", " vs ++ ", " ++ wh ++ ")")
        -- H21: Powersort (runtime/fmn_sort.h). sort consumes its vector (in place when unique); sortPerm borrows the keys and gives the
        -- sorting permutation; sortIdx sorts a vector of Int with a closure comparator (borrowed)
        ("sort", [v]) ->
          do  vs <- atomsTo info [(v, CRef)]
              (mode, cmp) <- sortMode key
              return ("fmn_vsort(" ++ vs !! 0 ++ ", " ++ mode ++ ", " ++ cmp ++ ", " ++ wh ++ ")")
        ("sortPerm", [v]) ->
          do  vs <- atomsTo info [(v, CRef)]
              (mode, cmp) <- sortMode key
              return ("fmn_vsort_perm(" ++ vs !! 0 ++ ", " ++ mode ++ ", " ++ cmp ++ ")")
        ("sortWith", [f, v]) ->
          do  vs <- atomsTo info [(f, CRef), (v, CRef)]
              h <- helper (HVecSortCmp c st)
              return ("fmn_vsort_gt(" ++ vs !! 1 ++ ", " ++ h ++ ", " ++ vs !! 0 ++ ", " ++ wh ++ ")")
        ("sortIdx", [f, v]) ->
          do  vs <- atomsTo info [(f, CRef), (v, CRef)]
              return ("fmn_vsort_idx(" ++ vs !! 0 ++ ", " ++ vs !! 1 ++ ", " ++ wh ++ ")")
        ("fromList", [xs]) ->
          do  vs <- atomsTo info [(xs, CRef)]
              h <- helper (HVecFromList c st)
              return (h ++ "(" ++ (vs !! 0) ++ ")")
        ("toList", [v]) ->
          do  vs <- atomsTo info [(v, CRef)]
              h <- helper (HVecToList c st)
              return (h ++ "(" ++ (vs !! 0) ++ ")")
        _ -> failWith ("the Vector intrinsic " ++ op ++ " (with " ++ show (length args) ++ " arguments) is not supported by the C generator")


-- THE KERNELS OF elm/json AND elm/bytes (runtime/fmn_json.h, runtime/fmn_bytes.h; STAGE4-PLAN section 8)
--
-- A value of a type variable of a decoder (`succeed x`, the result of the function of `map`) is a word of the closure ABI; the
-- runtime gets its class code ('p' a reference, 'i', 'd', 'c', 'e'). `decodeValue` and `decodeString` build the `Result` here, where
-- the class of the result is known. The readers of `Bytes.Decode` return the pair (new offset, value) as a struct.
-- E2 (runtime/fmn_sched.h): the kernels of the scheduler and the platform. A value that crosses a task or a bag is a closure word; whether
-- it is a reference is the class at the call site (a struct is boxed by `atomsTo`).
effectCall :: Info -> String -> Key -> [MExpr] -> Maybe (CG String)
effectCall info name key args =
  case (name, args) of
    ("elm/core:Task.succeed", [v]) -> Just (value "fmn_task_succeed" v)
    ("elm/core:Task.fail", [v]) -> Just (value "fmn_task_fail" v)
    ("elm/core:Task.andThen", [_, _]) -> call "fmn_task_and_then"
    ("elm/core:Task.onError", [_, _]) -> call "fmn_task_on_error"
    ("elm/core:Scheduler.spawn", [_]) -> call "fmn_task_spawn_unit"     -- Task.spawnCmd, annotated `Task x ()` (runtime/fmn_sched.h)
    ("elm/core:Process.spawn", [_]) -> call "fmn_task_spawn"
    ("elm/core:Process.kill", [_]) -> call "fmn_task_kill"
    ("elm/core:Platform.sendToApp", [r, v]) -> Just (routed "fmn_task_send_to_app" r v)
    ("elm/core:Platform.sendToSelf", [r, v]) -> Just (routed "fmn_task_send_to_self" r v)
    -- E2 step 5: the event loop's bindings (runtime/fmn_sched.h)
    ("elm/core:Process.sleep", [_]) -> call "fmn_task_sleep"
    ("elm/core:Time.now", [_]) -> call "fmn_task_now"
    ("elm/time:Time.setInterval", [_, _]) -> call "fmn_task_interval"
    ("author/project:FmnOverlayTime.hereOffset", [_]) -> Just (do { _ <- atoms info args; return "fmn_task_here()" })
    ("author/project:FmnOverlayTime.zoneName", [_]) -> Just (do { _ <- atoms info args; return "fmn_task_zone()" })
    ("author/project:FmnOverlayBytes.hostEndianness", [_]) -> Just (do { _ <- atoms info args; return "fmn_task_endian()" })     -- WEB-misc
    -- DOM-d: elm/browser's effect modules and navigation (runtime/fmn_browser.h, runtime/fmn_vdom_diff.h; Firmiana.Mono.BrowserFx)
    ("elm/core:Browser.on", [_, _, _]) -> call "fmn_bx_on"
    ("elm/core:Browser.rAF", [_]) -> Just (do { _ <- atoms info args; return "fmn_bx_raf()" })
    ("elm/core:Browser.now", [_]) -> Just (do { _ <- atoms info args; return "fmn_bx_now()" })
    ("author/project:FmnOverlayBrowser.navigate", [_, _]) -> call "fmn_bx_nav"
    ("author/project:FmnOverlayBrowser.domCall", [_, _]) -> call "fmn_bx_dom"
    ("author/project:FmnOverlayBrowser.locationHref", [_]) -> Just (do { _ <- atoms info args; return "fmn_browser_href()" })
    ("author/project:FmnOverlayBrowser.navKey", [_]) -> Just (do { _ <- atoms info args; return "0" })
    -- T1a: Concurrent (runtime/fmn_conc.h; Firmiana.Mono.Concurrent): the exit value is a reference (an `Exit err a`)
    ("elm/core:Concurrent.spawnRaw", [k, _])
      | abiClass (mRep k) /= CRef -> Just (failWith "internal: Concurrent: the exit value of a process is not a reference")
      | otherwise -> call "fmn_conc_spawn"
    ("elm/core:Concurrent.address", [_]) -> call "fmn_conc_same"
    ("elm/core:Concurrent.self", [_]) -> call "fmn_conc_same"
    ("elm/core:Concurrent.send", [a, v]) -> Just (routed "fmn_conc_send" a v)
    ("elm/core:Concurrent.receive", [_]) -> call "fmn_conc_receive"
    ("elm/core:Concurrent.await", [_]) -> call "fmn_conc_await"
    ("elm/core:Concurrent.kill", [_]) -> call "fmn_conc_kill"
    -- WEB-file: the kernels of the core package elm/file and Http.fmnFileToken (runtime/fmn_file.h; Firmiana.Mono.WebFile)
    (n, _) | Just fn <- fileCallName n -> call fn
    -- W2b, GUI-R3a: the host binding of Firmiana.Host.call and of the test-only module FirmianaWasmHostTest (runtime/fmn_host_task.h; Firmiana.Mono.WasmHost)
    (n, [_, _]) | isHostKernel n -> call "fmn_host_task"
    -- WEB-http: Http.fmnSend of the core package elm/http (runtime/fmn_http.h; Firmiana.Mono.WebHttp)
      | n == httpSendKernelId -> call "fmn_http_send"
    -- T1a-2: receiveWithin (its result, a Maybe, is a reference), channels and the effect manager
    ("elm/core:Concurrent.receiveWithinRaw", [_, _, _, n])
      | abiClass (mRep n) /= CRef -> Just (failWith "internal: Concurrent: the result of receiveWithin is not a reference")
      | otherwise -> call "fmn_conc_receive_within"
    ("elm/core:Concurrent.newChannel", [_]) -> Just (do { _ <- atoms info args; return "fmn_conc_new_channel()" })
    ("elm/core:Concurrent.toAddress", [_]) -> call "fmn_conc_same"
    ("elm/core:Concurrent.channelId", [_]) -> call "fmn_conc_id"
    ("elm/core:Concurrent.chanRefId", [_]) -> call "fmn_conc_id"
    ("elm/core:Concurrent.current", [_]) -> call "fmn_conc_current"
    ("elm/core:Concurrent.advance", [_, _]) -> call "fmn_conc_advance"
    ("elm/core:Concurrent.attach", [_]) -> call "fmn_conc_attach"
    ("elm/core:Concurrent.held", [_]) -> Just (do { _ <- atoms info args; return "fmn_conc_held_task()" })
    ("elm/core:Platform.Cmd.batch", [_]) -> call "fmn_bag_batch"
    ("elm/core:Platform.Sub.batch", [_]) -> call "fmn_bag_batch"
    ("elm/core:Platform.Cmd.map", [_, _]) -> Just (mapped Cmd)
    ("elm/core:Platform.Sub.map", [_, _]) -> Just (mapped Sub)
    -- E2 step 7: a port's leaf: an outgoing port's value encoded to JSON now (borrowed), an incoming port's tagger (stored)
    _ | Just (isOut, pname) <- portOf name, [v] <- args, Key [ByType t] <- key ->
          Just $
            case mgrIndex (iMgrs info) pname of
              Nothing -> failWith ("internal: the port " ++ pname ++ " has no entry in the manager table")
              Just i
                | isOut ->
                    do  a <- concat <$> atomsTo info [(v, mRep v)]
                        enc <- portEncode t a
                        return ("fmn_bag_leaf(" ++ show i ++ "u, fmn_w_p(" ++ enc ++ "), 1)")
                | otherwise ->
                    do  a <- concat <$> atomsTo info [(v, CRef)]
                        return ("fmn_bag_leaf(" ++ show i ++ "u, fmn_w_p(" ++ a ++ "), 1)")
    _ | Just home <- leafHome name, [v] <- args ->
          Just $
            case mgrIndex (iMgrs info) home of
              Nothing -> failWith ("internal: the leaf of the effect manager " ++ home ++ " has no entry in the manager table")
              Just i | abiClass (mRep v) == CRef ->
                do  a <- concat <$> atomsTo info [(v, CRef)]
                    return ("fmn_bag_leaf(" ++ show i ++ "u, fmn_w_p(" ++ a ++ "), 1)")
              Just _ -> failWith ("internal: the value of a leaf of " ++ home ++ " is not a reference")
    _ -> Nothing
  where
    call fn = Just (do { vs <- atoms info args; return (fn ++ "(" ++ List.intercalate ", " vs ++ ")") })
    isRef v = if abiClass (mRep v) == CRef then "1" else "0"
    value fn v =
      do  a <- concat <$> atomsTo info [(v, abiClass (mRep v))]
          return (fn ++ "(" ++ wordMk (mRep v) a ++ ", " ++ isRef v ++ ")")
    routed fn r v =
      do  ab <- atomsTo info [(r, CRef), (v, abiClass (mRep v))]
          let (a, b) = case ab of { [x, y] -> (x, y); _ -> ("", "") }
          return (fn ++ "(" ++ a ++ ", " ++ wordMk (mRep v) b ++ ", " ++ isRef v ++ ")")
    mapped dir =
      do  vs <- atoms info args
          return ("fmn_bag_map(" ++ List.intercalate ", " vs ++ ", " ++ show (pairIndex (iPairs info) dir key) ++ "u)")


-- FFI-b (docs/FFI-DESIGN.md FFI-D2, FFI-D3): the call of a pure extern with a Vector argument or a Vector, tuple or Maybe result;
-- the texts are Firmiana.Mono.FfiMap's. Vector arguments are views of the vectors (G30); out variables are declared before the call; a
-- Vector result is finished (checked) and a Maybe result builds its Just cell or takes Nothing.
externCallB :: Info -> Class -> String -> MType -> FfiMap.Sig -> [MExpr] -> CG String
externCallB info cls sym ft fsg@(FfiMap.Sig fargs fres) args =
  do  vals <- atoms info args
      let proto = FfiMap.prototype sym fsg
      modify' (\g -> g { gProtos = if proto `elem` gProtos g then gProtos g else proto : gProtos g })
      let call extra = sym ++ "(" ++ List.intercalate ", " (FfiMap.callArgs fargs vals ++ extra) ++ ")"
          resT = let peel (TyFun _ b) = peel b; peel x = x in peel ft
          checkSet r o = forM_ (FfiMap.needsSet sym r) (\msg -> emit ("if (" ++ o ++ " == NULL) fmn_ffi_crash(\"" ++ msg ++ "\");"))
          value r o =
            case r of
              FfiMap.RVector _ -> do { x <- fresh "fv"; emit ("fmn_ref " ++ x ++ " = " ++ FfiMap.res1Value sym r o ++ ";"); return x }
              _ -> return (FfiMap.res1Value sym r o)
          outVar r = do { o <- fresh "fo"; emit (FfiMap.res1C r ++ " " ++ o ++ " = " ++ FfiMap.outInit r ++ ";"); return o }
      case fres of
        FfiMap.ROne r ->
          do  o <- fresh "fo"
              emit (FfiMap.res1C r ++ " " ++ o ++ " = " ++ call [] ++ ";")
              value r o
        FfiMap.RTuple rs ->
          do  os <- mapM outVar rs
              emit (call [ "&" ++ o | o <- os ] ++ ";")
              mapM_ (uncurry checkSet) (zip rs os)
              xs <- mapM (uncurry value) (zip rs os)
              let tc = clsOf info resT
              needClass info tc
              adaptOwn tc cls ("(" ++ classType tc ++ "){ " ++ List.intercalate ", " xs ++ " }")
        FfiMap.RMaybe r ->
          case (resT, justOf info (case resT of { TyCon _ [e] -> e; _ -> resT })) of
            (TyCon _ [e], Just (jt, fe)) | Just ctors <- ctorsOf info "elm/core:Maybe.Maybe" [e], [nt] <- [ tg | (_, tg, []) <- ctors ] ->
              do  o <- outVar r
                  ok <- fresh "fok"
                  m <- fresh "fm"
                  emit ("int " ++ ok ++ " = " ++ call ["&" ++ o] ++ ";")
                  emit ("fmn_ref " ++ m ++ ";")
                  let fc = clsOf info fe
                  needClass info fc
                  needObj [boxedClass fc]
                  emit ("if (" ++ ok ++ " == 0) {")
                  indented $
                    do  checkSet r o
                        x <- value r o
                        xb <- adaptOwn fc (boxedClass fc) x
                        cell <- allocObj [boxedClass fc] jt [xb]
                        emit (m ++ " = " ++ cell ++ ";")
                  emit "} else {"
                  indented $
                    do  rcMode <- gets gRc
                        when (rcMode && FfiMap.outInit r == "NULL") (emit ("if (" ++ o ++ " != NULL) fmn_drop(" ++ o ++ ");"))
                        nothing <- nullaryOwned nt
                        emit (m ++ " = " ++ nothing ++ ";")
                  emit "}"
                  adaptOwn CRef cls m
            _ -> failWith ("internal: the Maybe result of the extern of C symbol `" ++ sym ++ "`")


-- DOM-a: elm/virtual-dom (Firmiana.Mono.VDom, runtime/fmn_vdom.h). map and mapAttribute get the class codes of their function's argument
-- and result (the key's two variables); lazyN gets its arguments as words with a code each (a struct boxed, as for a closure)
vdomCall :: Info -> String -> Key -> [MExpr] -> Maybe (CG String)
vdomCall info name key args
  | Just fn <- VDom.vdomCName name = Just (do { vs <- atoms info args; return (fn ++ "(" ++ List.intercalate ", " vs ++ ")") })
  | name == VDom.onEventId = Just (do { vs <- atoms info args; return ("fmn_vdom_on_ev(" ++ List.intercalate ", " (codeAt 0 : vs) ++ ")") })     -- DOM-c
  | Just (Right fn) <- VDom.vdomCodes name =
      Just (do { vs <- atoms info args; return (fn ++ "(" ++ List.intercalate ", " (codeAt 0 : codeAt 1 : vs) ++ ")") })
  | Just (Left n) <- VDom.vdomCodes name, f : xs <- args, length xs == n =
      Just $
        do  fv <- atomsTo info [(f, CRef)]
            vs <- atomsTo info [ (x, abiClass (mRep x)) | x <- xs ]
            let ws = [ wordMk (mRep x) v | (x, v) <- zip xs vs ]
            -- DOM-b: a record argument (boxed) gets code 's' and its shape, so the diff compares it field by field (decision rev 294; CGen.LazyShape)
            let shapes = [ case drop i (keyParts key) of { ByType t : _ -> lazyShape info t; _ -> Nothing } | (i, _) <- zip [0 ..] xs ]
                codes = concat [ maybe (codeChar (mRep x)) (const "s") sh | (x, sh) <- zip xs shapes ]
                sizes = [ maybe "NULL" show sh | sh <- shapes ]
            return (if any (/= Nothing) shapes
                      then "fmn_vdom_lazy_s(" ++ concat fv ++ ", " ++ show n ++ ", \"" ++ codes ++ "\", (fmn_word[]){ "
                             ++ List.intercalate ", " ws ++ " }, (const char *const[]){ " ++ List.intercalate ", " sizes ++ " })"
                      else "fmn_vdom_lazy(" ++ concat fv ++ ", " ++ show n ++ ", \"" ++ codes ++ "\", (fmn_word[]){ "
                             ++ List.intercalate ", " ws ++ " })")
  | otherwise = Nothing
  where
    keyParts (Key ps) = ps
    codeAt i = case key of { Key ps | ByClass c : _ <- drop i ps -> "'" ++ codeChar c ++ "'"; _ -> "'p'" }
    codeChar c = case abiClass c of { CI64 -> "i"; CF64 -> "d"; CU32 -> "c"; CEnum -> "e"; CUnit -> "e"; _ -> "p" }


jsonBytesCall :: Info -> Class -> String -> Key -> [MExpr] -> Maybe (CG String)
jsonBytesCall info cls name key args =
  case (name, args) of
    ("elm/json:Json.Encode.encode", [_, _]) -> call "fmn_json_encode"
    ("elm/json:Json.Encode.string", [_]) -> Just (do { vs <- atoms info args; return (concat vs) })
    ("elm/json:Json.Encode.int", [_]) -> call "fmn_json_int"
    ("elm/json:Json.Encode.float", [_]) -> call "fmn_json_float"
    ("elm/json:Json.Encode.bool", [_]) -> call "fmn_json_bool"
    ("author/project:FmnOverlayJson.arrayFrom", [_]) -> call "fmn_json_array_from"
    ("author/project:FmnOverlayJson.objectFrom", [_, _]) -> call "fmn_json_object_from"
    ("elm/json:Json.Decode.null", [x]) -> constant "FMN_JD_NULL" x
    ("elm/json:Json.Decode.succeed", [x]) -> constant "FMN_JD_SUCCEED" x
    ("elm/json:Json.Decode.fail", [_]) -> call "fmn_jd_fail"
    ("elm/json:Json.Decode.list", [_]) -> callWith "fmn_jd_list" ["FMN_JD_LIST"]
    ("author/project:FmnOverlayJson.arrayAsList", [_]) -> callWith "fmn_jd_list" ["FMN_JD_ARRAY"]
    ("author/project:FmnOverlayJson.objectValues", [_]) -> callWith "fmn_jd_list" ["FMN_JD_VALUES"]
    ("elm/json:Json.Decode.field", [_, _]) -> call "fmn_jd_field"
    ("elm/json:Json.Decode.index", [_, _]) -> call "fmn_jd_index"
    ("elm/json:Json.Decode.oneOf", [_]) -> call "fmn_jd_oneof"
    ("elm/json:Json.Decode.andThen", [_, _]) -> call "fmn_jd_andthen"
    -- the class of the result of the function is the class of the last variable of the scheme (`value`)
    ("elm/json:Json.Decode.map", [_, _]) | Just c <- lastClass -> callWith "fmn_jd_map1" [codeOf c]
    ("elm/json:Json.Decode.map2", [_, _, _]) | Just c <- lastClass -> callWith "fmn_jd_map2" [codeOf c]
    ("elm/json:Json.Decode.decodeValue", [_, _]) | Just c <- lastClass -> Just (run "fmn_jd_decode_value" c)
    ("elm/json:Json.Decode.decodeString", [_, _]) | Just c <- lastClass -> Just (run "fmn_jd_decode_string" c)
    -- DOM-d: Browser.Events' decodeEvent: Json.Decode.decodeValue through the live event's snapshot, as a Maybe
    ("elm/core:Browser.decodeEvent", [_, _]) | Just c <- lastClass ->
      Just $
        case ctorsOf info "elm/core:Maybe.Maybe" [TyCon "ref" []] of
          Just ctors | [jt] <- [ t | (_, t, [_]) <- ctors ], [nt] <- [ t | (_, t, []) <- ctors ] ->
            do  vs <- atoms info args
                let fc = abiClass c
                needObj [fc]
                w <- fresh "jw"; e <- fresh "je"; r <- fresh "jr"
                emit ("fmn_word " ++ w ++ ";")
                emit ("fmn_ref " ++ e ++ " = fmn_bx_decode(" ++ List.intercalate ", " vs ++ ", &" ++ w ++ ");")
                emit ("fmn_ref " ++ r ++ ";")
                emit ("if (" ++ e ++ " == NULL) {")
                indented (do { o <- allocObj [fc] jt [w ++ wordSel fc]; emit (r ++ " = " ++ o ++ ";") })
                emit "} else {"
                indented (do { emit ("FMN_RC_DROP(" ++ e ++ ");"); nothing <- nullaryOwned nt; emit (r ++ " = " ++ nothing ++ ";") })
                emit "}"
                return r
          _ -> failWith "internal: Browser.Events' decodeEvent needs Maybe"
    -- elm/regex (overlay/FmnOverlayRegex.elm): scalars, borrowed strings and vectors; the results are new objects or scalars
    ("author/project:FmnOverlayRegex.compile", [_, _]) -> call "fmn_re_compile"
    ("author/project:FmnOverlayRegex.valid", [_]) -> call "fmn_re_valid"
    ("author/project:FmnOverlayRegex.groups", [_]) -> call "fmn_re_groups"
    ("author/project:FmnOverlayRegex.exec", [_, _, _, _]) -> call "fmn_re_exec"
    ("author/project:FmnOverlayRegex.found", [_]) -> call "fmn_re_found"
    ("author/project:FmnOverlayRegex.cap", [_, _]) -> call "fmn_re_cap"
    ("author/project:FmnOverlayRegex.slice", [_, _, _]) -> call "fmn_re_slice"
    ("author/project:FmnOverlayRegex.size", [_]) -> call "fmn_re_size"
    ("author/project:FmnOverlayRegex.advance", [_, _]) -> call "fmn_re_advance"
    ("elm/bytes:Bytes.width", [_]) -> call "fmn_bytes_width"
    ("elm/bytes:Bytes.Encode.encode", [_]) -> call "fmn_bytes_encode"
    ("elm/bytes:Bytes.Encode.getStringWidth", [_]) -> call "fmn_bytes_string_width"
    -- the constructor `Decoder` of Bytes.Decode (one field, a function) and its field
    ("author/project:FmnOverlayBytes.wrap", [_]) -> Just (do { vs <- atoms info args; needObj [CRef]; allocObj [CRef] 0 vs })
    ("author/project:FmnOverlayBytes.unwrap", [_]) ->
      Just $
        do  vs <- atoms info args
            needObj [CRef]
            rcMode <- gets gRc
            f <- fresh "bf"
            emit ("fmn_ref " ++ f ++ " = " ++ fieldRead classType [CRef] 0 ("((" ++ objType [CRef] ++ " *)(" ++ concat vs ++ "))") ++ ";")
            when rcMode (emit ("fmn_dup(" ++ f ++ ");"))
            return f
    ("author/project:FmnOverlayBytes.failure", [_]) ->
      Just $
        do  _ <- atoms info args
            pair (\_ -> return "-1") (\c -> return (placeholder c))
    ("author/project:FmnOverlayBytes.readI8", [_, _]) -> readInt "1, 1, 1"
    ("author/project:FmnOverlayBytes.readU8", [_, _]) -> readInt "1, 0, 1"
    ("author/project:FmnOverlayBytes.readI16", [_, _, _]) -> readInt "2, 1"
    ("author/project:FmnOverlayBytes.readU16", [_, _, _]) -> readInt "2, 0"
    ("author/project:FmnOverlayBytes.readI32", [_, _, _]) -> readInt "4, 1"
    ("author/project:FmnOverlayBytes.readU32", [_, _, _]) -> readInt "4, 0"
    ("author/project:FmnOverlayBytes.readF32", [_, _, _]) -> reader "fmn_bytes_read_f32(" "double" "0"
    ("author/project:FmnOverlayBytes.readF64", [_, _, _]) -> reader "fmn_bytes_read_f64(" "double" "0"
    ("author/project:FmnOverlayBytes.readBytes", [_, _, _]) -> reader "fmn_bytes_read_bytes(" "fmn_ref" "NULL"
    ("author/project:FmnOverlayBytes.readString", [_, _, _]) -> reader "fmn_bytes_read_string(" "fmn_ref" "NULL"
    _ -> Nothing
  where
    call fn = callWith fn []
    callWith fn first = Just (do { vs <- atoms info args; return (fn ++ "(" ++ List.intercalate ", " (first ++ vs) ++ ")") })

    lastClass = case key of { Key parts | ByClass c : _ <- reverse parts -> Just c; _ -> Nothing }

    codeOf c =
      case abiClass c of
        CI64 -> "'i'"
        CF64 -> "'d'"
        CU32 -> "'c'"
        CEnum -> "'e'"
        CUnit -> "'e'"
        _ -> "'p'"

    constant kind x =
      Just $
        do  vs <- atomsTo info [(x, abiClass (mRep x))]
            -- R2c-small 5: a constant that is a reference carries the `==` of its exact type (the key of `succeed` and `null`)
            eq <- case key of
                    Key [ByType t] | codeOf (mRep x) == "'p'", jdEqable info t -> helper (HJdEq t)
                    _ -> return "NULL"
            return ("fmn_jd_const(" ++ kind ++ ", " ++ codeOf (mRep x) ++ ", " ++ wordMk (mRep x) (concat vs) ++ ", " ++ eq ++ ")")

    -- Result: Ok is constructor 0 (one field, the value), Err constructor 1 (the Error)
    run fn c =
      do  vs <- atoms info args
          let fc = abiClass c
          needObj [fc]
          needObj [CRef]
          w <- fresh "jw"; e <- fresh "je"; r <- fresh "jr"
          emit ("fmn_word " ++ w ++ ";")
          emit ("fmn_ref " ++ e ++ " = " ++ fn ++ "(" ++ List.intercalate ", " vs ++ ", &" ++ w ++ ");")
          emit ("fmn_ref " ++ r ++ ";")
          emit ("if (" ++ e ++ " == NULL) {")
          indented (do { o <- allocObj [fc] 0 [w ++ wordSel fc]; emit (r ++ " = " ++ o ++ ";") })
          emit "} else {"
          indented (do { o <- allocObj [CRef] 1 [e]; emit (r ++ " = " ++ o ++ ";") })
          emit "}"
          return r

    -- the struct (offset, value) of a reader
    pair mkOffset mkValue =
      case cls of
        CStruct [CI64, vc] ->
          do  needClass info cls
              o <- mkOffset vc
              v <- mkValue vc
              t <- fresh "bp"
              emit (classType cls ++ " " ++ t ++ " = { " ++ o ++ ", " ++ v ++ " };")
              return t
        _ -> failWith ("internal: the result of " ++ name ++ " is not a pair of an offset and a value")

    -- a value that is never looked at (only dropped): a reference is the static empty list
    placeholder c =
      case c of
        CRef -> "fmn_nil()"
        CF64 -> "0.0"
        CStruct fs -> "{ " ++ (if null fs then "0" else List.intercalate ", " (map placeholder fs)) ++ " }"
        _ -> "0"

    readInt how = reader ("fmn_bytes_read_int(" ++ how ++ ", ") "int64_t" "0"

    reader fn ctype zero =
      Just $
        do  vs <- atoms info args
            v <- fresh "bv"; o <- fresh "bo"
            emit (ctype ++ " " ++ v ++ " = " ++ zero ++ ";")
            emit ("int64_t " ++ o ++ " = " ++ fn ++ List.intercalate ", " vs ++ ", &" ++ v ++ ");")
            pair (\_ -> return o) (\_ -> return v)


kernelCall :: Info -> Class -> String -> Key -> [MExpr] -> CG String
kernelCall info cls name key args =
  case (name, args) of
    -- Elm's && and || do not evaluate the second operand when the first decides
    ("elm/core:Basics.and", [a, b]) -> shortCircuit a b True
    ("elm/core:Basics.or", [a, b]) -> shortCircuit a b False
    ("elm/core:List.cons", [h, t]) ->
      case key of
        Key [ByClass c] ->
          do  vals <- atomsTo info [(h, c), (t, CRef)]
              allocObj [c, CRef] 1 vals
        _ -> failWith "internal: the key of (::) is not a class"
    -- RT-PERF2 4: List.reverse reuses the cells that have one owner (runtime/fmn_list.h); the call gives the size and the references of a cell
    ("elm/core:List.reverse", [l]) ->
      case key of
        Key [ByClass c] ->
          do  needObj [c, CRef]
              vals <- atomsTo info [(l, CRef)]
              return ("fmn_list_reverse(" ++ concat vals ++ ", sizeof(" ++ objType [c, CRef] ++ "), " ++ show (headRefsOf [c, CRef]) ++ ")")
        _ -> failWith "internal: the key of List.reverse is not a class"
    ("firmiana:applyOwn", f : rest) -> closureCall ClosureRet.testedCall True info cls Nothing f rest
    -- LAZY-1a: the cells of Lazy (runtime/fmn_lazy.h): the value is a closure word, a struct boxed (as a Task's)
    ("elm/core:Lazy.makeLazy", [f]) ->
      do  vs <- atomsTo info [(f, CRef)]
          return ("fmn_lazy_make(" ++ concat vs ++ ")")
    (_, [c]) | name == "elm/core:Lazy.lazyValue" || name == Cell.cellKernelId "current" ->     -- T5-rules5: `current` is the read of Kernel.IORef
      do  vs <- atomsTo info [(c, CRef)]
          let ac = abiClass cls
          adaptOwn ac cls ("fmn_lazy_value(" ++ concat vs ++ ", " ++ (if ac == CRef then "1" else "0") ++ ")" ++ wordSel cls)
    -- T5-rules4: the write of Kernel.IORef (runtime/fmn_cell.h)
    (_, [c, v]) | name == Cell.cellKernelId "overwrite" ->
      do  let vc = abiClass (mRep v)
          vs <- atomsTo info [(c, CRef), (v, vc)]
          return (Cell.cellCall (vs !! 0) (wordMk vc (vs !! 1)) (vc == CRef))
    _ | Just op <- List.stripPrefix "elm/core:Elm.JsArray." name -> jsArrayCall info cls op key args
    -- UTF8: the kernels of the module Utf8 (Firmiana.Mono.Utf8, runtime/fmn_utf8.h)
    _ | Just op <- List.stripPrefix Utf8.utf8KernelPrefix name, Just acs <- Utf8.utf8ArgClasses op, length acs == length args ->
      do  vs <- atomsTo info (zip args acs)
          return (Utf8.utf8CText op vs)
    -- H22-8: the byte and word views and countBits (Firmiana.Mono.VecView, runtime/fmn_vector_view.h); no element key
    _ | Just op <- List.stripPrefix "elm/core:Vector." name, Just acs <- VecView.viewArgClasses op, length acs == length args ->
      do  vs <- atomsTo info (zip args acs)
          return (VecView.viewCText op vs)
    _ | Just op <- List.stripPrefix "elm/core:Vector." name -> vectorCall info cls op key args
    -- SIZED: the operations of the sized integers and Float32 (runtime/fmn_sized.h)
    _ | Just _ <- Sized.parseKernelId name ->
      do  vals <- atoms info args
          case Sized.kernelC name vals of
            Just txt -> return txt
            Nothing -> unsupported ("the sized kernel " ++ name)
    _ | name `elem` ["elm/core:String.foldl", "elm/core:String.foldr"], Key [ByClass cb] <- key, [f, acc, s] <- args ->
      do  avs <- atomsTo info [(f, CRef), (acc, cb), (s, CRef)]
          let fn = if name == "elm/core:String.foldl" then "fmn_us_foldl" else "fmn_us_foldr"
          adaptOwn cb cls (fn ++ "(" ++ (avs !! 0) ++ ", " ++ (if boxedClass cb == CRef then "2u" else "0u") ++ ", " ++ wordMk cb (avs !! 1) ++ ", " ++ (avs !! 2) ++ ")" ++ wordSel cb)
    -- FFI-e1: an extern task: the helper that makes the task (Firmiana.Mono.ExternTask), written once with the helpers
    _ | Just (_, sym) <- ExternTask.parseCalleeId name, Key [ByType ft] <- key ->
      case ExternTask.signature ("the extern task of C symbol `" ++ ExternAsync.cSymbol sym ++ "`") ft of
        Left why -> failWith why
        Right sg ->
          do  vals <- atoms info args
              mtOn <- gets gMt
              let taskHelper = (if ExternAsync.isAsyncSym sym then ExternAsync.helperText else ExternTask.helperText mtOn) sym sg     -- FFI-e2
              modify' (\g -> g { gProtos = if taskHelper `elem` gProtos g then gProtos g else taskHelper : gProtos g })
              return ((if ExternAsync.isAsyncSym sym then ExternAsync.callText else ExternTask.callText) sym sg vals)
    -- FFI-a1: a pure extern: the C symbol with the mapped arguments (Firmiana.Mono.Extern); its prototype goes with the helpers
    _ | Just (_, sym) <- Extern.parseCalleeId name, Key [ByType ft] <- key ->
      case FfiMap.signature ("the extern of C symbol `" ++ sym ++ "`") ft of
        Left why -> failWith why
        Right fsg | Just sg <- FfiMap.plain fsg ->
          do  vals <- atoms info args
              let proto = MonoExtern.prototype sym sg
              modify' (\g -> g { gProtos = if proto `elem` gProtos g then gProtos g else proto : gProtos g })
              return (MonoExtern.callText sym sg vals)
        Right fsg -> externCallB info cls sym ft fsg args     -- FFI-b: vectors, tuple and Maybe results
    _ | Just act <- vdomCall info name key args -> act      -- DOM-a
    _ | Just act <- jsonBytesCall info cls name key args -> act
    _ | Just act <- effectCall info name key args -> act
    -- RT-PERF1: String.map with a known function calls its C function directly, and makes no closure (Firmiana.Mono.CGen.KnownFn)
    _ | Just (fn, s) <- knownMap info name args ->
      do  vals <- atoms info [s]
          return ("fmn_us_map_fn(" ++ fn ++ concatMap (", " ++) vals ++ ")")
    _ ->
      do  vals <- atoms info args
          case (name, vals) of
            ("elm/core:Basics.add", [a, b]) -> arith "FMN_ADD64" "+" a b
            ("elm/core:Basics.sub", [a, b]) -> arith "FMN_SUB64" "-" a b
            ("elm/core:Basics.mul", [a, b]) -> arith "FMN_MUL64" "*" a b
            ("elm/core:Basics.mulRound53", [a, b]) -> arith "FMN_MUL53" "*" a b
            ("elm/parser:Parser.Advanced.isSubString", [small, off, row, col, big]) ->
              do  needClass info cls
                  r <- fresh "pr"; c <- fresh "pc"; o <- fresh "po"
                  emit ("int64_t " ++ r ++ " = " ++ row ++ ", " ++ c ++ " = " ++ col ++ ";")
                  emit ("int64_t " ++ o ++ " = fmn_pk_is_sub(" ++ small ++ ", " ++ off ++ ", &" ++ r ++ ", &" ++ c ++ ", " ++ big ++ ");")
                  return ("(" ++ classType cls ++ "){ " ++ o ++ ", " ++ r ++ ", " ++ c ++ " }")
            ("elm/parser:Parser.Advanced.findSubString", [small, off, row, col, big]) ->
              do  needClass info cls
                  r <- fresh "pr"; c <- fresh "pc"; o <- fresh "po"
                  emit ("int64_t " ++ r ++ " = " ++ row ++ ", " ++ c ++ " = " ++ col ++ ";")
                  emit ("int64_t " ++ o ++ " = fmn_pk_find(" ++ small ++ ", " ++ off ++ ", &" ++ r ++ ", &" ++ c ++ ", " ++ big ++ ");")
                  return ("(" ++ classType cls ++ "){ " ++ o ++ ", " ++ r ++ ", " ++ c ++ " }")
            ("elm/parser:Parser.Advanced.isSubChar", [p, off, s]) -> return ("fmn_pk_is_sub_char(" ++ p ++ ", " ++ off ++ ", " ++ s ++ ")")
            ("elm/parser:Parser.Advanced.isAsciiCode", [code, off, s]) -> return ("fmn_pk_is_ascii(" ++ code ++ ", " ++ off ++ ", " ++ s ++ ")")
            ("elm/parser:Parser.Advanced.chompBase10", [off, s]) -> return ("fmn_pk_chomp10(" ++ off ++ ", " ++ s ++ ")")
            ("elm/parser:Parser.Advanced.consumeBase", [base, off, s]) ->
              do  needClass info cls
                  t <- fresh "pt"; o <- fresh "po"
                  emit ("int64_t " ++ t ++ " = 0;")
                  emit ("int64_t " ++ o ++ " = fmn_pk_consume(" ++ base ++ ", " ++ off ++ ", " ++ s ++ ", &" ++ t ++ ");")
                  return ("(" ++ classType cls ++ "){ " ++ o ++ ", " ++ t ++ " }")
            ("elm/parser:Parser.Advanced.consumeBase16", [off, s]) ->
              do  needClass info cls
                  t <- fresh "pt"; o <- fresh "po"
                  emit ("int64_t " ++ t ++ " = 0;")
                  emit ("int64_t " ++ o ++ " = fmn_pk_consume16(" ++ off ++ ", " ++ s ++ ", &" ++ t ++ ");")
                  return ("(" ++ classType cls ++ "){ " ++ o ++ ", " ++ t ++ " }")
            ("elm/core:Debug.todo", [msg]) ->
              do  t <- fresh "todo"
                  emit (classType cls ++ " " ++ t ++ " = {0};")
                  emit ("fmn_todo(" ++ msg ++ ");")
                  return t
            -- STR-4 (runtime/fmn_strgrow.h): the kernels of the Rc pass that consume an operand
            ("firmiana:String.appendL", [a, b]) -> return ("fmn_str_append_l(" ++ a ++ ", " ++ b ++ ")")
            ("firmiana:String.appendR", [a, b]) -> return ("fmn_str_append_r(" ++ a ++ ", " ++ b ++ ")")
            ("firmiana:String.appendLR", [a, b]) -> return ("fmn_str_append_lr(" ++ a ++ ", " ++ b ++ ")")
            ("firmiana:String.joinR", [sep, l]) -> return ("fmn_us_join_r(" ++ sep ++ ", " ++ l ++ ")")
            ("elm/core:String.append", [a, b]) -> return ("fmn_str_append(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:String.contains", [a, b]) -> return ("fmn_us_contains(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:String.startsWith", [a, b]) -> return ("fmn_us_starts_with(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:String.endsWith", [a, b]) -> return ("fmn_us_ends_with(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:String.indices", [a, b]) -> return ("fmn_us_indexes(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:String.indexes", [a, b]) -> return ("fmn_us_indexes(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:String.split", [a, b]) -> return ("fmn_us_split(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:String.lines", [a]) -> return ("fmn_us_lines(" ++ a ++ ")")
            ("elm/core:String.reverse", [a]) -> return ("fmn_us_reverse(" ++ a ++ ")")
            ("elm/core:String.trim", [a]) -> return ("fmn_us_trim(" ++ a ++ ")")
            ("elm/core:String.trimLeft", [a]) -> return ("fmn_us_trim_left(" ++ a ++ ")")
            ("elm/core:String.trimRight", [a]) -> return ("fmn_us_trim_right(" ++ a ++ ")")
            ("elm/core:String.filter", [f, s]) -> return ("fmn_us_filter(" ++ f ++ ", " ++ s ++ ")")
            ("elm/core:String.any", [f, s]) -> return ("fmn_us_any(" ++ f ++ ", " ++ s ++ ")")
            ("elm/core:String.all", [f, s]) -> return ("fmn_us_all(" ++ f ++ ", " ++ s ++ ")")
            ("elm/core:Char.fromCode", [n]) -> return ("fmn_us_from_code(" ++ n ++ ")")
            ("elm/core:Char.toLocaleUpper", [c]) -> return ("fmn_us_cupper(" ++ c ++ ")")
            ("elm/core:Char.toLocaleLower", [c]) -> return ("fmn_us_clower(" ++ c ++ ")")
            ("elm/core:String.toInt", [s]) -> maybeOf CI64 (\ok -> do { v <- fresh "iv"; emit ("int64_t " ++ v ++ " = 0;"); emit ("uint8_t " ++ ok ++ " = (uint8_t)fmn_us_to_int(" ++ s ++ ", &" ++ v ++ ");"); return v })
            ("elm/core:String.toFloat", [s]) -> maybeOf CF64 (\ok -> do { v <- fresh "fv"; emit ("double " ++ v ++ " = 0;"); emit ("uint8_t " ++ ok ++ " = (uint8_t)fmn_us_to_float(" ++ s ++ ", &" ++ v ++ ");"); return v })
            ("elm/core:String.uncons", [s]) ->
              do  let tupleC = CStruct [CU32, CRef]
                  needClass info tupleC
                  maybeOf CRef (\ok ->
                    do  c <- fresh "uc"; r <- fresh "ur"; v <- fresh "uv"
                        emit ("uint32_t " ++ c ++ " = 0;")
                        emit ("fmn_ref " ++ r ++ " = NULL;")
                        emit ("uint8_t " ++ ok ++ " = (uint8_t)fmn_us_uncons(" ++ s ++ ", &" ++ c ++ ", &" ++ r ++ ");")
                        emit ("fmn_ref " ++ v ++ " = NULL;")
                        emit ("if (" ++ ok ++ ") {")
                        indented (do { b <- adapt tupleC CRef ("(" ++ classType tupleC ++ "){ " ++ c ++ ", " ++ r ++ " }"); emit (v ++ " = " ++ b ++ ";") })
                        emit "}"
                        return v)
            ("elm/core:String.length", [a]) -> return ("fmn_us_length(" ++ a ++ ")")
            ("elm/core:String.slice", [a, b, s]) -> return ("fmn_us_slice(" ++ a ++ ", " ++ b ++ ", " ++ s ++ ")")
            ("elm/core:String.cons", [c, s]) -> return ("fmn_us_cons(" ++ c ++ ", " ++ s ++ ")")
            ("elm/core:String.join", [sep, l]) -> return ("fmn_us_join(" ++ sep ++ ", " ++ l ++ ")")
            ("elm/core:String.words", [s]) -> return ("fmn_us_words(" ++ s ++ ")")
            ("elm/core:String.toUpper", [s]) -> return ("fmn_us_upper(" ++ s ++ ")")
            -- WEB-misc: elm/url (runtime/fmn_url.h); percentDecode gives NULL where decodeURIComponent throws
            ("elm/url:Url.percentEncode", [s]) -> return ("fmn_url_encode(" ++ s ++ ")")
            ("elm/url:Url.percentDecode", [s]) -> maybeOf CRef (\ok -> do { v <- fresh "ud"; emit ("fmn_ref " ++ v ++ " = fmn_url_decode(" ++ s ++ ");"); emit ("uint8_t " ++ ok ++ " = " ++ v ++ " != NULL;"); return v })
            ("elm/core:String.toLower", [s]) -> return ("fmn_us_lower(" ++ s ++ ")")
            ("elm/core:String.map", [f, s]) -> return ("fmn_us_map(" ++ f ++ ", " ++ s ++ ")")
            ("elm/core:Char.toUpper", [c]) -> return ("fmn_us_cupper(" ++ c ++ ")")
            ("elm/core:Char.toLower", [c]) -> return ("fmn_us_clower(" ++ c ++ ")")
            ("elm/core:String.fromList", [l]) -> return ("fmn_us_from_list(" ++ l ++ ")")
            ("elm/core:Char.toCode", [c]) -> return ("((int64_t)" ++ c ++ ")")
            ("elm/core:Basics.toFloat", [a]) -> return ("((double)" ++ a ++ ")")
            ("elm/core:Basics.round", [a]) -> return ("fmn_round(" ++ a ++ ")")
            ("elm/core:Basics.floor", [a]) -> return ("fmn_floor(" ++ a ++ ")")
            ("elm/core:Basics.ceiling", [a]) -> return ("fmn_ceiling(" ++ a ++ ")")
            ("elm/core:Basics.truncate", [a]) -> return ("fmn_truncate(" ++ a ++ ")")
            -- the functions of V8 (fdlibm, runtime/fmn_fdlibm.h, decision L18): the digits equal node's
            ("elm/core:Basics.sqrt", [a]) -> return ("sqrt(" ++ a ++ ")")
            ("elm/core:Basics.logBase", [b, a]) -> return ("fmn_fd_logbase(" ++ b ++ ", " ++ a ++ ")")
            ("elm/core:Basics.log", [a]) -> return ("fmn_fd_log(" ++ a ++ ")")
            ("elm/core:Basics.sin", [a]) -> return ("fmn_fd_sin(" ++ a ++ ")")
            ("elm/core:Basics.cos", [a]) -> return ("fmn_fd_cos(" ++ a ++ ")")
            ("elm/core:Basics.tan", [a]) -> return ("fmn_fd_tan(" ++ a ++ ")")
            ("elm/core:Basics.asin", [a]) -> return ("fmn_fd_asin(" ++ a ++ ")")
            ("elm/core:Basics.acos", [a]) -> return ("fmn_fd_acos(" ++ a ++ ")")
            ("elm/core:Basics.atan", [a]) -> return ("fmn_fd_atan(" ++ a ++ ")")
            ("elm/core:Basics.atan2", [a, b]) -> return ("fmn_fd_atan2(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:Basics.isNaN", [a]) -> return ("(uint8_t)(" ++ a ++ " != " ++ a ++ ")")
            ("elm/core:Basics.isInfinite", [a]) -> return ("(uint8_t)(isinf(" ++ a ++ ") != 0)")
            ("elm/core:Basics.xor", [a, b]) -> return ("(uint8_t)(" ++ a ++ " != " ++ b ++ ")")
            ("elm/core:Basics.fdiv", [a, b]) -> return ("(" ++ a ++ " / " ++ b ++ ")")
            ("elm/core:Basics.idiv", [a, b]) -> return ("fmn_idiv(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:Basics.pow", [a, b]) ->
              case numberOf key of
                NInt -> return ("fmn_ipow(" ++ a ++ ", " ++ b ++ ")")
                NFloat -> return ("fmn_fd_pow(" ++ a ++ ", " ++ b ++ ")")
                NOther t -> unsupported ("^ at " ++ t)
            ("elm/core:Basics.modBy", [m, x]) -> return ("fmn_modby(" ++ m ++ ", " ++ x ++ ")")
            ("elm/core:Basics.remainderBy", [m, x]) -> return ("fmn_remby(" ++ m ++ ", " ++ x ++ ")")
            ("elm/core:Basics.negate", [a]) ->
              case numberOf key of
                NInt -> return ("FMN_NEG64(" ++ a ++ ")")
                NFloat -> return ("(-" ++ a ++ ")")
                NOther t -> unsupported ("negate at " ++ t)
            ("elm/core:Basics.gt", [a, b]) -> compare' ">" "fmn_f_gt" a b
            ("elm/core:Basics.ge", [a, b]) -> compare' ">=" "fmn_f_ge" a b
            ("elm/core:Basics.lt", [a, b]) -> compare' "<" "fmn_f_lt" a b
            ("elm/core:Basics.le", [a, b]) -> compare' "<=" "fmn_f_le" a b
            ("elm/core:Basics.eq", [a, b]) -> equality False a b
            ("elm/core:Basics.neq", [a, b]) -> equality True a b
            ("elm/core:Basics.not", [a]) -> return ("(!" ++ a ++ ")")
            -- Order: LT 0, EQ 1, GT 2 (a NaN compares as GT, as Elm's kernel does)
            ("elm/core:Basics.compare", [a, b]) ->
              case numberOf key of
                NInt -> return ("(" ++ a ++ " < " ++ b ++ " ? 0 : " ++ a ++ " == " ++ b ++ " ? 1 : 2)")
                NFloat -> return ("(fmn_f_cmp(" ++ a ++ ", " ++ b ++ ") + 1)")
                NOther _ ->
                  do  c <- cmpOfKey a b
                      t <- fresh "c"
                      emit ("int " ++ t ++ " = " ++ c ++ ";")
                      return ("(" ++ t ++ " < 0 ? 0 : " ++ t ++ " == 0 ? 1 : 2)")
            -- Bitwise exactly as Elm (32 bit, shift count & 31, shiftRightZfBy unsigned); Bitwise64 (name provisional) on 64 bit, count & 63
            ("elm/core:Bitwise.and", [a, b]) -> return ("fmn_bw_and(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:Bitwise.or", [a, b]) -> return ("fmn_bw_or(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:Bitwise.xor", [a, b]) -> return ("fmn_bw_xor(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:Bitwise.complement", [a]) -> return ("fmn_bw_not(" ++ a ++ ")")
            ("elm/core:Bitwise.shiftLeftBy", [n, a]) -> return ("fmn_bw_shl(" ++ n ++ ", " ++ a ++ ")")
            ("elm/core:Bitwise.shiftRightBy", [n, a]) -> return ("fmn_bw_shr(" ++ n ++ ", " ++ a ++ ")")
            ("elm/core:Bitwise.shiftRightZfBy", [n, a]) -> return ("fmn_bw_shrz(" ++ n ++ ", " ++ a ++ ")")
            ("elm/core:Bitwise64.and", [a, b]) -> return ("fmn_bw64_and(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:Bitwise64.or", [a, b]) -> return ("fmn_bw64_or(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:Bitwise64.xor", [a, b]) -> return ("fmn_bw64_xor(" ++ a ++ ", " ++ b ++ ")")
            ("elm/core:Bitwise64.complement", [a]) -> return ("fmn_bw64_not(" ++ a ++ ")")
            ("elm/core:Bitwise64.shiftLeftBy", [n, a]) -> return ("fmn_bw64_shl(" ++ n ++ ", " ++ a ++ ")")
            ("elm/core:Bitwise64.shiftRightBy", [n, a]) -> return ("fmn_bw64_shr(" ++ n ++ ", " ++ a ++ ")")
            ("elm/core:Bitwise64.shiftRightZfBy", [n, a]) -> return ("fmn_bw64_shrz(" ++ n ++ ", " ++ a ++ ")")
            ("elm/core:Basics.append", [a, b]) ->
              case key of
                Key [ByApp AStr] -> return ("fmn_str_append(" ++ a ++ ", " ++ b ++ ")")
                Key [ByApp (AList c)] -> do { h <- helper (HApp (boxedClass c)); needObj [boxedClass c, CRef]; return (h ++ "(" ++ a ++ ", " ++ b ++ ")") }
                _ -> unsupported "++ at this key"
            -- (A4b) the structural hash at the key's exact type (Firmiana.Mono.Derived)
            (k, [a]) | k == Derived.hashKernelId, Key [ByType t] <- key ->
              do  h <- hashExpr info t a
                  return ("(int64_t)" ++ h)
            ("elm/core:String.fromInt", [a]) -> return ("fmn_str_from_int(" ++ a ++ ")")
            ("elm/core:String.fromFloat", [a]) -> return ("fmn_str_from_float(" ++ a ++ ")")
            ("elm/core:Debug.log", [tag, v]) -> debugLog tag v
            ("firmiana:Debug.hush", [n]) -> return ("fmn_hushed += " ++ n)      -- ONCE-c (Firmiana.Mono.Once)
            ("elm/core:Debug.toString", [v]) | Key [ByType t] <- key ->
              do  sb <- fresh "sb"
                  emit ("fmn_sb " ++ sb ++ ";")
                  emit ("fmn_sb_init(&" ++ sb ++ ");")
                  showStmt info t ("&" ++ sb) v
                  s <- fresh "s"
                  emit ("fmn_ref " ++ s ++ " = fmn_sb_str(&" ++ sb ++ ");")
                  return s
            _ -> unsupported ("the kernel function " ++ name ++ " (with " ++ show (length args) ++ " arguments)")
  where
    unsupported what = failWith (what ++ " is not supported by the C generator yet")
    unsupported' = unsupported

    -- a `Maybe` of a value of class c (Just is constructor 0, Nothing 1); `make` emits the statements that compute the
    -- flag (the name it is given) and the value
    maybeOf c make =
      do  ok <- fresh "ok"
          t <- fresh "m"
          v <- make ok
          needObj [c]
          emit ("fmn_ref " ++ t ++ ";")
          emit ("if (" ++ ok ++ ") {")
          indented (do { o <- allocObj [c] 0 [v]; emit (t ++ " = " ++ o ++ ";") })
          emit "} else {"
          indented (do { o <- allocObj [] 1 []; emit (t ++ " = " ++ o ++ ";") })
          emit "}"
          return t

    arith intMacro op a b =
      case numberOf key of
        NInt -> return (intMacro ++ "(" ++ a ++ ", " ++ b ++ ")")
        NFloat -> return ("(" ++ a ++ " " ++ op ++ " " ++ b ++ ")")
        NOther t -> unsupported (op ++ " at " ++ t)

    compare' op floatFn a b =
      case numberOf key of
        NInt -> return ("(" ++ a ++ " " ++ op ++ " " ++ b ++ ")")
        -- Elm's JavaScript uses the operator itself when an operand is a literal, and `_Utils_cmp` otherwise: the two
        -- differ for a NaN (`nan > 1` is False, `nan > x` is True)
        NFloat | any isNumLit args -> return ("(" ++ a ++ " " ++ op ++ " " ++ b ++ ")")
               | otherwise -> return (floatFn ++ "(" ++ a ++ ", " ++ b ++ ")")
        NOther _ -> do { c <- cmpOfKey a b; return ("(" ++ c ++ " " ++ op ++ " 0)") }

    -- the sign of the comparison of two values of the exact type of the key (Elm's `_Utils_cmp`)
    cmpOfKey a b =
      case key of
        Key [ByType t] -> cmpExpr info t a b
        _ -> unsupported' "comparison at this key"

    equality neg a b =
      case key of
        -- SMALL-2: a comparison with a literal may stay plain, any other of two Floats is fmn_f_eq (fmn_num.h)
        Key [ByType (TyCon "elm/core:Basics.Float" [])] | any isNumLit args -> return ("(" ++ a ++ (if neg then " != " else " == ") ++ b ++ ")")
        Key [ByType t] -> do { e <- eqExpr info t a b; return (if neg then "(!" ++ e ++ ")" else e) }
        _ -> unsupported' "equality at this key"

    shortCircuit a b isAnd =
      do  t <- fresh "t"
          a' <- genExpr info a
          emit ("uint8_t " ++ t ++ " = " ++ a' ++ ";")
          emit ("if (" ++ (if isAnd then "" else "!") ++ t ++ ") {")
          indented (genExpr info b >>= \b' -> emit (t ++ " = " ++ b' ++ ";"))
          emit "}"
          return t

    debugLog tag v =
      case key of
        Key [ByType TyUnit] ->
          do  emit ("fmn_log_unit(" ++ tag ++ ");")
              return v
        Key [ByType (TyCon n [])] | Just shown <- lookup n shows' ->
          do  t <- fresh "l"
              emit (classType cls ++ " " ++ t ++ " = " ++ v ++ ";")
              sh <- fresh "sh"
              emit ("fmn_ref " ++ sh ++ " = " ++ shown t ++ ";")
              emit ("fmn_log(" ++ tag ++ ", " ++ sh ++ ");")
              dropIfRc sh
              return t
        Key [ByType t] ->
          do  sb <- fresh "sb"
              emit ("fmn_sb " ++ sb ++ ";")
              emit ("fmn_sb_init(&" ++ sb ++ ");")
              showStmt info t ("&" ++ sb) v
              s <- fresh "s"
              emit ("fmn_ref " ++ s ++ " = fmn_sb_str(&" ++ sb ++ ");")
              emit ("fmn_log(" ++ tag ++ ", " ++ s ++ ");")
              dropIfRc s
              return v
        _ -> unsupported "Debug.log at this key"
    dropIfRc x = do { rcMode <- gets gRc; when rcMode (emit ("fmn_drop(" ++ x ++ ");")) }
    shows' =
      [ ("elm/core:Basics.Int", \t -> "fmn_str_from_int(" ++ t ++ ")")
      , ("elm/core:Basics.Float", \t -> "fmn_str_from_float(" ++ t ++ ")")
      , ("elm/core:String.String", \t -> "fmn_show_string(" ++ t ++ ")")
      ]
