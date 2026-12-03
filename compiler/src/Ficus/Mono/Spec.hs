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


import Control.Monad (when)
import Control.Monad.State.Strict (execState, get, gets, modify', put)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Sequence as Seq
import qualified Data.Set as Set
import qualified Ficus.Mono.CliProgram as CliProgram
import qualified Ficus.Mono.BrowserProgram as Browser
import qualified Ficus.Mono.VDom as VDom
import qualified Ficus.Mono.WrapperMain as WrapperMain
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import Ficus.Mono.Class
import Ficus.Mono.Ir
import Ficus.Mono.Effects (Manager(..))
import qualified Ficus.Mono.Sized as Sized
import Ficus.Mono.Overlay (vectorMarker, vectorTypeName)
import Ficus.Mono.Concurrent (concOn, concTypeNames)
import Ficus.Mono.Marks (Marks)
import qualified Ficus.Mono.Marks as Marks
import qualified Ficus.Mono.Derived as Derived
import Ficus.Mono.Modules
import Type.Dump (Ctx(..), canonVars, defIdOf, defKeyOf, moduleChars)
import Type.Readout

import Ficus.Mono.Spec.Base (keyLimit, limitMessage, CKey(..), Src(..), S(..), SM, report, freshId, defNameChars)
import Ficus.Mono.Spec.Types (classOfM, boxed)
import Ficus.Mono.Spec.Keys (requestRoot, requestRootKey, ordered)
import Ficus.Mono.Spec.Externs (externDeclErrors)
import Ficus.Mono.Spec.Expr (drain)
import Ficus.Mono.Spec.Phases (workerPhase, managerPhase)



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
