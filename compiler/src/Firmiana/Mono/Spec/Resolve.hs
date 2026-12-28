{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.Resolve
  ( partialApp
  , lambdaName
  , resolve
  )
  where


-- Firmiana.Mono.Spec: resolution of a name to what it refers to, partial application and lambda names.


import Control.Monad.State.Strict (gets, modify')
import qualified Data.Index as Index
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified AST.Derive as Derive
import qualified AST.Extern as Extern
import qualified AST.KernelDebug as KernelDebug
import qualified Firmiana.Mono.Extern as MonoExtern
import qualified Firmiana.Mono.ExternTask as ExternTask
import qualified Firmiana.Mono.FfiMap as FfiMap
import qualified Firmiana.Mono.BrowserFx as BrowserFx
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Prim.Module as Module
import qualified String
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Selectors as Selectors
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel
import qualified Firmiana.Mono.Erase as Erase
import Firmiana.Mono.Effects (leafKernelId, mapKernelKind, portKernelId)
import qualified Firmiana.Mono.Sized as Sized
import Firmiana.Mono.VecView (viewKernels, wordsModuleId)
import Firmiana.Mono.Utf8 (utf8Kernels, utf8KernelId, utf8ModuleId, utf8Marker)
import Firmiana.Mono.Overlay (overlayId, randomOverlayPrefix, vectorModuleId)
import Firmiana.Mono.Concurrent (concRedirect)
import Firmiana.Mono.Lazy (lazyRedirect)
import Firmiana.Mono.Cell (cellRedirect)
import Firmiana.Mono.HostApi (hostRedirect)
import Firmiana.Mono.Spec.IterRange (iterRangeRedirect)
import qualified Reporting.Annotation as A
import Type.Dump (Ctx(..), calleeId, defIdOf, defKeyOf, moduleChars, regionText, schemeOf)
import Type.Readout
import qualified Type.Recorder as Recorder

import Firmiana.Mono.Spec.Base (CKey(..), Src(..), S(..), SM, SEnv(..), report, freshId, sizedModuleFunction, unsupported, uniqLocal, polyValue, defArgs, Ref(..))
import Firmiana.Mono.Spec.Types (nodeType, classOfTy, customResult, boxed, mtypeOf, peelFun, typeArg)
import Firmiana.Mono.Spec.Keys (requestClone, keyFor)
import Firmiana.Mono.Spec.Inference (determinedByMembers)
import Firmiana.Mono.Spec.Externs (externWhat, externPolyMsg)
import Firmiana.Mono.Spec.Members (memberRef, wellKnownRef, derivedRef, wellKnownDerived, vectorSortMember)



-- | a partial application `f a b` of a function that needs `remaining` more arguments: the arguments are
-- evaluated now and bound to locals, and a lifted lambda `\x y -> f a b x y` (a clone of its own; the locals
-- are its captured variables) is the value. The classes of the new parameters come from the recorded type
-- of the expression, which is a function type.
partialApp :: SEnv -> A.Region -> Can.Expr_ -> Int -> ([MExpr] -> MNode) -> [MExpr] -> SM MExpr
partialApp se region resNode remaining mk supplied =
  case nodeType se (Recorder.exprKey region resNode) >>= peelFun remaining of
    Nothing -> unsupported "a partial application whose type is not a function type" region
    Just (ptys, rty) ->
      do  pcls <- mapM (classOfTy se) ptys
          rcls <- classOfTy se rty
          resType <- customResult se rty
          lamId <- freshId
          let CloneId k = lamId
          let sup = [ ("_pa" ++ show k ++ "_" ++ show i, a) | (i, a) <- zip [0 :: Int ..] supplied ]
          let ps = [ ("_pb" ++ show k ++ "_" ++ show i, c) | (i, c) <- zip [0 :: Int ..] pcls ]
          let body = MExpr rcls (mk ([ MExpr (mRep a) (MLocal t) | (t, a) <- sup ] ++ [ MExpr c (MLocal p) | (p, c) <- ps ]))
          modify' (\st -> st { sDone = Map.insert lamId (MDef lamId (lambdaName se region) (Key []) Function ps rcls (Just body) Nothing [] (Just (seClone se)) [] [] Nothing False Nothing resType) (sDone st) })
          return (foldr (\(t, a) acc -> MExpr CRef (MLetVal t a acc)) (MExpr CRef (MGlobal lamId)) sup)


-- the id of a lifted lambda: like a local definition, the module and the position
lambdaName :: SEnv -> A.Region -> String
lambdaName se region =
  moduleChars (_home (seCtx se)) ++ ".lambda@" ++ map (\c -> if c == ':' then ':' else c) (takeWhile (/= '-') (regionText region))


resolve :: SEnv -> A.Region -> Can.Expr_ -> SM Ref
resolve se region e =
  case e of
    Can.VarLocal name | Just ref <- Map.lookup (N.toChars name) (seMembers se) -> return ref      -- (ATTACH A2) the name of a constraint
    Can.VarLocal name ->
      case Map.lookup name (_vals ctx) of
        Just (Left key) ->
          let did = defIdOf ctx key
          in case Map.lookup did (seLocals se) of
               Just src | null (defArgs (srcDef src)) && not (polyValue (srcCtx src) (srcOuter src) (srcDef src)) -> return (RLocal (uniqLocal (N.toChars name) did))
               Just src | null (defArgs (srcDef src)) ->
                 do  r <- viaClone src did
                     act <- gets sHoist
                     let CloneId ownerK = maybe (CloneId (-1)) id (srcOwner src)
                     case r of
                       RClone (CloneId k) _ _ | Set.member (did, ownerK) act ->
                         do  modify' (\st -> st { sHoisted = Map.insertWith Set.union (did, ownerK) (Set.singleton k) (sHoisted st) })
                             return (RLocal ("_pv" ++ show k))
                       _ -> return r
               Just src -> viaClone src did
               Nothing -> report ("internal: local definition " ++ did ++ " is not in scope of the specializer") >> return RNone
        _ -> return (RLocal (N.toChars name))
    Can.VarTopLevel h n | N.toChars n `elem` ["command", "subscription"] ->
      do  mgrs <- gets sManagers
          tops <- gets sTops
          let home = moduleChars h
          let cid = home ++ "." ++ N.toChars n
          case (Map.lookup home mgrs, Map.member cid tops) of
            (Just _, False) -> leafRef home
            _ -> foreignOrTop cid
    Can.VarTopLevel h n -> portOrGlobal h n
    Can.VarForeign h n ann | Selectors.isAttachedHome h -> selectorRef (N.toChars n) ann     -- (A5b) a bare attached function name
    Can.VarForeign h n _ -> portOrGlobal h n
    Can.VarOperator _ h n _ -> foreignOrTop (moduleChars h ++ "." ++ N.toChars n)
    Can.Binop _ h n _ _ _ -> foreignOrTop (moduleChars h ++ "." ++ N.toChars n)
    Can.VarDebug _ n _ -> foreignOrTop ("elm/core:Debug." ++ N.toChars n)
    -- `Elm.Kernel.Basics.log x` written directly in an elm/core body (logBase): a kernel function without variables
    Can.VarKernel home _ | String.toChars (Module.kernelToString home) == Derive.kernelHome -> return RNone    -- A4a: reported by spec
    -- DOM-d: Browser.Events' decodeEvent, keyed by the class of its message (the C generator builds the Maybe; Firmiana.Mono.BrowserFx)
    Can.VarKernel home name | String.toChars (Module.kernelToString home) == "Browser", N.toChars name == "decodeEvent" ->
      case nodeType se (Recorder.exprKey region e) >>= peelFun 2 >>= (typeArg . snd) of
        Just m -> do  c <- classOfTy se m
                      return (RKernel BrowserFx.decodeEventId (Key [ByClass (boxed c)]) 2)
        Nothing -> report ("internal: no message type for Elm.Kernel.Browser.decodeEvent at " ++ regionText region) >> return RNone
    -- DBG-1: Elm.Kernel.Debug.toString and .log are Debug.toString and Debug.log
    Can.VarKernel _ _ | Just (n, _) <- KernelDebug.debugKernel e -> foreignOrTop ("elm/core:Debug." ++ N.toChars n)
    Can.VarKernel home name ->
      let kmod = String.toChars (Module.kernelToString home)
      in case [ (cid, a) | cid <- directKernelIds kmod (N.toChars name), Just a <- [kernelArity cid] ] of
           (cid, arity) : _ -> return (RKernel cid (Key []) arity)
           [] -> report ("the kernel function Elm.Kernel." ++ kmod ++ "." ++ N.toChars name ++ " is not in the kernel table (Firmiana.Mono.Kernel), at " ++ regionText region) >> return RNone
    Can.VarCtor _ _ name idx (Can.Forall _ tipe) ->
      do  unions <- gets sUnions
          return (case recordCtor tipe of
                    Just names -> RRec names
                    Nothing | maybe False (Erase.isErased unions) (ctorOf tipe) -> RErased     -- ERASE-1
                            | otherwise -> RCtor (N.toChars name) (Index.toMachine idx) (arrows tipe))
    _ -> return RNone
  where
    ctx = seCtx se
    raw = Map.lookup (Recorder.exprKey region e) (_nodes (_typed ctx))

    -- E1 step 2: `command`/`subscription` of an effect module: the leaf kernel of its home, keyed by the class of `msg` at this use
    -- (`MyCmd msg -> Cmd msg`)
    leafRef home =
      case nodeType se (Recorder.exprKey region e) >>= peelFun 1 of
        Just (_, res) | Just m <- typeArg res ->
          do  c <- classOfTy se m
              modify' (\st -> st { sLeafHomes = Set.insert home (sLeafHomes st) })
              return (RKernel (leafKernelId home) (Key [ByClass (boxed c)]) 1)
        _ -> report ("internal: no type for the leaf of the effect manager " ++ home ++ " at " ++ regionText region) >> return RNone
    arrows t = case t of { Can.TLambda _ r -> 1 + arrows r; _ -> 0 :: Int }
    -- the type that a constructor makes
    ctorOf t =
      case t of
        Can.TLambda _ r -> ctorOf r
        Can.TType h n _ -> Just (moduleChars h ++ "." ++ N.toChars (T.nameToName n))
        _ -> Nothing

    -- a port has no definition of its own, in its own module or in a module that imports it (FIX-ports)
    portOrGlobal h n =
      do  ports <- gets sPorts
          case Map.lookup (moduleChars h ++ "." ++ N.toChars n) ports of
            Just isOut -> portRef isOut (N.toChars n)
            Nothing -> foreignOrTop (moduleChars h ++ "." ++ N.toChars n)

    -- E2 step 7: a port is the leaf kernel of its manager, keyed by the payload type (`T -> Cmd msg`, `(T -> msg) -> Sub msg`)
    portRef isOut name =
      case nodeType se (Recorder.exprKey region e) >>= peelFun 1 of
        Just (p : _, _) ->
          let payload = if isOut then Just p else case strip p of { TFun a _ -> Just a; _ -> Nothing }
          in case fmap (mtypeOf (seEnv se)) payload of
               Just (Right m) -> return (RKernel (portKernelId isOut name) (Key [ByType m]) 1)
               _ -> report ("internal: no payload type for the port " ++ name ++ " at " ++ regionText region) >> return RNone
        _ -> report ("internal: no type for the port " ++ name ++ " at " ++ regionText region) >> return RNone

    -- `type alias P = { x : Int, y : Float }` makes a constructor function `P`: its result type is the alias,
    -- and the arguments are the fields in the order of the declaration (the field type carries the index)
    recordCtor t =
      case t of
        Can.TLambda _ r -> recordCtor r
        Can.TAlias _ _ _ (Can.Filled (Can.TRecord fields Nothing)) -> Just (fieldNames fields)
        Can.TAlias _ _ _ (Can.Holey (Can.TRecord fields Nothing)) -> Just (fieldNames fields)
        _ -> Nothing
    fieldNames fields = map (N.toChars . fst) (List.sortOn (\(_, Can.FieldType i _) -> i) (Map.toList fields))

    subst cid =
      case (calleeId ctx e, schemeInst) of
        (_, Nothing) -> report ("internal: no scheme for " ++ cid ++ " at " ++ regionText region) >> return Nothing
        (_, Just (scheme, inst)) ->
          case matchT scheme inst of
            Right s -> return (Just (scheme, s))
            Left why | why == tooDeep -> report ("cannot compile the use of " ++ cid ++ " at " ++ regionText region ++ ": " ++ why) >> return Nothing     -- COMPAT-1
            Left why -> report ("internal: instance of " ++ cid ++ " does not match its scheme at " ++ regionText region ++ ": " ++ why) >> return Nothing

    schemeInst = raw >>= schemeOf ctx e

    -- (A5b) a selector (AST.Selectors): the member of its subject's exact type at this use, as for the hidden parameter of a
    -- constrained definition (hiddenMembers)
    selectorRef member ann =
      case (Selectors.parts ann, schemeInst) of
        (Just p, Just (scheme, inst0)) ->
          do  let inst = applyDefault (\n -> not (Map.member n (seEnv se))) inst0
              case matchT scheme inst of
                Right s | Just st <- Map.lookup (Selectors._subject p) s
                        , Right sm <- mtypeOf (seEnv se) st
                        , Right mt <- mtypeOf (seEnv se) inst ->
                  do  r <- memberRef sm member mt
                      case r of
                        Right ref -> return ref
                        Left why -> report ("cannot specialize the attached function `" ++ member ++ "` at " ++ mtypeText sm ++ " (at " ++ regionText region ++ "): " ++ why) >> return RNone
                _ -> report ("internal: no exact type for the subject of the attached function `" ++ member ++ "` at " ++ regionText region) >> return RNone
        _ -> report ("internal: no scheme for the attached function `" ++ member ++ "` at " ++ regionText region) >> return RNone

    -- (ATTACH A3) an operator at a custom type with the member behind it.  The instance type is defaulted as every node type is
    -- (`nodeType`): `compare (V [ 1 ]) (V [ 2 ])` has the instance `V number`, and the literals are Int (A3c, F7)
    foreignOrTop cid00 =
      do  let instD = fmap (applyDefault (\n -> not (Map.member n (seEnv se))) . snd) schemeInst
          dref <- derivedRef se cid00 instD
          hooked <- maybe (wellKnownRef se cid00 instD) (return . Just) dref
          dtv <- wellKnownDerived se cid00 instD
          vsm <- vectorSortMember se cid00 instD
          tops1 <- gets sTops
          case (hooked, dtv >>= \o -> fmap (\src -> (o, src)) (Map.lookup o tops1)) of
            (Just ref, _) -> return ref
            (_, Just (o, src)) -> viaClone src o
            _ | Just (o, src) <- vsm >>= \o -> fmap (\src -> (o, src)) (Map.lookup o tops1) -> viaClone src o
            _ -> foreignOrTopPlain cid00

    foreignOrTopPlain cid00 =
      do  tops0 <- gets sTops
          vecOn <- gets sVector
          unionsNow <- gets sUnions
          -- Random.peel (decision L31): the Int product is rounded to a double like Elm's (JavaScript's) `*`, the fork's roundTo53
          -- TEST-1: the same for elm-explorations/test's FNV hash of a label (`fnvHash`), from which every fuzz test's seed comes
          let rounds53 = any (`List.isPrefixOf` seDid se) ["elm/random:Random.peel", "elm-explorations/test:Test.Runner.fnvHash"]
          let cid0 = if cid00 == "elm/core:Basics.mul" && rounds53 then "elm/core:Basics.mulRound53" else cid00
          -- a kernel function written in Elm in the overlay (Firmiana.Mono.Overlay) is an ordinary definition (the overlay's own
          -- calls of the function it replaces are not redirected)
          case (if randomOverlayPrefix `List.isPrefixOf` seDid se then Nothing else overlayId cid0) >>= \o -> fmap (\src -> (o, src)) (Map.lookup o tops0) of
            Just (o, src) -> viaClone src o
            Nothing
              -- the Bitwise64 module of the overlay: its functions are the kernel functions of the same name
              | Just n <- List.stripPrefix "author/project:Bitwise64." cid0, Map.member "author/project:Bitwise64.fmnBitwise64Overlay" tops0 -> foreignOrTop' ("elm/core:Bitwise64." ++ n)
              -- SIZED: the conversions and bit operations of the module of a sized type are its kernels
              | Just (n, sz) <- sizedModuleFunction unionsNow cid0, Just op <- Sized.moduleFunctionOp sz n -> foreignOrTop' (Sized.kernelId sz op)
              -- the Vector module of the overlay (V1): the functions of its first section are the intrinsics of the same name
              | vecOn, Just n <- List.stripPrefix vectorModuleId cid0, n `elem` [ k | (k, _, _) <- vectorKernels ] -> foreignOrTop' (vectorKernelId n)
              -- H22-8: the views of the module Vector.Words (Firmiana.Mono.VecView) are Vector kernels too
              | vecOn, Just n <- List.stripPrefix wordsModuleId cid0, n `elem` [ k | (k, _, _) <- viewKernels ] -> foreignOrTop' (vectorKernelId n)
              -- UTF8: the kernels of the overlay module Utf8 (its marker: not a module Utf8 of the project)
              | Just n <- List.stripPrefix utf8ModuleId cid0, n `elem` [ k | (k, _, _) <- utf8Kernels ], Map.member (utf8ModuleId ++ utf8Marker) tops0 -> foreignOrTop' (utf8KernelId n)
              -- T1a: the kernel section of the Concurrent overlay
              | Just k <- concRedirect (\u -> [ c | (c, _, _) <- usCtors u ]) unionsNow cid0 -> foreignOrTop' k
              -- LAZY-1a: makeLazy and lazyValue of the Lazy overlay
              | Just k <- lazyRedirect (\u -> [ c | (c, _, _) <- usCtors u ]) unionsNow cid0 -> foreignOrTop' k
              -- GUI-R3a: Firmiana.Host.call of the overlay
              | Just k <- hostRedirect (\u -> [ c | (c, _, _) <- usCtors u ]) unionsNow cid0 -> foreignOrTop' k
              -- T5-rules4: the read and the write of Kernel.IORef, and T5.Crash.stop, with FIRMIANA_SELFHOST=1
              | Just k <- cellRedirect (\u -> [ c | (c, _, _) <- usCtors u ]) unionsNow cid0 -> foreignOrTop' k
              -- ITER-c: Iter.range/until at Int and the sized integers are counted loops (Firmiana.Mono.Spec.IterRange)
              | Just k <- iterRangeRedirect (Map.member "author/project:Iter.fmnIterOverlay" tops0) (Sized.sizedEnabled unionsNow) cid0
                                            (schemeInst >>= \(_, inst) -> either (const Nothing) Just
                                                                (mtypeOf (seEnv se) (applyDefault (\n -> not (Map.member n (seEnv se))) inst))) ->
                  case Map.lookup k tops0 of
                    Just src | k == "author/project:Iter.fmnMapVectorInPlace" -> viaCloneOwn src k
                    _ -> foreignOrTop' k
              | otherwise -> foreignOrTop' cid0

    foreignOrTop' cid | cid `elem` Erase.bytesDecoderKernels =
      do  unions <- gets sUnions
          if Erase.isErased unions Erase.bytesDecoderId then return RErased else foreignOrTopAs cid     -- ERASE-1
    foreignOrTop' cid = foreignOrTopAs cid

    foreignOrTopAs cid =
      case kernelArity cid of
        Just arity ->
          do  ms <- subst cid
              case ms of
                Nothing -> return RNone
                Just (scheme, s) ->
                  do  key <- keyFor se cid scheme s (const False)
                      recordMapPair cid
                      return (RKernel cid key arity)
        Nothing ->
          do  tops <- gets sTops
              case Map.lookup cid tops of
                Nothing -> report ("`" ++ cid ++ "` has no definition and is not in the kernel table (at " ++ regionText region ++ ")") >> return RNone
                Just src | Just sym <- MonoExtern.canSymbol (srcDef src) -> externRef cid sym (srcDef src)
                Just src -> viaClone src cid

    -- FFI-a1: a pure extern (AST.Extern) is a kernel call of its C symbol at its one monomorphic type (Firmiana.Mono.Extern)
    externRef cid sym def =
      let what = externWhat cid sym def
      in
      if MonoExtern.isPolymorphic def
        then report (externPolyMsg what) >> return RNone
        else
          case schemeInst of
            Nothing -> report ("internal: no type for " ++ what ++ " at " ++ regionText region) >> return RNone
            Just (_, inst) ->
              case mtypeOf (seEnv se) inst of
                Left why -> report ("internal: no exact type for " ++ what ++ ": " ++ why) >> return RNone
                Right mt ->
                  if ExternTask.isTaskDef def     -- FFI-e1: an extern task is a kernel that makes the task (Firmiana.Mono.ExternTask)
                    then
                      case ExternTask.signature what mt of
                        Left why -> report why >> return RNone
                        Right (ExternTask.TaskSig as _ _) -> return (RKernel (ExternTask.calleeId (length as) (maybe sym id (ExternTask.taskSymbol def))) (Key [ByType mt]) (length as))     -- FFI-e2: `?` kept
                    else
                      case FfiMap.signature what mt of
                        Left why -> report why >> return RNone
                        Right (FfiMap.Sig as _) -> return (RKernel (Extern.calleeId (length as) sym) (Key [ByType mt]) (length as))

    -- E1 step 2: the class pair (a, b) of a `Cmd.map`/`Sub.map` (`(a -> b) -> Cmd a -> Cmd b`): the managers' map functions are
    -- cloned at it
    recordMapPair cid =
      case mapKernelKind cid of
        Just dir | Just (TFun a b) <- fmap strip (nodeType se (Recorder.exprKey region e) >>= peelFun 1 >>= \(ps, _) -> case ps of { p : _ -> Just p; [] -> Nothing }) ->
          do  ca <- classOfTy se a
              cb <- classOfTy se b
              modify' (\st -> st { sMapPairs = Set.insert (dir, boxed ca, boxed cb) (sMapPairs st) })
        _ -> return ()

    -- ITER-c: a redirect whose target has a scheme of its own (`fmnMapVectorInPlace : (a -> a) -> ...` for `fmnMapVector : (a -> b) -> ...`
    -- at b = a): the instance at this use is matched with the target's scheme, not with that of the name written
    viaCloneOwn src did =
      case (schemeInst, Map.lookup (defKeyOf (srcDef src)) (_defs (_typed (srcCtx src)))) of
        (Just (_, inst), Just scheme) | Right s <- matchT scheme inst ->
          do  key <- keyFor se did scheme s (\n -> Map.member n (srcOuter src))
              c <- requestClone (CKey did (srcOwner src) key) src
              return (RClone c (length (defArgs (srcDef src))) (null (defArgs (srcDef src)) && srcOwner src == Nothing))
        _ -> report ("internal: no instance of " ++ did ++ " at " ++ regionText region) >> return RNone

    viaClone src did =
      do  ms <- subst did
          case ms of
            Nothing -> return RNone
            Just (scheme, s0) ->
              do  -- (A5a, D2) the variables of its constraints that only the members decide
                  s <- if Constraints.hiddenCount (srcDef src) > 0 then determinedByMembers se (srcDef src) scheme s0 else return s0
                  key <- keyFor se did scheme s (\n -> Map.member n (srcOuter src))
                  c <- requestClone (CKey did (srcOwner src) key) src
                  -- (ATTACH A2) the hidden parameters of a constrained definition are not arguments of its clones
                  let hiddenN = Constraints.hiddenCount (srcDef src)
                  return (RClone c (length (defArgs (srcDef src)) - hiddenN) (null (defArgs (srcDef src)) && srcOwner src == Nothing))
