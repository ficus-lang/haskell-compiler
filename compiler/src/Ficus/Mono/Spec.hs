{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Ficus.Mono.Spec
  ( specialize
  , keyLimit
  , limitMessage
  , classOfM
  , boxed
  )
  where


-- Ficus, stage (iii) slice 1: the specializer (docs/STAGE3-PLAN.md sections 1 to 3).
--
-- Starting from `main`, a work list of clones (definition, key) is processed. The body of a clone is
-- walked with the Canonical tree and the recorded types of its module; at every use of a name the
-- scheme of the callee is matched against the type at the use (`matchT`, the substitution of the dump),
-- composed with the environment of the current clone, and turned into a key for the callee:
--
--   number, comparable, compappend, equatable / printed (marks)  -> the exact type (ByType)
--   appendable                                                    -> string or list of an element class (ByApp)
--   any other                                                     -> the class of the instance (ByClass)
--   row (also a custom type's row parameter: RP5)                 -> the layout of the use's fields (ByLayout)
--
-- Local functions are lifted: each (definition, owner clone, key) is a clone of its own; the captured
-- variables are found by `Generate.C`. Kernel callees (Ficus.Mono.Kernel) stay `MKernel`.
-- Supported in this slice: the monomorphic subset of fib, `Platform.worker` with its `init` lambda,
-- `Debug.log`, number clones, local functions and self recursion. Anything else is reported by name.


import Control.Monad (forM, when)
import Control.Monad.State.Strict (execState, get, gets, modify', put)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Sequence as Seq
import qualified Data.Set as Set
import qualified Ficus.Mono.CliProgram as CliProgram
import qualified Ficus.Mono.BrowserProgram as Browser
import qualified Ficus.Mono.VDom as VDom
import qualified Ficus.Mono.WrapperMain as WrapperMain
import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import Ficus.Mono.Class
import Ficus.Mono.Ir
import Ficus.Mono.Effects (Manager(..), managerKernelId)
import qualified Ficus.Mono.Sized as Sized
import Ficus.Mono.Overlay (vectorMarker, vectorTypeName)
import Ficus.Mono.Concurrent (concOn, concTypeNames)
import Ficus.Mono.Marks (Marks)
import qualified Ficus.Mono.Marks as Marks
import qualified Ficus.Mono.Derived as Derived
import Ficus.Mono.Modules
import qualified Reporting.Annotation as A
import Type.Dump (Ctx(..), canonVars, defIdOf, defKeyOf, kindList, moduleChars)
import Type.Readout

import Ficus.Mono.Spec.Base (keyLimit, limitMessage, CKey(..), Src(..), S(..), SM, SEnv(..), report, freshId, defNameChars, Ref(..))
import Ficus.Mono.Spec.Types (classOfM, boxed)
import Ficus.Mono.Spec.Keys (requestRoot, requestRootKey, ordered, requestClone, param)
import Ficus.Mono.Spec.Externs (externDeclErrors)
import Ficus.Mono.Spec.Resolve (resolve)
import Ficus.Mono.Spec.Expr (drain, wrapParams, specExpr, isVarLike, appliedFn)



-- ENTRY


-- | the program reachable from the `main` of the project, or the messages
specialize :: [ModuleData] -> Marks -> Maybe (Either [String] MProgram)
specialize modules marks =
  case [ (m, d) | m <- modules, mmProject m, d <- mmDefs m, defNameChars d == "main" ] of
    [] -> Nothing
    (m, d) : _ ->
      Just $
      let
        tops = Map.fromList [ (defIdOf (mmCtx m') (defKeyOf d'), Src (mmCtx m') d' Map.empty Map.empty Nothing Map.empty) | m' <- modules, d' <- mmDefs m' ]
        -- V1: the module `Vector` of the overlay declares the built-in vector as a type with one constructor (`vectorMarker`) that is
        -- never built: a reference class, not an enumeration. A module `Vector` of the project does not have it and is ordinary code
        vecOn = or [ n == vectorTypeName && [ c | (c, _, _) <- usCtors u ] == [vectorMarker] | m' <- modules, (n, u) <- mmUnions m' ]
        -- T1a: the handle types of the Concurrent overlay likewise (Ficus.Mono.Concurrent)
        allUnions = Map.fromList (concatMap mmUnions modules)
        concTys = if concOn (\u -> [ c | (c, _, _) <- usCtors u ]) allUnions then concTypeNames else []
        builtin = (if vecOn then Map.insert vectorTypeName False else id) . (\e -> foldr (\t -> Map.insert t False) e concTys)
        unions0 = foldr (Map.adjust (\u -> u { usEnum = False })) ((if vecOn then Map.adjust (\u -> u { usEnum = False }) vectorTypeName else id) allUnions) concTys
        -- SIZED: the sized integers and Float32 of the overlay are scalars (their union is not an enumeration)
        unions = foldr (Map.adjust (\u -> u { usEnum = False })) unions0 [ Sized.typeId sz | sz <- Sized.allSized, Map.member ("sized:" ++ Sized.typeId sz) (Sized.sizedEnums unions0) ]
        enums = Map.union (Sized.sizedEnums unions0) (builtin (Map.fromList (concatMap mmEnums modules)))
        managers = Map.fromList [ (mgHome mg, mg) | m' <- modules, Just mg <- [mmManager m'] ]
        ports = Map.fromList (concatMap mmPorts modules)
        start = S 0 Map.empty Map.empty Seq.empty Map.empty [] marks tops enums Set.empty Map.empty Map.empty vecOn unions managers Set.empty Set.empty Nothing Nothing ports Map.empty Set.empty Set.empty []
        mainId = defIdOf (mmCtx m) (defKeyOf d)
        -- DOM-a: `main : Html msg`, Elm's static program (Ficus.Mono.VDom)
        staticView =
          case Map.lookup (defKeyOf d) (_defs (_typed (mmCtx m))) of
            Just t | TCon h n _ <- dealiasT t -> VDom.isStaticViewType (moduleChars h) (N.toChars (T.nameToName n))
            _ -> False
        dealiasT t = case t of { TAlias _ _ _ real -> dealiasT real; _ -> t }
        -- its `msg` is free: a reference class; a marked one (`==` on a type holding `msg`) is keyed by the exact type `ref`,
        -- as keyForM keys a variable without a type
        mainKey =
          case Map.lookup (defKeyOf d) (_defs (_typed (mmCtx m))) of
            Just t | staticView ->
              Key [ if Set.null (Marks.marksOf marks mainId i) then ByClass CRef else ByType (TyCon "ref" []) | (_, i) <- canonVars t ]
            _ -> Key []
        -- E1 step 2: the effect managers the program reaches are cloned after everything else (their clones get the last ids)
        -- E1 step 3: update and subscriptions likewise (workerPhase), before the managers their bodies can reach
        -- IO-a: `main = Cli.program f t` becomes the worker of `Cli.program` (Ficus.Mono.CliProgram) before those phases
        final0 = execState (requestRootKey mainId mainKey >>= \r0 -> drain >> unfoldWrapperMain r0 >>= \plan -> captureBrowser r0 >>= \cap -> unfoldCliMain r0 >> unfoldStaticMain staticView r0 >> workerPhase mainId >> substBrowser r0 cap >> substWrapper plan >> managerPhase mainId >> return r0) start
        root = Map.lookup (CKey mainId Nothing mainKey) (sClones final0)
        -- SIZED: a literal out of range is an error also in a definition that `main` does not reach: when a sized type is in the
        -- program, the other definitions of the project are specialized too (their clones are dropped, only these reports are kept)
        final =
          if Map.null (Sized.sizedEnums unions0) then final0
          else
            let ids = [ i | m' <- modules, mmProject m', d' <- mmDefs m', let i = defIdOf (mmCtx m') (defKeyOf d')
                          , not (Map.member (CKey i Nothing (Key [])) (sClones final0)) ]
                extra = execState (mapM_ (\i -> requestRoot i >> drain) ids) final0
                rangeErrs = [ e | e <- reverse (sErrors extra), "@@ INTEGER OUT OF RANGE" `List.isPrefixOf` e, e `notElem` sErrors final0 ]
            in final0 { sErrors = reverse rangeErrs ++ sErrors final0 }
      in
      -- DOM-b: Cli and FileSystem are refused in a browser program (Ficus.Mono.BrowserProgram.refusals)
      -- DOM-c: a function of the program's own that wraps Browser.sandbox or Browser.element (Ficus.Mono.BrowserProgram.wrapperErrors)
      let browserErrs = maybe [] (\r -> Browser.refusals (`Map.member` sTops final) (sDone final) r ++ Browser.wrapperErrors (sDone final) r) root in
      case (externDeclErrors modules ++ [ e | e <- reverse (sErrors final), e `notElem` externDeclErrors modules ] ++ browserErrs, root) of
        ([], Just r) -> Right (MProgram (ordered (sDone final) (Map.elems (sMemberTable final)) r) (Just r) unions (sMemberTable final)
                                       (sDerived final) (ownMembers unions tops))
        ([], Nothing) -> Left [ "internal: main was not requested" ]
        (errs, _) -> Left errs


-- | COMPAT-a A (Ficus.Mono.WrapperMain): a worker call reached through functions of the program or of a package
unfoldWrapperMain :: CloneId -> SM (Maybe WrapperMain.Plan)
unfoldWrapperMain root =
  do  st <- get
      case WrapperMain.unfold root (sNext st) (sDone st) of
        Nothing -> return Nothing
        Just (plan, next, done') -> do { put st { sNext = next, sDone = done' }; return (Just plan) }


substWrapper :: Maybe WrapperMain.Plan -> SM ()
substWrapper plan =
  modify' (\st -> st { sDone = WrapperMain.finish plan (sDone st) })


-- | IO-a (docs/IO-DESIGN.md IO-D1): `main` applied to a function whose body is a Platform.worker gets that worker (Ficus.Mono.CliProgram)
unfoldCliMain :: CloneId -> SM ()
unfoldCliMain root =
  do  done <- gets sDone
      case CliProgram.unfoldMain root done of
        Left msg -> report msg
        Right done' -> modify' (\st -> st { sDone = done' })


-- | DOM-b (Ficus.Mono.BrowserProgram): `main = Browser.sandbox r` (or element) applies an overlay function whose body is the
-- worker call; its parameter is captured before CliProgram.unfoldMain, and put into the clones workerPhase makes inside it after
captureBrowser :: CloneId -> SM Browser.Captured
captureBrowser root =
  do  pending <- gets sWorkerFields
      done <- gets sDone
      let browser = case pending of { Just (_, _, _, _ : _) -> True; _ -> False }
      return (Browser.capture browser root done)


substBrowser :: CloneId -> Browser.Captured -> SM ()
substBrowser root cap =
  modify' (\st -> st { sDone = Browser.substLifted root cap (sDone st) })


-- | DOM-a (docs/DOM-DESIGN.md): `main : Html msg` becomes `staticView main$view` (Ficus.Mono.VDom), before the worker phase
unfoldStaticMain :: Bool -> CloneId -> SM ()
unfoldStaticMain isView root =
  when isView $
    do  v <- freshId
        modify' (\st -> st { sDone = VDom.unfoldStaticView root v (sDone st) })


-- | (A4b) the (member, type id) of the written `eq`, `compare` and `hash` members of the program (not the derived ones): the C
-- generator refuses to reach such a type in its structural code without the member's clone (A3b review A1)
ownMembers :: Map.Map String UnionShape -> Map.Map String Src -> Set.Set (String, String)
ownMembers unions tops =
  Set.fromList
    [ (member, tid)
    | (cid, src) <- Map.toList tops
    , Just (tid, member) <- [splitMember cid]
    , member `elem` ["eq", "compare", "hash"]
    , not (Derived.isDerivedStub (srcDef src))
    , Sized.sizedEnabled unions tid == Nothing      -- the sized types are scalars of the structural code
    ]
  where
    splitMember cid =
      case breakOn "$$" cid of
        Just (tid, member) | not (null tid), not (null member), '$' `notElem` member -> Just (tid, member)
        _ -> Nothing
    breakOn pat str =
      case str of
        [] -> Nothing
        _ | pat `List.isPrefixOf` str -> Just ("", drop (length pat) str)
        c : rest -> fmap (\(a, b) -> (c : a, b)) (breakOn pat rest)


-- E1 STEP 3: THE PROGRAM'S UPDATE AND SUBSCRIPTIONS (docs/EFFECTS-DESIGN.md D-fx-3 amended)


-- | `update` and `subscriptions` of the worker become clones that the typed stepper of the C generator calls directly (the model as a
-- struct by value, never through a closure). They are appended to `main`'s worker call after `init`: `worker init update subscriptions`
-- (then the managers of step 2). Done after the first drain, so the clones of the rest of the program keep their ids (and names).
workerPhase :: String -> SM ()
workerPhase mainId =
  do  pending <- gets sWorkerFields
      case pending of
        Nothing -> return ()
        Just (se, u, sb, view) ->
          do  uc <- workerFn se "update" 2 u
              sc <- workerFn se "subscriptions" 1 sb
              -- DOM-b: a browser program's view, named by the kernel Browser.browserViewId (Ficus.Mono.BrowserProgram); DOM-d: and an
              -- application's two URL functions, each by its kernel
              vcall <- mapM (\(k, v) -> do  vc <- workerFn se (Browser.extraFieldName k) 1 v
                                            return (MExpr CRef (MCall (MExpr CRef (MKernel k (Key []))) [MExpr CRef (MGlobal vc)])))
                            view
              drain
              clones <- gets sClones
              case Map.lookup (CKey mainId Nothing (Key [])) clones of
                Just r -> modify' (\st -> st { sDone = Map.adjust (appendWorkerArgs ([MExpr CRef (MGlobal uc), MExpr CRef (MGlobal sc)] ++ vcall)) r (sDone st) })
                Nothing -> return ()


-- | a field of the worker as a function clone of `arity` parameters: a lambda of that many parameters is a clone of its own (like
-- `init`); a top level function of that arity is its clone; anything else (`always Sub.none`, a lambda that returns a lambda) is a
-- clone that applies the value (a closure call, so the model goes through the word ABI: correct, without the D-fx-3 guarantee)
workerFn :: SEnv -> String -> Int -> Can.Expr -> SM CloneId
workerFn se name arity fieldExpr@(A.At region e) =
  case e of
    Can.Lambda pats body | length pats == arity ->
      do  fid <- freshId
          let se' = se { seClone = fid }
          ps <- forM (zip [0 :: Int ..] pats) (param se')
          body0 <- specExpr se' body
          body' <- wrapParams se' (zip pats ps) body0
          modify' (\st -> st { sDone = Map.insert fid (MDef fid name (Key []) Function ps (mRep body') (Just body') Nothing [] (Just (seClone se)) [] [] Nothing False) (sDone st) })
          return fid
    _ | isVarLike e ->
          do  ref <- resolve se region e
              case ref of
                RClone c n False | n == arity -> return c
                _ -> appliedFn se name arity fieldExpr
    _ -> appliedFn se name arity fieldExpr



-- E1 STEP 2: EFFECT MANAGERS (Ficus.Mono.Effects)


-- | after the program is specialized: the managers whose leaves it uses are cloned (init, onEffects, onSelfMsg at the program's
-- `msg` class, cmdMap/subMap at every map pair), which can reach new leaves and map pairs, until nothing changes; then the table is
-- appended to the arguments of `main`'s worker call
managerPhase :: String -> SM ()
managerPhase mainId =
  do  appMsg <- gets sAppMsg
      case appMsg of
        Nothing -> return ()
        Just msgC -> loop msgC Nothing
  where
    loop msgC seen =
      do  homes <- gets sLeafHomes
          pairs <- gets sMapPairs
          if seen == Just (homes, pairs)
            then
              do  entries <- mapM (requestManager msgC pairs) (Set.toList homes)
                  clones <- gets sClones
                  case Map.lookup (CKey mainId Nothing (Key [])) clones of
                    Just r | not (null entries) -> modify' (\st -> st { sDone = Map.adjust (appendWorkerArgs entries) r (sDone st) })
                    _ -> return ()
            else
              do  mapM_ (requestManager msgC pairs) (Set.toList homes)
                  drain
                  loop msgC (Just (homes, pairs))


-- | the arguments added to `main`'s worker call (E1: managers in step 2, update and subscriptions in step 3)
appendWorkerArgs :: [MExpr] -> MDef -> MDef
appendWorkerArgs extra d =
  d { mdBody = fmap (\b -> case b of { MExpr c (MCall f args) -> MExpr c (MCall f (args ++ extra)); _ -> b }) (mdBody d) }


-- | the clones of one manager and its table entry `managerKernelId home (init, onEffects, onSelfMsg, cmdMaps.., subMaps..)`
requestManager :: Class -> Set.Set (Bool, Class, Class) -> String -> SM MExpr
requestManager msgC pairs home =
  do  mgrs <- gets sManagers
      let mg = Map.lookup home mgrs
      core <- mapM (\n -> managerClone (home ++ "." ++ n) (const (Just msgC))) ["init", "onEffects", "onSelfMsg"]
      cmdMaps <- if maybe True (\m -> mgCmd m == Nothing) mg then return [] else mapM (mapClone "cmdMap") [ (a, b) | (True, a, b) <- Set.toList pairs ]
      subMaps <- if maybe True (\m -> mgSub m == Nothing) mg then return [] else mapM (mapClone "subMap") [ (a, b) | (False, a, b) <- Set.toList pairs ]
      -- E2: the entry starts with two flags, whether the manager has commands and subscriptions (the arity of its onEffects)
      let flag b = MExpr CI64 (MLit (LInt (if b then 1 else 0)))
      return (MExpr CRef (MCall (MExpr CRef (MKernel (managerKernelId home) (Key [])))
                (flag (maybe False (\m -> mgCmd m /= Nothing) mg) : flag (maybe False (\m -> mgSub m /= Nothing) mg)
                   : [ MExpr CRef (MGlobal c) | Just c <- core ++ cmdMaps ++ subMaps ])))
  where
    -- `cmdMap : (a -> b) -> MyCmd a -> MyCmd b`: the variables of the tagger's argument and result
    mapClone n (ca, cb) =
      managerCloneWith (home ++ "." ++ n) $ \scheme v ->
        case strip scheme of
          TFun f _ | TFun (TVar va _ _) (TVar vb _ _) <- strip f -> if v == va then Just ca else if v == vb then Just cb else Nothing
          _ -> Nothing
    managerClone did classOf = managerCloneWith did (\_ v -> classOf v)
    managerCloneWith did classOf =
      do  tops <- gets sTops
          case Map.lookup did tops of
            Nothing -> report ("the effect manager " ++ home ++ " has no `" ++ did ++ "`") >> return Nothing
            Just src ->
              case Map.lookup (defKeyOf (srcDef src)) (_defs (_typed (srcCtx src))) of
                Nothing -> report ("no scheme recorded for " ++ did) >> return Nothing
                Just scheme ->
                  do  let kinds = kindList scheme
                      parts <- forM (canonVars scheme) $ \(v, i) ->
                        case classOf scheme v of
                          Just c | (if i < length kinds then kinds !! i else "any") == "any" -> return (ByClass (boxed c))
                          _ -> report ("cannot key the variable " ++ v ++ " of the effect manager function " ++ did) >> return (ByClass CRef)
                      fmap Just (requestClone (CKey did Nothing (Key parts)) src)
