{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.Expr
  ( drain
  , wrapParams
  , specExpr
  , isVarLike
  , workerOps
  )
  where


-- Firmiana.Mono.Spec: the walk over expressions and patterns that specializes a clone (one mutually recursive group).


import Control.Monad (foldM, forM, when)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.ByteString.Builder as BB
import qualified Data.ByteString.Lazy.Char8 as BLC
import qualified Data.Index as Index
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Sequence as Seq
import qualified Data.Set as Set
import qualified AST.Derive as Derive
import qualified AST.KernelDebug as KernelDebug
import qualified Firmiana.Mono.BrowserProgram as Browser
import qualified Firmiana.Mono.BrowserFx as BrowserFx
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.Prim.Module as Module
import qualified String
import qualified AST.Prim.Name as N
import qualified AST.WellKnown as WK
import qualified Elm.Float as EF
import qualified Elm.String as ES
import qualified Firmiana.Mono.PortDesc as PortDesc
import Firmiana.Mono.Class
import Firmiana.Mono.Ir
import Firmiana.Mono.Effects (noStepper)
import qualified Firmiana.Mono.Erase as Erase
import qualified Firmiana.Mono.Once as Once
import qualified Firmiana.Mono.Sized as Sized
import qualified Reporting.Annotation as A
import Type.Dump (Ctx(..), bindDefs, canonVars, defIdOf, defKeyOf, kindList, moduleChars, regionText)
import Type.Readout
import qualified Type.Recorder as Recorder

import Firmiana.Mono.Spec.Base (CKey(..), Src(..), srcAllLocals, S(..), SM, SEnv(..), report, freshId, defNameChars, unitLit, unsupported, readDouble, uniqLocal, polyValue, defArgs, defBody, Ref(..))
import qualified Firmiana.Mono.Spec.DestructPoly as DestructPoly
import Firmiana.Mono.Spec.KernelResult (overrideKernelClass)
import Firmiana.Mono.Unescape (unescape)
import Firmiana.Mono.Spec.Types (sizedOfNode, shapeType, patClass, nodeType, classOfTy, customResult, resultTypeOf, rowFieldsT, boxed, mtypeOf, customTypeOf, floatLiteralAt, exprClass, ownFields, keyOfType, peelFun)
import Firmiana.Mono.Spec.Growth (growthCurrent, setGrowthCurrent)
import Firmiana.Mono.Spec.Keys (requestClone, param, keyFor)
import Firmiana.Mono.Spec.Inference (deadByMembers)
import Firmiana.Mono.Spec.Members (hiddenMembers, memberClone, sizedLiteral)
import qualified Firmiana.WideLit as WideLit
import Firmiana.Mono.Spec.Resolve (partialApp, lambdaName, resolve)
import qualified Firmiana.Mono.Spec.WorkerWindow as WorkerWindow
import qualified Firmiana.Mono.Spec.WorkerPick as WorkerPick



drain :: SM ()
drain =
  do  q <- gets sQueue
      case Seq.viewl q of
        Seq.EmptyL -> return ()
        (cid, ck, src) Seq.:< rest ->
          do  outer <- gets (growthCurrent . sGrowth)    -- `drain` runs inside `genClone` too (hoisted values)
              modify' (\s -> s { sQueue = rest, sGrowth = setGrowthCurrent (Just cid) (sGrowth s) })
              def <- genClone cid ck src
              modify' (\s -> s { sDone = Map.insert cid def (sDone s), sGrowth = setGrowthCurrent outer (sGrowth s) })
              drain



-- ONE CLONE


genClone :: CloneId -> CKey -> Src -> SM MDef
genClone cid (CKey did _ key@(Key parts)) src =
  do  let ctx = srcCtx src
      let def = srcDef src
      let (args, body) =
            case def of
              Can.Def _ ps b -> (ps, b)
              Can.TypedDef _ _ tps b _ -> (map fst tps, b)
      scheme <-
        case Map.lookup (defKeyOf def) (_defs (_typed ctx)) of
          Just sch -> return sch
          Nothing -> report ("no scheme recorded for " ++ did) >> return TUnit
      let ownIx = [ (n, i) | (n, i) <- canonVars scheme, not (Map.member n (srcOuter src)) ]
      let own = map fst ownIx
      when (length own /= length parts) $
        report ("internal: " ++ did ++ " has " ++ show (length own) ++ " own variables, the key has " ++ show (length parts))
      let env = Map.union (Map.fromList (zip own parts)) (srcOuter src)
      -- (ATTACH A2) the hidden parameters of a constrained definition are not parameters of the clone: each is the
      -- member function of the exact type of its variable (docs/attach/A2-DESIGN.md section 4)
      let hidden = Constraints.hiddenOfDef def
      members <-
        if null hidden
          then return (srcMembers src)
          else Map.union <$> hiddenMembers did def scheme env hidden <*> pure (srcMembers src)
      let args' = drop (length hidden) args
      -- (A5a, D2) the variables of the body that only the members of its constrained calls decide (`b` in an inferred
      -- `get2 w = get (get w)`): bound before the body is specialized
      let locals = srcAllLocals src
      decided <- deadByMembers (SEnv ctx env locals cid did members) body
      let se = SEnv ctx (Map.union env decided) locals cid did members
      params <- forM (zip [0 :: Int ..] args') (param se)
      body0 <- specExpr se body
      body' <- wrapParams se (zip args' params) body0
      resType <- resultTypeOf se body
      return MDef
        { mdClone = cid, mdName = did, mdKey = key
        , mdKind = if null args && srcOwner src == Nothing then Value else Function     -- (a constrained value is a function without parameters)
        , mdParams = params, mdResult = mRep body', mdBody = Just body'
        , mdInit = Nothing, mdNeeds = [], mdLifted = srcOwner src, mdVars = map snd ownIx, mdOwn = [], mdTwin = Nothing, mdCapsOwned = False, mdToken = Nothing
        , mdResType = resType }


-- the patterns of the parameters of a definition become cases on the parameter, outermost first
wrapParams :: SEnv -> [(Can.Pattern, (String, Class))] -> MExpr -> SM MExpr
wrapParams se ps body0 =
  do  unions <- gets sUnions
      foldM (\acc (pat, p) -> wrap acc (Erase.peelPattern unions pat, p)) body0 (reverse ps)
  where
    wrap acc (pat@(A.At _ p), (n, cls)) =
      case p of
        Can.PVar _ -> return acc
        Can.PAnything -> return acc
        _ ->
          do  pat' <- specPat se pat
              return (MExpr (mRep acc) (MCase (MExpr cls (MLocal n)) [(pat', acc)]))


specExpr :: SEnv -> Can.Expr -> SM MExpr
specExpr se (A.At region e) =
  case e of
    Can.Chr c -> return (MExpr CU32 (MLit (LChar c)))
    Can.Str s -> return (MExpr CRef (MLit (LString (unescape (ES.toChars s)))))
    Can.Int n ->
      do  cls <- exprClass se region e
          sz <- sizedOfNode se (Recorder.exprKey region e)
          custom <- customTypeOf se (Recorder.exprKey region e)
          case custom of
            _ | Just s <- sz -> sizedLiteral se s False (WideLit.value n) region cls
            -- (ATTACH A3) an integer literal at a custom type is `fromInt` of it
            Just t@(TyCon tid _) ->
              do  r <- memberClone tid "fromInt" (shapeType WK.FromInt t)
                  case r of
                    Right (RClone c _ _) -> return (MExpr cls (MCall (MExpr CRef (MGlobal c)) [MExpr CI64 (MLit (LInt (fromIntegral n)))]))
                    Right _ -> report ("internal: fromInt of " ++ tid ++ " is not a function") >> return (MExpr cls (MLit (LInt 0)))
                    Left why -> report ("cannot specialize the literal " ++ show n ++ " at " ++ tid ++ ": " ++ why ++ " (a literal at a custom type is its `fromInt`)") >> return (MExpr cls (MLit (LInt 0)))
            _ -> return (MExpr cls (MLit (if cls == CF64 then LFloat (fromIntegral n) else LInt (fromIntegral n))))
    Can.Float f ->
      do  let lit = MExpr CF64 (MLit (LFloat (readDouble (BLC.unpack (BB.toLazyByteString (EF.toBuilder f))))))
          at <- floatLiteralAt se (Recorder.exprKey region e)
          case at of
            Nothing -> return lit
            -- (A3b) a Float literal at Float32 is the kernel of Float32.fromFloat (rounded to a float), at a custom type its `fromFloat`
            Just (Left s) ->
              do  cls <- exprClass se region e
                  return (MExpr cls (MCall (MExpr CRef (MKernel (Sized.kernelId s "fromFloat") (Key []))) [lit]))
            Just (Right t@(TyCon tid _)) ->
              do  cls <- exprClass se region e
                  r <- memberClone tid "fromFloat" (shapeType WK.FromFloat t)
                  case r of
                    Right (RClone c 1 _) -> return (MExpr cls (MCall (MExpr CRef (MGlobal c)) [lit]))
                    Right (RClone c 0 isVal) -> return (MExpr cls (MCall (MExpr CRef (if isVal then MGlobal c else MCall (MExpr CRef (MGlobal c)) [])) [lit]))
                    Right _ -> report ("internal: fromFloat of " ++ tid ++ " is not a function of one parameter") >> return lit
                    Left why -> report ("cannot specialize a Float literal at " ++ tid ++ ": " ++ why ++ " (a Float literal at a custom type is its `fromFloat`)") >> return lit
            Just (Right _) -> return lit
    Can.Unit -> return unitLit
    Can.Negate (A.At ir (Can.Int n)) ->
      do  sz <- sizedOfNode se (Recorder.exprKey region e)
          case sz of
            Just s -> exprClass se region e >>= sizedLiteral se s True (WideLit.value n) region
            Nothing -> specNegate se region e (A.At ir (Can.Int n))
    Can.Negate x -> specNegate se region e x
    Can.Pair a b ->
      do  cls <- exprClass se region e
          a' <- specExpr se a
          b' <- specExpr se b
          return (MExpr cls (MTuple [a', b']))
    Can.Triple a b c ->
      do  cls <- exprClass se region e
          xs <- mapM (specExpr se) [a, b, c]
          return (MExpr cls (MTuple xs))
    Can.Record fields ->
      do  cls <- exprClass se region e
          fs <- forM (Map.toList fields) (\(k, v) -> (,) (N.toChars k) <$> specExpr se v)
          return (MExpr cls (MRecord fs))
    Can.If branches final ->
      do  cls <- exprClass se region e
          bs <- forM branches (\(c, b) -> (,) <$> specExpr se c <*> specExpr se b)
          f <- specExpr se final
          return (MExpr cls (MIf bs f))
    -- DOM-d: Browser.Events' `let info = Elm.Kernel.Browser.visibilityInfo () in .. info.change .. info.hidden ..`: the kernel's type
    -- is free, so `info` is let-polymorphic and each access a record of one field; the accesses are the strings (Firmiana.Mono.BrowserFx)
    Can.Let (Can.Def _ [] rhs) body | BrowserFx.isVisibilityInfo rhs -> specExpr se body
    Can.Let def body -> specLet se [def] False body
    Can.LetRec defs body -> specLet se defs True body
    Can.List xs ->
      do  cls <- exprClass se region e
          xs' <- mapM (specExpr se) xs
          return (MExpr cls (MList xs'))
    -- { r | a = x, b = y }: r is evaluated first, then the new values in the order of Elm's Map of field names (shorter names first, then alphabetical; Elm's
    -- `_Utils_update(r, {a: x, b: y})`); a new record of the same layout takes the other fields from r
    Can.Update _ r@(A.At rregion r') updates ->
      do  cls <- exprClass se region e
          r'' <- specExpr se r
          enums <- gets sEnums
          let fields = case nodeType se (Recorder.valueKey rregion r') of
                Just t -> map fst <$> rowFieldsT enums (seEnv se) t
                Nothing -> Nothing
          case (fields, cls) of
            (Just names, CStruct fcs) | length names == length fcs ->
              do  CloneId k <- freshId
                  let tmp = "_up" ++ show k
                  news <- forM (Map.toList updates) (\(n, Can.FieldUpdate _ v) -> (,) (N.toChars n) <$> specExpr se v)
                  let old' = MExpr (mRep r'') (MLocal tmp)
                  let field (i, (n, c)) = (n, case lookup n news of { Just v -> v; Nothing -> MExpr c (MAccess old' n i) })
                  let rec = MExpr cls (MRecord (map field (zip [0 ..] (zip names fcs))))
                  -- every field replaced: the old record is only evaluated (it may have an effect)
                  return (if length news == length names then MExpr cls (MSeq r'' rec) else MExpr (mRep r'') (MLetVal tmp r'' rec))
            _ -> unsupported "a record update on an extensible record whose row has no layout here (the row variable is not keyed by the fields of a use)" region
    Can.Access (A.At _ (Can.VarLocal n)) (A.At _ fld)
      | Just v <- BrowserFx.visibilityField (seDid se) (N.toChars n) (N.toChars fld) -> return (MExpr CRef (MLit (LString v)))
    Can.Access r@(A.At rregion r') (A.At _ fld) ->
      do  cls <- exprClass se region e
          r'' <- specExpr se r
          enums <- gets sEnums
          let fields = case nodeType se (Recorder.valueKey rregion r') of
                Just t -> map fst <$> rowFieldsT enums (seEnv se) t
                Nothing -> Nothing
          case fields >>= \fs -> lookup (N.toChars fld) (zip fs [0 :: Int ..]) of
            Just i -> return (MExpr cls (MAccess r'' (N.toChars fld) i))
            Nothing -> unsupported "a field access on an extensible record whose row has no layout here (the row variable is not keyed by the fields of a use)" region
    Can.Case scrut branches ->
      do  cls <- exprClass se region e
          s' <- specExpr se scrut
          bs <- forM branches (\(Can.CaseBranch p b) -> (,) <$> specPat se p <*> specExpr se b)
          return (MExpr cls (MCase s' bs))
    Can.LetDestruct pat x body ->
      case DestructPoly.rewrite se pat x body of
        Just rw -> specDestructPoly se rw pat x body
        Nothing -> specDestruct se pat x body
    Can.VarCtor _ h name _ _
      | moduleChars h ++ "." ++ N.toChars name == "elm/core:Basics.True" -> return (MExpr CEnum (MLit (LInt 1)))      -- Bool is 0 or 1 in C
      | moduleChars h ++ "." ++ N.toChars name == "elm/core:Basics.False" -> return (MExpr CEnum (MLit (LInt 0)))
    Can.VarCtor {} -> specRef se region e
    Can.Call (A.At fregion f) args -> specCall se region e fregion f args
    Can.Binop _ h n _ l@(A.At lregion l') r@(A.At rregion r')
      | moduleChars h ++ "." ++ N.toChars n == "elm/core:Basics.apR" -> specCall se region e rregion r' [l]      -- x |> f is f x
      | moduleChars h ++ "." ++ N.toChars n == "elm/core:Basics.apL" -> specCall se region e lregion l' [r]      -- f <| x is f x
    Can.Binop _ _ _ _ l r -> specCall' se region e region e [l, r]
    Can.Lambda pats body -> specLambda se region pats body
    -- `.x` is the function \r -> r.x: a lifted lambda of its own, from the recorded type `{ a | x : t } -> t`
    Can.Accessor fld ->
      do  enums <- gets sEnums
          case nodeType se (Recorder.exprKey region e) of
            Just (TFun rt ft)
              | Just fl <- rowFieldsT enums (seEnv se) rt
              , Just i <- lookup (N.toChars fld) (zip (map fst fl) [0 :: Int ..]) ->
                  do  lamId <- freshId
                      fcls <- classOfTy se ft
                      let rcls = CStruct (map snd fl)
                          body = MExpr fcls (MAccess (MExpr rcls (MLocal "_r")) (N.toChars fld) i)
                      modify' (\st -> st { sDone = Map.insert lamId (MDef lamId ("." ++ N.toChars fld) (Key []) Function [("_r", rcls)] fcls (Just body) Nothing [] (Just (seClone se)) [] [] Nothing False Nothing Nothing) (sDone st) })
                      return (MExpr CRef (MGlobal lamId))
            _ -> unsupported "a field accessor on a record whose layout is not known" region
    Can.VarLocal _ -> specRef se region e
    Can.VarTopLevel _ _ -> specRef se region e
    Can.VarForeign {} -> specRef se region e
    Can.VarDebug {} -> specRef se region e
    Can.VarOperator {} -> specRef se region e
    Can.VarKernel _ _ | Just _ <- KernelDebug.debugKernel e -> specRef se region e     -- DBG-1
    Can.VarKernel home name
      | String.toChars (Module.kernelToString home) == Derive.kernelHome ->
          -- Firmiana (A4a): a derived member has a signature but no body yet
          do  report ("the derived member `" ++ Derive.stubDisplay name ++ "` (derive line at " ++ regionText region ++ ") is not generated yet: A4a checks the `derive` line and gives the member its type, the bodies come with A4b to A4f; a program that uses a derived member cannot be compiled to C before then")
              return unitLit
    -- DOM-a: `text = Elm.Kernel.VirtualDom.text` (a kernel used as a value: a constant or a partial application, Firmiana.Mono.VDom)
    Can.VarKernel home _ | String.toChars (Module.kernelToString home) == "VirtualDom" -> specRef se region e
    -- DOM-d: `Elm.Kernel.Browser.doc` and `window` as values (overlay definitions, Firmiana.Mono.BrowserFx)
    Can.VarKernel home _ | String.toChars (Module.kernelToString home) == "Browser" -> specRef se region e
    Can.VarKernel home name -> unsupported ("the kernel function Elm.Kernel." ++ String.toChars (Module.kernelToString home) ++ "." ++ N.toChars name ++ " (it has no Elm body; the runtime table is Firmiana.Mono.Kernel)") region
    _ -> unsupported ("expression " ++ Recorder.exprKind e) region


-- a destructuring let whose names have one type here
specDestruct :: SEnv -> Can.Pattern -> Can.Expr -> Can.Expr -> SM MExpr
specDestruct se pat x body =
  do  unions <- gets sUnions
      x' <- specExpr se x
      case Erase.peelPattern unions pat of
        A.At _ Can.PAnything ->
          do  b' <- specExpr se body
              return (MExpr (mRep b') (MSeq x' b'))
        _ ->
          do  pat' <- fitPat (mRep x') <$> specPat se pat
              b' <- specExpr se body
              return (MExpr (mRep b') (MCase x' [(pat', b')]))


-- DESTRUCT-poly: a destructuring let with polymorphic names (Spec.DestructPoly). The names are polymorphic local values, as those of
-- `specLet`: the window of their uses is open while the body and the local functions it needs are specialized, and every use asks
-- for an instance (`_pvK`). Then the instances are grouped, and each group is one evaluation of the right hand side, at the
-- types its instances give, and one `case` that binds them. Right hand sides after the first need an owner of their own, so that
-- their local functions are not shared (R2c finding 3): they are lifted clones.
specDestructPoly :: SEnv -> DestructPoly.Rewrite -> Can.Pattern -> Can.Expr -> Can.Expr -> SM MExpr
specDestructPoly se0 rw pat x body =
  do  let me@(CloneId meK) = seClone se0
          -- `_d` and `name = case _d of ..` as definitions in scope: what a use outside the window (Spec.Keys requestClone) is a clone of
          whole = DestructPoly._whole rw
          ctxW = bindDefs (DestructPoly._ctx rw) False [whole]
          ctx' = bindDefs ctxW False (DestructPoly._names rw)
          srcOf ctx locals d = Src ctx d (seEnv se0) locals (Just me) (seMembers se0) []
          localsW = Map.insert (defIdOf ctxW (defKeyOf whole)) (srcOf (DestructPoly._ctx rw) (seLocals se0) whole) (seLocals se0)
          names = [ (defIdOf ctx' (defKeyOf d), d) | d <- DestructPoly._names rw ]
          srcFor = srcOf ctxW localsW
          se = se0 { seCtx = ctx', seLocals = Map.union (Map.fromList [ (did, srcFor d) | (did, d) <- names ]) localsW }
          window = Set.fromList [ (did, meK) | (did, _) <- names ]
      modify' (\st -> st { sMarks = DestructPoly._marks rw (sMarks st), sHoist = Set.union window (sHoist st), sNames = Set.union window (sNames st) })
      b' <- specExpr se body
      WorkerWindow.beforeClose workerOps (map fst names)
      drain
      WorkerWindow.beforeClose workerOps (map fst names)
      used <- forM names $ \(did, d) ->
        do  ks <- gets (Map.findWithDefault Set.empty (did, meK) . sHoisted)
            keys <- gets sHeldKeys
            return [ DestructPoly.Instance (defNameOf d) k parts | k <- Set.toList ks, Just (Key parts) <- [Map.lookup k keys] ]
      modify' (\st -> st { sHoist = Set.difference (sHoist st) window, sNames = Set.difference (sNames st) window })
      made <- forM (zip [0 :: Int ..] (DestructPoly.groups rw (concat used))) $ \(i, g) ->
        do  let entries = DestructPoly._entries g
                seP = se0 { seCtx = ctx', seEnv = Map.union entries (seEnv se0) }
            (x', copy) <- if i == 0 then (\v -> (v, Nothing)) <$> specExpr seP x else liftedCopy seP entries x
            unions <- gets sUnions
            let pat' = DestructPoly.without (DestructPoly._absent g) pat
            case Erase.peelPattern unions pat' of
              A.At _ Can.PAnything -> return (([], copy, []), \b -> MExpr (mRep b) (MSeq x' b))
              _ ->
                do  p <- fitPat (mRep x') <$> specPat seP pat'
                    classes <- gets sPvClass
                    let p' = DestructPoly.atUses classes (renameMPat (Map.fromList [ (N.toChars n, "_pv" ++ show k) | (n, k) <- DestructPoly._bound g ]) p)
                    return (([ "_pv" ++ show k | (_, k) <- DestructPoly._bound g ], copy, Map.elems entries), \b -> MExpr (mRep b) (MCase x' [(p', b)]))
      modify' (\st -> st { sOnce = Once.Patterns me (map fst made) : sOnce st })
      return (foldr snd b' made)
  where
    defNameOf d = N.fromString (String.fromChars (defNameChars d))

    liftedCopy seP entries e =
      do  cid <- freshId
          e' <- specExpr seP { seClone = cid } e
          let name = moduleChars (_home (seCtx seP)) ++ "." ++ "destruct@" ++ takeWhile (/= '-') (regionText (A.toRegion pat))
          modify' (\st -> st { sDone = Map.insert cid (MDef cid name (Key (Map.elems entries)) Function [] (mRep e') (Just e') Nothing [] (Just (seClone se0)) [] [] Nothing False Nothing Nothing) (sDone st) })
          return (MExpr (mRep e') (MCall (MExpr CRef (MGlobal cid)) []), Just cid)

    renameMPat m (MPat c n) =
      MPat c $ case n of
        PVar v -> PVar (Map.findWithDefault v v m)
        PCtor a t ps -> PCtor a t (map (renameMPat m) ps)
        PRecord fs -> PRecord [ (i, Map.findWithDefault v v m, fc) | (i, v, fc) <- fs ]
        PTuple ps -> PTuple (map (renameMPat m) ps)
        PCons a b -> PCons (renameMPat m a) (renameMPat m b)
        PAlias q v -> PAlias (renameMPat m q) (Map.findWithDefault v v m)
        other -> other


-- a pattern with the classes of its parts
-- a tuple pattern takes the classes of the struct it is matched against (the recorded types of its variables may be generalized variables)
fitPat :: Class -> MPat -> MPat
fitPat c p =
  case (c, mpNode p) of
    (CStruct fs, PTuple ps) | length fs == length ps -> MPat c (PTuple (zipWith fitPat fs ps))
    -- a boxed field (a record or tuple inside a tuple is a reference there) bound to a variable whose own class is the struct: the
    -- pattern compiler unboxes it (found by the V2 differential test: `let ( r, st1 ) = f x in ( r, st1 )` with a record `st1`)
    (CRef, PVar _) | CStruct _ <- mpRep p -> p
    (CRef, PAlias _ _) | CStruct _ <- mpRep p -> p          -- the same with `as` (a record pattern, or ERASE-1's types)
    (_, PVar n) -> MPat c (PVar n)
    (_, PWild) -> MPat c PWild
    (_, PAlias q n) -> MPat c (PAlias (fitPat c q) n)
    _ -> p


specPat :: SEnv -> Can.Pattern -> SM MPat
specPat se pat0 =
  do  unions <- gets sUnions
      let pat@(A.At region p) = Erase.peelPattern unions pat0          -- ERASE-1: `C p` of an erased type is `p`
      cls <- patClass se pat
      let mk = return . MPat cls
      case p of
        Can.PAnything -> mk PWild
        Can.PVar n -> mk (PVar (N.toChars n))
        Can.PUnit -> mk PWild
        Can.PPair a b -> (\x y -> MPat cls (PTuple [x, y])) <$> specPat se a <*> specPat se b
        Can.PTriple a b c -> (\x y z -> MPat cls (PTuple [x, y, z])) <$> specPat se a <*> specPat se b <*> specPat se c
        Can.PAlias q n -> (\x -> MPat cls (PAlias x (N.toChars n))) <$> specPat se q
        Can.PRecord names ->
          do  let t = nodeType se (Recorder.patKey region p)      -- a dead row is empty, as in `patClass`: no record reaches this (DESTRUCT-poly)
              -- E2: through aliases (`onEffects router subs {processes}` on `State msg`, elm/time's manager)
              enums <- gets sEnums
              case fmap strip t of
                Just (TRecord fs Nothing) ->
                  do  fields <- forM (zip [0 :: Int ..] (Map.toList fs)) $ \(i, (k, ft)) ->
                        if k `elem` names then (\c -> [(i, N.toChars k, c)]) <$> classOfTy se (applyDefault (\v -> not (Map.member v (seEnv se))) ft) else return []
                      mk (PRecord (concat fields))
                -- (RP5) `{ top, left }` on `{ a | top : Int, left : Int }`: the slots are those of the layout the row has in the key
                Just rt@(TRecord _ (Just _))
                  | Just layout <- rowFieldsT enums (seEnv se) rt
                  , own <- ownFields rt
                  , all (\k -> Map.member k own) names ->
                      do  fields <- forM names $ \k ->
                            case lookup (N.toChars k) (zip (map fst layout) [0 :: Int ..]) of
                              Just i -> (\c -> (i, N.toChars k, c)) <$> classOfTy se (applyDefault (\v -> not (Map.member v (seEnv se))) (own Map.! k))
                              Nothing -> report ("internal: the field " ++ N.toChars k ++ " is not in the layout of its record at " ++ regionText region) >> return (0, N.toChars k, CRef)
                          mk (PRecord (List.sortOn (\(i, _, _) -> i) fields))
                _ -> report ("a record pattern on an extensible record whose row has no layout here (the row variable is not keyed by the fields of a use) at " ++ regionText region) >> mk PWild
        Can.PList ps -> foldr (\x acc -> do { x' <- specPat se x; a <- acc; return (MPat CRef (PCons x' a)) }) (return (MPat CRef PNil)) ps
        Can.PCons h t -> (\x y -> MPat cls (PCons x y)) <$> specPat se h <*> specPat se t
        Can.PBool _ b -> mk (PLit (LInt (if b then 1 else 0)))
        Can.PChr c -> mk (PLit (LChar c))
        Can.PStr s -> mk (PLit (LString (unescape (ES.toChars s))))
        Can.PInt n ->
          do  -- (ATTACH A3) a pattern is matched by the structure of the value: a number pattern at a custom type has no meaning
              custom <- customTypeOf se (Recorder.patKey region p)
              case custom of
                Just (TyCon tid _) -> report ("a number pattern at the type " ++ tid ++ " (it has fromInt, so a literal is a value of it, but a pattern cannot call a member; compare with == in an `if`), at " ++ regionText region) >> mk PWild
                _ -> mk (PLit (LInt (fromIntegral n)))
        Can.PCtor { Can._p_name = name, Can._p_index = idx, Can._p_args = cargs } ->
          do  args <- mapM (specPat se . Can._arg) cargs
              mk (PCtor (N.toChars name) (Index.toMachine idx) args)


-- `-x`: `neg` of a custom type (A3), the kernel of a sized type (SIZED), else Elm's `negate`
specNegate :: SEnv -> A.Region -> Can.Expr_ -> Can.Expr -> SM MExpr
specNegate se region e x =
  do  cls <- exprClass se region e
      x' <- specExpr se x
      key <- keyOfType se (nodeType se (Recorder.exprKey region e))
      sz <- sizedOfNode se (Recorder.exprKey region e)
      custom <- customTypeOf se (Recorder.exprKey region e)
      case custom of
        _ | Just s <- sz -> return (MExpr cls (MCall (MExpr CRef (MKernel (Sized.kernelId s "neg") (Key []))) [x']))
        -- (ATTACH A3) `-x` at a custom type is `neg x`
        Just t@(TyCon tid _) ->
          do  r <- memberClone tid "neg" (shapeType WK.Unary t)
              case r of
                Right (RClone c _ _) -> return (MExpr cls (MCall (MExpr CRef (MGlobal c)) [x']))
                Right _ -> report ("internal: neg of " ++ tid ++ " is not a function") >> return x'
                Left why -> report ("cannot specialize `-` at " ++ tid ++ ": " ++ why) >> return x'
        _ -> return (MExpr cls (MCall (MExpr CRef (MKernel "elm/core:Basics.negate" key)) [x']))


-- what Spec.WorkerWindow (ONCE-a) needs of this module
workerOps :: WorkerWindow.Ops
workerOps =
  WorkerWindow.Ops { WorkerWindow._specExpr = specExpr, WorkerWindow._wrapParams = wrapParams, WorkerWindow._appliedFn = appliedFn, WorkerWindow._isVarLike = isVarLike, WorkerWindow._drain = drain }


-- a let: local functions are lifted clones, local values are bound in order
specLet :: SEnv -> [Can.Def] -> Bool -> Can.Expr -> SM MExpr
specLet se defs isRec body@(A.At bregion _) =
  do  let ctx' = bindDefs (seCtx se) isRec defs
      let me = seClone se
      let isFun d = not (null (defArgs d)) || polyValue ctx' (seEnv se) d
      let funs = [ (defIdOf ctx' (defKeyOf d), d) | d <- defs, isFun d ]
      let srcFor d = Src ctx' d (seEnv se) (seLocals se) (Just me) (seMembers se) funs
      let locals' = Map.union (Map.fromList [ (did, srcFor d) | (did, d) <- funs ]) (seLocals se)
      let se' = se { seCtx = ctx', seLocals = Map.union (Map.fromList [ (defIdOf ctx' (defKeyOf d), srcFor d) | d <- defs, not (isFun d) ]) locals' }
      binds <- forM [ d | d <- defs, not (isFun d) ] $ \d ->
        do  v <- specExpr se' (defBody d)
            return (uniqLocal (defNameChars d) (defIdOf ctx' (defKeyOf d)), v)
      -- a polymorphic value (`let a = Debug.log "a" 1` is generalized over `number`) is evaluated once, where it is bound,
      -- like Elm's JavaScript value: the clones of the instances that the body uses become variables bound here
      let CloneId meK = me
      let hoistIds = [ (defIdOf ctx' (defKeyOf d), meK) | not isRec, [d] <- [defs], isFun d, null (defArgs d) ]
      modify' (\st -> st { sHoist = Set.union (Set.fromList hoistIds) (sHoist st) })
      b' <- specExpr se' body
      when (not (null hoistIds)) (WorkerWindow.beforeClose workerOps (map fst hoistIds))
      -- a polymorphic value that the body never uses is still evaluated (Elm evaluates it): one instance at the default
      -- type (`number` is Int), so that a `Debug.log` in it prints
      _ <- forM [ (h, d) | not isRec, [d] <- [defs], h <- hoistIds ] $ \(h, d) ->
        do  used <- gets (Map.findWithDefault Set.empty h . sHoisted)
            when (Set.null used) $
              case Map.lookup (defKeyOf d) (_defs (_typed ctx')) of
                Nothing -> return ()
                Just sch ->
                  do  let kinds = kindList sch
                      let isOuter n = Map.member n (seEnv se)
                      let own = [ (n, i) | (n, i) <- canonVars sch, not (isOuter n) ]
                      let sub = Map.fromList [ (n, defaultKind KNumber) | (n, i) <- own, i < length kinds, kinds !! i == "number" ]
                      let did = defIdOf ctx' (defKeyOf d)
                      key <- keyFor se' did sch sub isOuter
                      c <- requestClone (CKey did (Just me) key) (srcFor d)
                      let CloneId k = c
                      modify' (\st -> st { sHoisted = Map.insertWith Set.union h (Set.singleton k) (sHoisted st) })
      -- the clones the body needs (local functions, lambdas, other polymorphic values) are generated now, while the
      -- window is open, so that their uses of the value are variables too
      when (not (null hoistIds)) (drain >> WorkerWindow.beforeClose workerOps (map fst hoistIds))
      modify' (\st -> st { sHoist = Set.difference (sHoist st) (Set.fromList hoistIds) })
      _ <- return bregion
      st <- gets id
      let pvs = [ k | h <- hoistIds, k <- Set.toList (Map.findWithDefault Set.empty h (sHoisted st)) ]
      modify' (\s -> s { sOnce = Once.Values me (map CloneId pvs) : sOnce s })
      let bind k acc = MExpr (mRep acc) (MLetVal ("_pv" ++ show k) (MExpr (Map.findWithDefault (maybe CRef mdResult (Map.lookup (CloneId k) (sDone st))) ("_pv" ++ show k) (sPvClass st)) (MCall (MExpr CRef (MGlobal (CloneId k))) [])) acc)
      return (foldr bind (foldr (\(n, v) acc -> MExpr (mRep acc) (MLetVal n v acc)) b' binds) pvs)


-- a call: `f a b` where f is named (a clone, a kernel function, a constructor, a local) or computed
specCall :: SEnv -> A.Region -> Can.Expr_ -> A.Region -> Can.Expr_ -> [Can.Expr] -> SM MExpr
specCall se region resNode fregion f args =
  case f of
    Can.VarForeign _ _ _ | isWorker f -> specWorker se region fregion f args
    -- DOM-b: the overlay's browserProgram (Firmiana.Mono.BrowserProgram) is a worker with a view
    Can.VarTopLevel h n | Browser.isBrowserProgram (moduleChars h ++ "." ++ N.toChars n) -> specWorker se region fregion f args
    Can.VarForeign h n _ | Browser.isBrowserProgram (moduleChars h ++ "." ++ N.toChars n) -> specWorker se region fregion f args
    Can.Call (A.At gregion g) gargs -> specCall se region resNode gregion g (gargs ++ args)   -- (g a) b is g a b
    _ | isVarLike f -> specCall' se region resNode fregion f args
    _ ->
      do  cls <- exprClass se region resNode
          f' <- specExpr se (A.At fregion f)
          args' <- mapM (specExpr se) args
          return (MExpr cls (MCall f' args'))
  where
    isWorker (Can.VarForeign h n _) = moduleChars h ++ "." ++ N.toChars n == "elm/core:Platform.worker"
    isWorker _ = False


isVarLike :: Can.Expr_ -> Bool
isVarLike e =
  case e of
    Can.VarLocal _ -> True
    Can.VarTopLevel _ _ -> True
    Can.VarForeign {} -> True
    Can.VarDebug {} -> True
    Can.VarKernel {} -> True
    Can.VarOperator {} -> True
    Can.VarCtor {} -> True
    _ -> False                                      -- (a Binop is an expression of its own: `(f << g) x` is a computed call)


-- a call of a named function. With as many arguments as its arity it is a direct call; with fewer a partial
-- application (a lifted lambda that holds the arguments, `partialApp`); with more, a call with the first
-- ones and an unknown call of the result with the rest. A local variable is always an unknown call.
-- `resNode` is the node whose recorded type is the type of the whole expression.
specCall' :: SEnv -> A.Region -> Can.Expr_ -> A.Region -> Can.Expr_ -> [Can.Expr] -> SM MExpr
specCall' se region resNode fregion f args =
  do  ref <- resolve se fregion f
      args' <- mapM (specExpr se) args
      case ref of
        RKernel name key arity -> overrideKernelClass name <$> known arity (\as -> MCall (MExpr CRef (MKernel name key)) as) args'
        RClone c arity isVal -> known arity (cloneCall c isVal) args'
        RCtor name tag arity | arity > 0 -> known arity (\as -> MCall (MExpr CRef (MCtor name tag (Key [ ByClass (boxed (mRep a)) | a <- as ]))) as) args'
        RErased -> known 1 erasedNode args' >>= sameClass args'
        RLocal n ->
          do  cls <- exprClass se region resNode
              hcls <- exprClass se fregion f
              return (MExpr cls (MCall (MExpr hcls (MLocal n)) args'))
        RRec names -> known (length names) (\as -> MRecord (List.sortOn (\(n, _) -> (length n, n)) (zip names as))) args'
        RNone -> return unitLit
        _ -> unsupported "a call of this kind of name" region
  where
    -- ERASE-1: the value of `C x` is that of `x`, and its class too: both come from the same instance of the type's parameters
    sameClass as r =
      case as of
        [a] | mRep a /= mRep r -> report ("internal: an erased constructor changes the class of its argument at " ++ regionText region) >> return r
        _ -> return r
    known arity mk args'
      | n == arity =
          do  cls <- exprClass se region resNode
              return (MExpr cls (mk args'))
      | n < arity = partialApp se region resNode (arity - n) mk args'
      | otherwise =
          -- an over-application is one call in Elm: every argument is evaluated, left to right, before the function runs
          do  cls <- exprClass se region resNode
              CloneId k <- freshId
              let names = [ "_oa" ++ show k ++ "_" ++ show i | i <- [0 .. n - 1] ]
                  locals = [ MExpr (mRep a) (MLocal t) | (t, a) <- zip names args' ]
                  (first, rest) = splitAt arity locals
                  call = MExpr cls (MCall (MExpr CRef (mk first)) rest)
              return (foldr (\(t, a) acc -> MExpr cls (MLetVal t a acc)) call (zip names args'))
      where n = length args'
    cloneCall c isVal as
      | null as = if isVal then MGlobal c else MCall (MExpr CRef (MGlobal c)) []
      | otherwise = MCall (MExpr CRef (MGlobal c)) as


-- | ERASE-1: the constructor of an erased type applied to its argument
erasedNode :: [MExpr] -> MNode
erasedNode as =
  case as of
    [a] -> mNode a
    _ -> MLit LUnit          -- not reached: the constructor has one argument


-- a name used as a value (no arguments)
specRef :: SEnv -> A.Region -> Can.Expr_ -> SM MExpr
specRef se region e =
  do  ref <- resolve se region e
      cls <- exprClass se region e
      case ref of
        RKernel name key 0 -> return (MExpr cls (MKernel name key))
        RKernel name key arity -> kernelValue se region e name key arity
        RClone c 0 True -> return (MExpr cls (MGlobal c))
        RClone c 0 False -> return (MExpr cls (MCall (MExpr CRef (MGlobal c)) []))
        RClone c _ _ -> return (MExpr CRef (MGlobal c))           -- a function used as a value: a closure (CGen)
        RLocal n ->
          do  when (take 3 n == "_pv") (modify' (\st -> st { sPvClass = Map.insert n cls (sPvClass st) }))
              return (MExpr cls (MLocal n))
        RCtor name tag 0 -> return (MExpr cls (MCtor name tag (Key [])))
        RCtor name tag arity -> partialApp se region e arity (\as -> MCall (MExpr CRef (MCtor name tag (Key [ ByClass (boxed (mRep a)) | a <- as ]))) as) []
        RErased -> partialApp se region e 1 erasedNode []     -- ERASE-1: `C` as a function is `\x -> x`
        RLit l -> return (MExpr cls (MLit l))
        RRec [] -> return (MExpr cls (MRecord []))
        RRec names -> partialApp se region e (length names) (\as -> MRecord (List.sortOn (\(n, _) -> (length n, n)) (zip names as))) []
        RNone -> return unitLit


-- | COMPAT-1: a kernel function used as a value (`negate`, `(+)`) is one top-level clone per kernel, key and classes, so
-- that every use is the same function object and `==` on it is True by the identity test, as in Elm (one JavaScript
-- function). It captures nothing, so it is a top-level clone, not a lambda lifted out of the clone of its first use.
kernelValue :: SEnv -> A.Region -> Can.Expr_ -> String -> Key -> Int -> SM MExpr
kernelValue se region e name key arity =
  case nodeType se (Recorder.exprKey region e) >>= peelFun arity of
    Nothing -> partialApp se region e arity (\as -> MCall (MExpr CRef (MKernel name key)) as) []
    Just (ptys, rty) ->
      do  pcls <- mapM (classOfTy se) ptys
          rcls <- classOfTy se rty
          known <- gets sKernelValues
          case Map.lookup (name, key, pcls, rcls) known of
            Just c -> return (MExpr CRef (MGlobal c))
            Nothing ->
              do  wid <- freshId
                  let CloneId k = wid
                  let ps = [ ("_kv" ++ show k ++ "_" ++ show i, c) | (i, c) <- zip [0 :: Int ..] pcls ]
                  let body = MExpr rcls (MCall (MExpr CRef (MKernel name key)) [ MExpr c (MLocal p) | (p, c) <- ps ])
                  modify' (\st -> st { sDone = Map.insert wid (MDef wid (name ++ "@value") (Key []) Function ps rcls (Just body) Nothing [] Nothing [] [] Nothing False Nothing Nothing) (sDone st)
                                     , sKernelValues = Map.insert (name, key, pcls, rcls) wid (sKernelValues st) })
                  return (MExpr CRef (MGlobal wid))


-- | a lambda expression: a lifted clone of its own (its free variables are found by the code generator, as for
-- a local function) and the value is that clone used as a value
specLambda :: SEnv -> A.Region -> [Can.Pattern] -> Can.Expr -> SM MExpr
specLambda se region pats body =
  do  lamId <- freshId
      let se' = se { seClone = lamId }
      ps <- forM (zip [0 :: Int ..] pats) (param se')
      body0 <- specExpr se' body
      body' <- wrapParams se' (zip pats ps) body0
      resType <- resultTypeOf se' body
      modify' (\st -> st { sDone = Map.insert lamId (MDef lamId (lambdaName se region) (Key []) Function ps (mRep body') (Just body') Nothing [] (Just (seClone se)) [] [] Nothing False Nothing resType) (sDone st) })
      return (MExpr CRef (MGlobal lamId))


-- | a clone of `arity` parameters that applies the value of the field
appliedFn :: SEnv -> String -> Int -> Can.Expr -> SM CloneId
appliedFn se name arity fieldExpr@(A.At region e) =
  case nodeType se (Recorder.exprKey region e) >>= peelFun arity of
    Nothing -> report ("the `" ++ name ++ "` of Platform.worker is not a function of " ++ show arity ++ " arguments at " ++ regionText region) >> freshId
    Just (ptys, rty) ->
      do  fid <- freshId
          let se' = se { seClone = fid }
          pcls <- mapM (classOfTy se) ptys
          rcls <- classOfTy se rty
          resType <- customResult se rty
          f <- specExpr se' fieldExpr
          let ps = [ ("_w" ++ show i, c) | (i, c) <- zip [0 :: Int ..] pcls ]
          let body = MExpr rcls (MCall f [ MExpr c (MLocal p) | (p, c) <- ps ])
          modify' (\st -> st { sDone = Map.insert fid (MDef fid name (Key []) Function ps rcls (Just body) Nothing [] (Just (seClone se)) [] [] Nothing False Nothing resType) (sDone st) })
          return fid



-- Platform.worker { init = \flags -> ..., ... }: the init lambda becomes a clone of its own; update and
-- subscriptions are never run (commands are ignored, STAGE3-PLAN R9)
specWorker :: SEnv -> A.Region -> A.Region -> Can.Expr_ -> [Can.Expr] -> SM MExpr
specWorker se region fregion f args =
  case args of
    [A.At _ (Can.Record fields)] | [initField] <- [ x | (k, x) <- Map.toList fields, N.toChars k == "init" ] ->
      do  _ <- return fregion
          let call = Can.Call (A.At fregion f) args
              browser = case f of
                          Can.VarTopLevel h n -> Browser.isBrowserProgram (moduleChars h ++ "." ++ N.toChars n)
                          Can.VarForeign h n _ -> Browser.isBrowserProgram (moduleChars h ++ "." ++ N.toChars n)
                          _ -> False
              view = if browser then [ (kid, x) | (kid, name) <- Browser.extraFields, (k, x) <- Map.toList fields, N.toChars k == name ] else []
          cls <- exprClass se region call
          -- E1 step 2: the class of the program's `msg` (`Program flags model msg`), the key of the effect managers
          case fmap strip (nodeType se (Recorder.exprKey region call)) of
            Just (TCon _ _ [_, _, msgT]) | not noStepper ->
              do  mc <- classOfTy se msgT
                  modify' (\st -> st { sAppMsg = Just (boxed mc) })
            _ -> return ()
          -- E3b (docs/E3-PORTS-DESIGN.md D11): flags other than () travel as the exact type in one more part of the worker's key
          -- (Firmiana.Mono.PortDesc), which the C generator decodes with the port decoder of that type; () flags keep the key unchanged
          flagsPart <-
            case fmap strip (nodeType se (Recorder.exprKey region call)) of
              -- DOM-b: inside the overlay's Browser.element (document, application) the flags are a variable of its scheme: its type comes from the key
              Just (TCon _ _ [flagsT@(TVar _ _ _), _, _]) | browser ->
                case mtypeOf (seEnv se) flagsT of
                  Right TyUnit -> return []
                  Right t | Just _ <- PortDesc.portDesc t -> return [PortDesc.flagsKeyPart t]
                  Right _ -> do report ("main is a browser program whose flags type is not one the C generator can decode at " ++ regionText region)
                                return []
                  Left why -> unknownFlags why
              Nothing | browser -> unknownFlags "the call has no recorded type"
              Just (TCon _ _ [flagsT, _, _]) | not (unitFlags flagsT) ->
                case mtypeOf (seEnv se) flagsT of
                  Right t | Just _ <- PortDesc.portDesc t -> return [PortDesc.flagsKeyPart t]
                  _ -> do report ("main is a Platform.worker whose flags type is not one the C generator can decode at " ++ regionText region)
                          return []
              _ -> return []
          key <- if browser then return (Key flagsPart)
                 else do ref <- resolve se fregion f
                         return (case ref of { RKernel _ (Key ps) _ -> Key (ps ++ flagsPart); _ -> Key flagsPart })
          -- E1 step 3: update and subscriptions are cloned after the rest of the program (`workerPhase`: the existing clones keep their ids)
          let stepperFields =
                case ([ x | (k, x) <- Map.toList fields, N.toChars k == "update" ], [ x | (k, x) <- Map.toList fields, N.toChars k == "subscriptions" ]) of
                  ([u], [sb]) | not noStepper -> Just (se, u, sb, view)
                  _ -> Nothing
          -- COMPAT-FIX1 (6): noted by its init clone; Spec.WorkerPick makes main's call the one workerPhase clones
          maybe (return ()) WorkerPick.beginWorker stepperFields
          initId <- case initField of
            A.At _ (Can.Lambda [pat] initBody) ->
              do  i <- freshId
                  p <- param se (0, pat)
                  body' <- specExpr (se { seClone = i }) initBody
                  let def = MDef i "init" (Key []) Function [p] (mRep body') (Just body') Nothing [] (Just (seClone se)) [] [] Nothing False Nothing Nothing
                  modify' (\s -> s { sDone = Map.insert i def (sDone s) })
                  return i
            -- COMPAT-a E: any other function (`init = start 21`) is applied to the flags in a clone of its own
            _ -> appliedFn se "init" 1 initField
          maybe (return ()) (const (WorkerPick.endWorker initId)) stepperFields
          return (MExpr cls (MCall (MExpr CRef (MKernel "elm/core:Platform.worker" key)) [MExpr CRef (MGlobal initId)]))
    _ -> unsupported "Platform.worker without a literal record with an `init` field" region
  where
    -- FLAGS-DOC: never dropped in silence: `init` would run with a zero word for its flags
    unknownFlags why =
      do  report ("internal: the flags type of a browser program is not known exactly (" ++ why ++ ") at " ++ regionText region)
          return []


-- | flags the worker can run without: `()`, or a free variable (no value is ever decoded)
unitFlags :: TType -> Bool
unitFlags t = case t of { TUnit -> True; TVar _ _ _ -> True; _ -> False }
