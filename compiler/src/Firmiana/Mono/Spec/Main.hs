{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.Main
  ( specialize
  )
  where


-- Firmiana.Mono.Spec: the entry point `specialize` and the unfolding of program shapes of `main`.


import Control.Monad (when)
import Control.Monad.State.Strict (evalState, execState, get, gets, modify', put)
import Data.Maybe (isJust)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Sequence as Seq
import qualified Data.Set as Set
import qualified Firmiana.Mono.BoxArg as BoxArg
import qualified Firmiana.Mono.CliProgram as CliProgram
import qualified Firmiana.Mono.BrowserProgram as Browser
import qualified Firmiana.Mono.VDom as VDom
import qualified Firmiana.Mono.WrapperMain as WrapperMain
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Effects (Manager(..))
import qualified Firmiana.Mono.Erase as Erase
import qualified Firmiana.Mono.Once as Once
import qualified Firmiana.Mono.Sized as Sized
import Firmiana.Mono.Overlay (vectorMarker, vectorTypeName)
import Firmiana.Mono.Concurrent (concOn, concTypeNames)
import Firmiana.Mono.Lazy (lazyOn, lazyTypeName)
import Firmiana.Mono.Marks (Marks)
import qualified Firmiana.Mono.Derived as Derived
import Firmiana.Mono.Modules
import Type.Dump (Ctx(..), canonVars, kindList, defIdOf, defKeyOf, moduleChars)
import Type.Readout

import Firmiana.Mono.Spec.Base (CKey(..), Src(..), S(..), SM, report, freshId, defNameChars)
import Firmiana.Mono.Spec.Keys (requestRoot, requestRootKey, keyForM, ordered)
import Firmiana.Mono.Spec.Externs (externDeclErrors)
import Firmiana.Mono.Spec.Expr (drain)
import Firmiana.Mono.Spec.Growth (noGrowth)
import Firmiana.Mono.Spec.Phases (workerPhase, managerPhase)
import qualified Firmiana.Mono.Spec.WorkerPick as WorkerPick
import Data.List.Utils (breakOn)



-- ENTRY


-- | the program reachable from the `main` of a root module (one named on the command line, in their order), or the messages.
-- COMPAT-fix1: only a root's `main` counts, as in Elm's `make`; before, the first project module with a `main` was taken, and
-- that could be an imported module's (the dependencies come first)
specialize :: [String] -> [ModuleData] -> Marks -> Maybe (Either [String] MProgram)
specialize roots modules marks =
  case [ (m, d) | r <- roots, m <- modules, mmProject m, drop 1 (dropWhile (/= ':') (mmName m)) == r, d <- mmDefs m, defNameChars d == "main" ] of
    [] -> Nothing
    (m, d) : _ ->
      Just $
      let
        tops = Map.fromList [ (defIdOf (mmCtx m') (defKeyOf d'), Src (mmCtx m') d' Map.empty Map.empty Nothing Map.empty []) | m' <- modules, d' <- mmDefs m' ]
        -- V1: the module `Vector` of the overlay declares the built-in vector as a type with one constructor (`vectorMarker`) that is
        -- never built: a reference class, not an enumeration. A module `Vector` of the project does not have it and is ordinary code
        vecOn = or [ n == vectorTypeName && [ c | (c, _, _) <- usCtors u ] == [vectorMarker] | m' <- modules, (n, u) <- mmUnions m' ]
        -- T1a: the handle types of the Concurrent overlay likewise (Firmiana.Mono.Concurrent)
        allUnions = Map.fromList (concatMap mmUnions modules)
        concTys0 = if concOn (\u -> [ c | (c, _, _) <- usCtors u ]) allUnions then concTypeNames else []
        -- LAZY-1a: the cell of the Lazy overlay likewise (Firmiana.Mono.Lazy)
        concTys = concTys0 ++ [ lazyTypeName | lazyOn (\u -> [ c | (c, _, _) <- usCtors u ]) allUnions ]
        builtin = (if vecOn then Map.insert vectorTypeName False else id) . (\e -> foldr (\t -> Map.insert t False) e concTys)
        unions0 = foldr (Map.adjust (\u -> u { usEnum = False })) ((if vecOn then Map.adjust (\u -> u { usEnum = False }) vectorTypeName else id) allUnions) concTys
        -- SIZED: the sized integers and Float32 of the overlay are scalars (their union is not an enumeration)
        unions = Erase.markErased (Map.elems managers) $
                 foldr (Map.adjust (\u -> u { usEnum = False })) unions0 [ Sized.typeId sz | sz <- Sized.allSized, Map.member ("sized:" ++ Sized.typeId sz) (Sized.sizedEnums unions0) ]
        -- ERASE-1: and the types that are held as their one field (Firmiana.Mono.Erase)
        enums = Erase.repsOf (Map.union (Sized.sizedEnums unions0) (builtin (Map.fromList (concatMap mmEnums modules)))) unions
        managers = Map.fromList [ (mgHome mg, mg) | m' <- modules, Just mg <- [mmManager m'] ]
        ports = Map.fromList (concatMap mmPorts modules)
        start = S 0 Map.empty noGrowth Seq.empty Map.empty [] marks tops enums Set.empty Map.empty Set.empty Set.empty Map.empty Map.empty vecOn unions managers Set.empty Set.empty Nothing Nothing Nothing Nothing Map.empty [] ports Map.empty Set.empty Set.empty [] Map.empty
        mainId = defIdOf (mmCtx m) (defKeyOf d)
        -- DOM-a: `main : Html msg`, Elm's static program (Firmiana.Mono.VDom)
        staticView =
          case Map.lookup (defKeyOf d) (_defs (_typed (mmCtx m))) of
            Just t | TCon h n _ <- dealiasT t -> VDom.isStaticViewType (moduleChars h) (N.toChars (T.nameToName n))
            _ -> False
        dealiasT t = case t of { TAlias _ _ _ real -> dealiasT real; _ -> t }
        -- FIX-main14: the variables of `main` (the `msg` of a static view or of a Program whose messages nothing makes) are free,
        -- so any instance will do: Elm's defaults, `number` is Int, every other variable as keyForM keys one without a type
        mainKeyM =
          case Map.lookup (defKeyOf d) (_defs (_typed (mmCtx m))) of
            Just t ->
              keyForM mainId t (Map.fromList [ (v, TyCon "elm/core:Basics.Int" []) | (v, i) <- canonVars t, take 1 (drop i (kindList t)) == ["number"] ])
            Nothing -> return (Key [])
        mainKey = evalState mainKeyM start
        -- E1 step 2: the effect managers the program reaches are cloned after everything else (their clones get the last ids)
        -- E1 step 3: update and subscriptions likewise (workerPhase), before the managers their bodies can reach
        -- IO-a: `main = Cli.program f t` becomes the worker of `Cli.program` (Firmiana.Mono.CliProgram) before those phases
        final0 = execState (requestRootKey mainId mainKey >>= \r0 -> drain >> printOnce >> unfoldWrapperMain r0 >>= \plan -> WorkerPick.pickMain r0 >> captureBrowser r0 >>= \cap -> unfoldCliMain r0 >> unfoldStaticMain staticView r0 >> workerPhase r0 >> printOnce >> substBrowser r0 cap >> substWrapper plan >> boxArguments >> managerPhase r0 >> return r0) start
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
      -- DOM-b: Cli and FileSystem are refused in a browser program (Firmiana.Mono.BrowserProgram.refusals)
      -- DOM-c: a function of the program's own that wraps Browser.sandbox or Browser.element (Firmiana.Mono.BrowserProgram.wrapperErrors)
      let browserErrs = maybe [] (\r -> Browser.refusals (`Map.member` sTops final) (sDone final) r ++ Browser.wrapperErrors (sDone final) r) root in
      case (externDeclErrors modules ++ [ e | e <- reverse (sErrors final), e `notElem` externDeclErrors modules ] ++ browserErrs, root) of
        ([], Just r) -> Right (MProgram (ordered (sDone final) (Map.elems (sMemberTable final)) r) (Just r) unions (sMemberTable final)
                                       (sDerived final) (ownMembers unions tops) Map.empty Map.empty Map.empty noSlots)
        ([], Nothing) -> Left [ "internal: main was not requested" ]
        (errs, _) -> Left errs


-- | ONCE-c (Firmiana.Mono.Once): one instance of each let value prints; before `main`'s lets become top level values (WrapperMain), and for
-- the lets of the worker's functions after they are cloned
printOnce :: SM ()
printOnce =
  modify' (\st -> st { sOnce = [], sDone = Once.silence (sOnce st) (sDone st) })


-- | COMPAT-a A (Firmiana.Mono.WrapperMain): a worker call reached through functions of the program or of a package
unfoldWrapperMain :: CloneId -> SM (Maybe WrapperMain.Plan)
unfoldWrapperMain root =
  do  st <- get
      case WrapperMain.unfold root (sNext st) (sDone st) of
        Nothing -> return Nothing
        Just (plan, next, done') -> do { put st { sNext = next, sDone = done' }; return (Just plan) }


substWrapper :: Maybe WrapperMain.Plan -> SM ()
substWrapper plan =
  modify' (\st -> st { sDone = WrapperMain.finish plan (sDone st) })


-- | COMPAT-FIX2 (Firmiana.Mono.BoxArg): `identity`, when an argument put into a function of the program needs a box
boxArguments :: SM ()
boxArguments =
  do  done <- gets sDone
      when (isJust (BoxArg.withIdentity (CloneId 0) done)) $
        do  new <- freshId
            modify' (\st -> st { sDone = maybe (sDone st) id (BoxArg.withIdentity new (sDone st)) })


-- | IO-a (docs/IO-DESIGN.md IO-D1): `main` applied to a function whose body is a Platform.worker gets that worker (Firmiana.Mono.CliProgram)
unfoldCliMain :: CloneId -> SM ()
unfoldCliMain root =
  do  done <- gets sDone
      case CliProgram.unfoldMain root done of
        Left msg -> report msg
        Right done' -> modify' (\st -> st { sDone = done' })


-- | DOM-b (Firmiana.Mono.BrowserProgram): `main = Browser.sandbox r` (or element) applies an overlay function whose body is the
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


-- | DOM-a (docs/DOM-DESIGN.md): `main : Html msg` becomes `staticView main$view` (Firmiana.Mono.VDom), before the worker phase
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
