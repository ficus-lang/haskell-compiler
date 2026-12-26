{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.Members
  ( hiddenMembers
  , memberRef
  , memberClone
  , wellKnownRef
  , sizedLiteral
  , derivedRef
  , wellKnownDerived
  , vectorSortMember
  )
  where


-- Firmiana.Mono.Spec: members: the choice of a member at a use, built-in, container and derived members.


import Control.Monad (forM, when)
import Control.Monad.State.Strict (gets, modify')
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import qualified AST.BitOps as BitOps
import qualified AST.Canonical as Can
import qualified AST.Constraints as Constraints
import qualified AST.IterMembers as IterMembers
import qualified AST.Prim.Name as N
import qualified AST.WellKnown as WK
import Firmiana.Mono.Class
import Firmiana.Mono.RowShape (substShape)
import Firmiana.Mono.Ir
import Firmiana.Mono.Kernel
import qualified Firmiana.Mono.Sized as Sized
import qualified Firmiana.ResolveTrace as ResolveTrace
import qualified Firmiana.Mono.BuiltinMembers as BuiltinMembers
import Firmiana.Mono.Overlay (overlayModuleName, vectorModuleId, vectorTypeName)
import qualified Firmiana.Mono.Members as Members
import qualified Firmiana.Mono.ContainerMembers as ContainerMembers
import qualified Firmiana.Mono.Derived as Derived
import qualified Reporting.Annotation as A
import Type.Dump (Ctx(..), defKeyOf, regionText)
import Type.Readout

import Firmiana.Mono.Spec.Base (Env, CKey(..), Src(..), S(..), SM, SEnv(..), report, freshId, defArgs, Ref(..))
import Firmiana.Mono.Spec.Types (shapeType, classOfM, boxed, mtypeOf, peelFun)
import Firmiana.Mono.Spec.Keys (requestClone, keyForM)



-- (ATTACH A2) the clone of the member function for each hidden parameter, under the name the body uses
hiddenMembers :: String -> Can.Def -> TType -> Env -> [Constraints.Hidden] -> SM (Map.Map String Ref)
hiddenMembers did def scheme env hidden =
  do  let (types, _) = Members.peel (length hidden) scheme
      refs <- forM (zip3 hidden (Members.subjectNames def scheme) types) $ \(Constraints.Hidden var member local, subject, tipe) ->
        do  let what = "the constraint `" ++ var ++ " has " ++ N.toChars member ++ "` of " ++ did
            case (subject >>= \n -> Map.lookup n env, mtypeOf env tipe) of
              (Just (ByType st), Right mtype) ->
                do  r <- memberRef st (N.toChars member) mtype
                    case r of
                      Left why -> report ("cannot specialize " ++ what ++ ": " ++ why) >> return (N.toChars local, RNone)
                      Right ref -> return (N.toChars local, ref)
              (_, Left why) -> report ("cannot specialize " ++ what ++ ": " ++ why) >> return (N.toChars local, RNone)
              _ -> report ("cannot specialize " ++ what ++ ": the type of `" ++ var ++ "` is not known here") >> return (N.toChars local, RNone)
      return (Map.fromList refs)


-- (ATTACH A3) the function that stands for the member `member` of the exact type `st`, called at the exact member type
-- `mtype`: the clone of the member of a custom type, or for a built-in type (and for `eq` of a custom type that has no such
-- member) the kernel function or definition of elm/core that the member is (AST.WellKnown, the table of the built-in types)
memberRef :: MType -> String -> MType -> SM (Either String Ref)
memberRef st member mtype =
  do  tops <- gets sTops
      unions <- gets sUnions
      -- (JS-d2, risk 1) the choice for the trace of Firmiana.ResolveTrace (nothing is written without FMN_RESOLVE_TRACE)
      let found = memberRef1 tops unions st member mtype
      if ResolveTrace.enabled
        then ResolveTrace.emit [ "c\t" ++ member ++ "\t" ++ traceHead st ++ "\t" ++ traceChoice tops unions st member ] found
        else found


-- (JS-d2) the head of a type and the choice of memberRef, for the trace
traceHead :: MType -> String
traceHead st =
  case st of
    TyCon tid _ -> tid
    TyTuple _ -> "(tuple)"
    TyRecord _ -> "(record)"
    TyFun _ _ -> "(fun)"
    TyUnit -> "(unit)"


traceChoice :: Map.Map String Src -> Map.Map String UnionShape -> MType -> String -> String
traceChoice tops unions st member =
  case st of
    TyCon tid _ | Just _ <- Sized.sizedEnabled unions tid ->
      if Sized.memberOp member /= Nothing || Map.member (tid ++ "$$" ++ member) tops then "member" else "builtin"
    TyCon tid _ | Map.member (tid ++ "$$" ++ member) tops -> "member"
    _ -> "builtin"


memberRef1 :: Map.Map String Src -> Map.Map String UnionShape -> MType -> String -> MType -> SM (Either String Ref)
memberRef1 tops unions st member mtype =
      case st of
        -- SIZED: the members of a sized type are kernels (the overlay's bodies only give the types)
        TyCon tid _ | Just s <- Sized.sizedEnabled unions tid ->
          case Sized.memberOp member of
            Just op -> return (sizedKernelRef s op)
            -- (A5c) `zero`: a real member of the overlay (the literal 0 at the type)
            Nothing | Map.member (tid ++ "$$" ++ member) tops -> memberClone tid member mtype
            -- (A4b) `hash`: the structural hash of the scalar; (A4c) `toString`, `minValue`, `maxValue`
            Nothing | member `elem` ["hash", "toString", "minValue", "maxValue"] -> builtinMember st member
            Nothing -> return (Left ("the type " ++ Sized.typeName s ++ " has no member `" ++ member ++ "`"))
        TyCon tid _ | Map.member (tid ++ "$$" ++ member) tops -> memberClone tid member mtype
        -- (ITER-d) `toIter` and `fromIter` of a built-in container: the conversion of the core `Iter` at the exact type
        TyCon tid _ | Just f <- IterMembers.conversion tid member ->
          memberCloneAt member ("author/project:Iter." ++ f) mtype
        _ -> builtinMember st member


-- the clone of the member `member` of the custom type `tid`
memberClone :: String -> String -> MType -> SM (Either String Ref)
memberClone tid member =
  memberCloneAt member (tid ++ "$$" ++ member)


-- the clone of the definition `mid`, which is the member `member`, at the member's type
memberCloneAt :: String -> String -> MType -> SM (Either String Ref)
memberCloneAt member mid mtype =
  do  tops <- gets sTops
      case Map.lookup mid tops of
        Nothing -> return (Left ("the type " ++ takeWhile (/= '$') mid ++ " has no such member"))
        -- (A4b) a derived `compare` or `hash`: the kernel at the exact type, generated by the C helpers
        Just msrc
          | Derived.isDerivedStub (srcDef msrc)
          , Just (kernel, arity) <- Derived.derivedKernel member
          , TyFun subject _ <- mtype ->
              do  when (member `elem` Derived.structuralMembers) (derivedAt member subject)
                  return (Right (RKernel kernel (Key [ByType subject]) arity))
        Just msrc ->
          do  let mdef = srcDef msrc
              let mhidden = Constraints.hiddenCount mdef
              case Map.lookup (defKeyOf mdef) (_defs (_typed (srcCtx msrc))) of
                Nothing -> return (Left ("no scheme recorded for " ++ mid))
                Just mscheme ->
                  case Members.matchM (snd (Members.peel mhidden mscheme)) mtype of
                    Left why -> return (Left why)
                    Right subst ->
                      do  key <- keyForM mid mscheme subst
                          c <- requestClone (CKey mid Nothing key) msrc
                          let arity = length (defArgs mdef) - mhidden
                          return (Right (RClone c arity (arity == 0 && mhidden == 0)))


-- the members of the built-in types are the primitives of elm/core at the exact type: no call, and the generated C is the
-- one of the operator (`add` of Int is the kernel `Basics.add` at the key [Int])
builtinMember :: MType -> String -> SM (Either String Ref)
builtinMember st member =
  do  enums <- gets sEnums
      tops <- gets sTops
      let numKey = Key [ByType st]
      let kernel cid key =
            case kernelArity cid of
              Just arity -> return (Right (RKernel cid key arity))
              Nothing -> return (Left ("`" ++ cid ++ "` is not in the kernel table"))
      let basics n = "elm/core:Basics." ++ n
      case member of
        "add" -> kernel (basics "add") numKey
        "sub" -> kernel (basics "sub") numKey
        "mul" -> kernel (basics "mul") numKey
        "pow" -> kernel (basics "pow") numKey
        "neg" -> kernel (basics "negate") numKey
        "abs" ->
          case Map.lookup (basics "abs") tops of
            Just src -> (\c -> Right (RClone c 1 False)) <$> requestClone (CKey (basics "abs") Nothing numKey) src
            Nothing -> return (Left "`Basics.abs` has no definition")
        -- (A4b) the parts of a built-in type may have their own member (A3b's table, or a derived one)
        "compare" -> containerMembers (basics "compare") "compare" st >> kernel (basics "compare") numKey
        "eq" -> containerMembers (basics "eq") "eq" st >> kernel (basics "eq") numKey
        "hash" -> containerMembers Derived.hashKernelId "hash" st >> kernel Derived.hashKernelId numKey
        -- (A4c) `toString`: Debug.toString at the exact type (structural all the way down: no member of a part is called)
        "toString" -> kernel BuiltinMembers.toStringKernelId numKey
        -- (A4c) the enumeration members of Bool, Order, Int and the sized integers: definitions of the overlay
        _ | Just did <- BuiltinMembers.enumMemberDef st member ->
              case Map.lookup did tops of
                Just src ->
                  do  let arity = length (defArgs (srcDef src))
                      c <- requestClone (CKey did Nothing (Key [])) src
                      return (Right (RClone c arity (arity == 0)))
                Nothing -> return (Left ("`" ++ did ++ "` has no definition"))
        -- (BITOPS) `and`, `or`, `xor` and the shifts of `Int`: the kernels of `Bitwise64`
        _ | BitOps.isMember member, st == TyCon "elm/core:Basics.Int" [] -> kernel ("elm/core:Bitwise64." ++ member) (Key [])
        "div" -> kernel (basics "fdiv") (Key [])
        "idiv" -> kernel (basics "idiv") (Key [])
        "mod" -> kernel (basics "modBy") (Key [])
        "rem" -> kernel (basics "remainderBy") (Key [])
        "fromFloat" | st == TyCon "elm/core:Basics.Float" [] ->
          case Map.lookup (basics "identity") tops of
            Just src -> (\c -> Right (RClone c 1 False)) <$> requestClone (CKey (basics "identity") Nothing (Key [ByClass CF64])) src
            Nothing -> return (Left "`Basics.identity` has no definition")
        "fromInt"
          | st == TyCon "elm/core:Basics.Float" [] -> kernel (basics "toFloat") (Key [])
          | otherwise ->
              case Map.lookup (basics "identity") tops of
                Just src -> (\c -> Right (RClone c 1 False)) <$> requestClone (CKey (basics "identity") Nothing (Key [ByClass CI64])) src
                Nothing -> return (Left "`Basics.identity` has no definition")
        -- (A5c) the built-in `zero` of Int and Float
        "zero" | st == TyCon "elm/core:Basics.Int" [] -> return (Right (RLit (LInt 0)))
        "zero" | st == TyCon "elm/core:Basics.Float" [] -> return (Right (RLit (LFloat 0)))
        "append" ->
          case st of
            TyCon "elm/core:List.List" [e] -> kernel (basics "append") (Key [ByApp (AList (boxed (classOfM enums e)))])
            _ -> kernel (basics "append") (Key [ByApp AStr])
        _ -> return (Left ("the type " ++ mtypeText st ++ " has no member `" ++ member ++ "`"))


-- (ATTACH A3) an operator or a function of Basics at a custom type that has the member behind it: the clone of the member
-- (`a + b` at `Money` is `Money.add a b`, a direct call; `compare`, `==`, `negate`, `abs`, `++`, `/`, `//`, `modBy`, `remainderBy` the same).
-- The first parameter of the instance of the callee is the type.  `Nothing`: not such a use.
wellKnownRef :: SEnv -> String -> Maybe TType -> SM (Maybe Ref)
wellKnownRef se cid inst =
  case (WK.operatorMember cid, inst >>= peelFun 1) of
    (Just member, Just ([first], _)) | Right t <- mtypeOf (seEnv se) first ->
      do  tops <- gets sTops
          unions <- gets sUnions
          case t of
            -- SIZED: an operator at a sized type is its kernel
            TyCon tid _ | Just s <- Sized.sizedEnabled unions tid, Just op <- Sized.operatorOp cid ->
              case sizedKernelRef s op of
                Right ref -> return (Just ref)
                Left why -> report ("cannot specialize `" ++ cid ++ "` at " ++ mtypeText t ++ ": " ++ why) >> return (Just RNone)
            -- (A4b) a derived `compare`: `compare`, `<`, `>`, `<=`, `>=` are the kernels at the exact type (the C helper)
            TyCon tid _ | Just src <- Map.lookup (tid ++ "$$" ++ member) tops, Derived.isDerivedStub (srcDef src), Just arity <- kernelArity cid ->
              do  derivedAt member t
                  return (Just (RKernel cid (Key [ByType t]) arity))
            TyCon tid _ | Map.member (tid ++ "$$" ++ member) tops ->
              if cid `elem` derived
                then return Nothing
                else
                  do  let shape = maybe WK.Binary id (WK.shapeOf member)
                      r <- memberClone tid member (shapeType shape t)
                      case r of
                        Left why -> report ("cannot specialize `" ++ cid ++ "` at " ++ mtypeText t ++ ": " ++ why) >> return (Just RNone)
                        Right ref -> return (Just ref)
            -- a relaxed `/ // modBy remainderBy` inside a generic function (`a has div`) at Float or Int: its instance type is the
            -- variable, which does not match the scheme of the kernel function (Float -> Float -> Float), so say which member it is
            _ | isVar first, member `elem` ["div", "idiv", "mod", "rem"], t `elem` [TyCon "elm/core:Basics.Float" [], TyCon "elm/core:Basics.Int" []] ->
              do  r <- builtinMember t member
                  case r of
                    Left why -> report ("cannot specialize `" ++ cid ++ "` at " ++ mtypeText t ++ ": " ++ why) >> return (Just RNone)
                    Right ref -> return (Just ref)
            _ ->
              do  containerMembers cid member t
                  return Nothing
    _ -> return Nothing
  where
    isVar ty = case ty of { TVar {} -> True; TAlias _ _ _ real -> isVar real; _ -> False }


-- | (A3b) `==` and the comparisons at a type that holds custom types with the member (a list, tuple, record, `Maybe`, `Dict`, a
-- custom type with one in a field): the structural helpers of the C generator call the member of each such type, so its clone
-- is requested here and recorded in `sMemberTable` (docs/A3B-PLAN.md section 2).  A sized type inside is a scalar of the
-- structural code (Word64 is compared unsigned there).
containerMembers :: String -> String -> MType -> SM ()
containerMembers cid member t =
  when (member `elem` ["eq", "compare", "hash"]) $
    do  -- (A3b review A3) the walk runs once per (member, exact type), not once per use
        walked <- gets (Set.member (member, t) . sWalked)
        when (not walked) $
          do  modify' (\s -> s { sWalked = Set.insert (member, t) (sWalked s) })
              tops <- gets sTops
              unions <- gets sUnions
              let has tid = Map.member (tid ++ "$$" ++ member) tops
                  skip tid = Sized.sizedEnabled unions tid /= Nothing
              case ContainerMembers.membersInside has skip unions t of
                Left _ -> report ("`" ++ operatorText cid member ++ "` on the type `" ++ Derived.mtypeSource t ++ "`, which is used at another argument inside itself (non-regular recursion), is not supported by the C generator")
                Right ts -> mapM_ (containerMember member) ts


-- the operator or function of a use, as the program writes it (for the messages)
operatorText :: String -> String -> String
operatorText cid member =
  case lookup cid [ ("elm/core:Basics." ++ n, o) | (n, o) <- [("eq", "=="), ("neq", "/="), ("lt", "<"), ("gt", ">"), ("le", "<="), ("ge", ">="), ("compare", "compare")] ] of
    Just o -> o
    Nothing -> member


-- | (A4b) a derived `compare` or `hash` at an exact type: recorded for the C generator, and the parts of the type are walked
-- for their own members (a part with a written member gets its clone in the table, a part with a derived one is recorded
-- in turn)
--
-- (A4bf, review M1) A type used at growing arguments through other types (`type A a = A a (B (List a))`, `type B a = B (A a)`)
-- reaches a new exact type at every step.  The deriver refuses such a group (Canonicalize.DeriveChecks); this bound is the
-- backstop, like A3's bound in `ContainerMembers.membersInside`: more than `Derived.derivedDepthLimit` nested exact types
-- stops the walk with a report on the outermost type.
derivedAt :: String -> MType -> SM ()
derivedAt member t =
  do  known <- gets (Set.member (member, t) . sDerived)
      path <- gets sDerivedPath
      when (not known) $
        if length path >= Derived.derivedDepthLimit then
          report (Derived.nonRegularText member (last path) t)
        else
          do  modify' (\s -> s { sDerived = Set.insert (member, t) (sDerived s), sDerivedPath = t : path })
              unions <- gets sUnions
              mapM_ (containerMembers (memberCid member) member) (Derived.fieldTypes unions t)
              modify' (\s -> s { sDerivedPath = path })
  where
    memberCid m = if m == "hash" then Derived.hashKernelId else "elm/core:Basics." ++ m


containerMember :: String -> MType -> SM ()
containerMember member st =
  case st of
    TyCon tid _ ->
      do  known <- gets (Map.member (member, st) . sMemberTable)
          when (not known) $
            do  let shape = memberShape member
                r <- memberClone tid member (shapeType shape st)
                case r of
                  Right (RClone c arity _) | arity == memberArity member -> record c
                  Right (RClone c arity isVal) -> etaMember tid member st c arity isVal >>= record
                  Right (RKernel _ _ _) -> return ()       -- (A4b) a derived member: recorded by derivedAt
                  Right _ -> report ("internal: the `" ++ member ++ "` member of " ++ mtypeText st ++ " is not a clone")
                  Left why -> report ("cannot specialize the `" ++ member ++ "` member of " ++ mtypeText st ++ ", which `==`, `compare` or `hash` of a type that holds it calls: " ++ why)
    _ -> return ()
  where
    record :: CloneId -> SM ()
    record c = modify' (\s -> s { sMemberTable = Map.insert (member, st) c (sMemberTable s) })


-- the number of parameters of a member the structural helpers call (`hash` takes one)
memberArity :: String -> Int
memberArity member =
  if member == "hash" then 1 else 2


-- the shape of a member the structural helpers call (`hash` is not a well known name: its built-in shape)
memberShape :: String -> WK.Shape
memberShape member =
  maybe WK.Binary id (WK.builtinShapeOf member)


-- | (A3b) a member not written with two parameters (`compare = byKey`, `compare (V a) = \(V b) -> ...`): a clone of two
-- parameters that applies it, so that the C helpers always make a direct call of two arguments
etaMember :: String -> String -> MType -> CloneId -> Int -> Bool -> SM CloneId
etaMember tid member st c arity isVal =
  do  enums <- gets sEnums
      w <- freshId
      let cls = classOfM enums st
          res = classOfM enums (TyCon (case member of { "eq" -> "elm/core:Basics.Bool"; "hash" -> "elm/core:Basics.Int"; _ -> "elm/core:Basics.Order" }) [])
          params = take (memberArity member) [ ("_ma", cls), ("_mb", cls) ]
          locals = [ MExpr k (MLocal n) | (n, k) <- params ]
          (first, rest) = splitAt arity locals
          inner
            | null first = if isVal then MGlobal c else MCall (MExpr CRef (MGlobal c)) []
            | otherwise = MCall (MExpr CRef (MGlobal c)) first
          body = if null rest then MExpr res inner else MExpr res (MCall (MExpr CRef inner) rest)
      modify' (\s -> s { sDone = Map.insert w
                         (MDef { mdClone = w, mdName = tid ++ "$$" ++ member ++ "$eta", mdKey = Key [], mdKind = Function
                               , mdParams = params, mdResult = res, mdBody = Just body, mdInit = Nothing, mdNeeds = []
                               , mdLifted = Nothing, mdVars = [], mdOwn = [], mdTwin = Nothing, mdCapsOwned = False, mdToken = Nothing, mdResType = Nothing })
                         (sDone s) })
      return w


-- (SIZED) the kernel of an operation of a sized type
sizedKernelRef :: Sized.Sized -> String -> Either String Ref
sizedKernelRef s op =
  let cid = Sized.kernelId s op
  in case kernelArity cid of
       Just arity -> Right (RKernel cid (Key []) arity)
       Nothing -> Left ("`" ++ cid ++ "` is not in the kernel table")


-- (SIZED) an integer literal at a sized type: checked against the range at compile time, held as the constant (a Float32 beyond
-- 2^24 is converted at run time so that it is rounded as C rounds)
sizedLiteral :: SEnv -> Sized.Sized -> Bool -> Integer -> A.Region -> Class -> SM MExpr
sizedLiteral se s negated n region cls =
  case Sized.literalValue s negated n of
    Left why ->
      do  report ("@@ INTEGER OUT OF RANGE\n" ++ regionText region ++ " in " ++ seDid se ++ "\n\n" ++ why)
          return (MExpr cls (MLit (LInt 0)))
    Right v
      | Sized.isFloat s ->
          if Sized.literalNeedsCall s v
            then return (MExpr cls (MCall (MExpr CRef (MKernel (Sized.kernelId s "fromInt") (Key []))) [MExpr CI64 (MLit (LInt v))]))
            else return (MExpr cls (MLit (LFloat (fromIntegral v))))
      | otherwise -> return (MExpr cls (MLit (LInt v)))


-- | (A4b) a reference to a derived `compare` or `hash` (`List.sortWith Color.compare`, `Color.hash c`): the kernel at the exact
-- type of its subject, as `memberClone` gives it
derivedRef :: SEnv -> String -> Maybe TType -> SM (Maybe Ref)
derivedRef se cid inst =
  do  tops <- gets sTops
      case (Map.lookup cid tops, break (== '$') cid) of
        (Just src, (tid, '$' : '$' : member))
          | Derived.isDerivedStub (srcDef src)
          , Just (kernel, arity) <- Derived.derivedKernel member
          -- (the hidden parameters of the constraints `a has m` come first in the instance)
          , Just (ps@(_ : _), _) <- inst >>= peelFun (Constraints.hiddenCount (srcDef src) + 1)
          , Right t <- mtypeOf (seEnv se) (last ps) ->
              do  when (member `elem` Derived.structuralMembers) (derivedAt member t)
                  return (Just (RKernel kernel (Key [ByType t]) arity))
          | Derived.isDerivedStub (srcDef src), Just _ <- Derived.derivedKernel member ->
              do  report ("internal: no exact type for the derived member " ++ tid ++ "." ++ member)
                  return (Just RNone)
        _ -> return Nothing


-- the functions that are not the member itself but are made from it (the overlay: FmnOverlay.fmnLt ...)
derived :: [String]
derived =
  [ "elm/core:Basics.lt", "elm/core:Basics.gt", "elm/core:Basics.le", "elm/core:Basics.ge", "elm/core:Basics.neq" ]


-- | `<`, `>`, `<=`, `>=` at a type with `compare`, `/=` at a type with `eq`: the definition in the overlay
wellKnownDerived :: SEnv -> String -> Maybe TType -> SM (Maybe String)
wellKnownDerived se cid inst =
  case (lookup cid table, inst >>= peelFun 1) of
    (Just (member, name), Just ([first], _)) | Right (TyCon tid _) <- mtypeOf (seEnv se) first ->
      do  tops <- gets sTops
          return (if Map.member (tid ++ "$$" ++ member) tops then Just ("author/project:" ++ overlayModuleName ++ "." ++ name) else Nothing)
    _ -> return Nothing
  where
    table =
      [ ("elm/core:Basics.lt", ("compare", "fmnLt")), ("elm/core:Basics.gt", ("compare", "fmnGt"))
      , ("elm/core:Basics.le", ("compare", "fmnLe")), ("elm/core:Basics.ge", ("compare", "fmnGe"))
      , ("elm/core:Basics.neq", ("eq", "fmnNeq")) ]


-- | (H21 and ATTACH A3) `Vector.sort` and `Vector.sortPerm` (the kernels compare structurally) at an element type that has a `compare`
-- member inside (a custom type with its own `compare`, a tuple, record or list holding one, or Word64, whose order is not the signed one):
-- the definitions `sortMember`/`sortPermMember` of the Vector overlay, which sort with `compare`, so that the member is called (or the
-- error of `wellKnownRef` is given for a type that holds one inside). `List.sort` and `List.sortBy` go through these two.
vectorSortMember :: SEnv -> String -> Maybe TType -> SM (Maybe String)
vectorSortMember se cid inst =
  case (List.stripPrefix vectorModuleId cid, inst >>= peelFun 1) of
    (Just n, Just ([first], _))
      | n `elem` ["sort", "sortPerm"], Right (TyCon vt [e]) <- mtypeOf (seEnv se) first, vt == vectorTypeName ->
          do  on <- gets sVector
              tops <- gets sTops
              unions <- gets sUnions
              -- (A4b, A3b review A2) an element that holds only derived `compare` members is sorted by the kernel: its
              -- comparator is the C helper at the element type, so the members inside are requested here first (the kernel
              -- sort does not go through wellKnownRef); a written member or Word64 inside keeps the overlay's sortMember
              case (on, holdsMember tops unions "compare" e) of
                (True, Just _)
                  | holdsMember (Map.filter (not . Derived.isDerivedStub . srcDef) tops) unions "compare" e /= Nothing ->
                      return (Just (vectorModuleId ++ n ++ "Member"))
                  | otherwise ->
                      containerMembers "elm/core:Basics.compare" "compare" e >> return Nothing
                _ -> return Nothing
    _ -> return Nothing


-- a custom type with the member inside an exact type (its type arguments, tuple and record parts, and the constructor fields of
-- custom types, followed through aliases (already expanded in the unions) and across modules): the path of type names from the
-- type to the one with the member.  A type is entered once (`seen`), so recursive and mutually recursive types end.
holdsMember :: Map.Map String a -> Map.Map String UnionShape -> String -> MType -> Maybe [String]
holdsMember tops unions member t0 = fst (go Set.empty [] t0)
  where
    go seen path t =
      case t of
        -- SIZED: a sized type is held as a scalar, which the structural code treats right (but Word64, held as signed bits, in an order)
        TyCon tid _
          | Just sz <- Sized.sizedEnabled unions tid -> (if member == "compare" && Sized.wordWithoutStructuralOrder sz then Just (reverse (tid : path)) else Nothing, seen)
        TyCon tid args
          | Map.member (tid ++ "$$" ++ member) tops -> (Just (reverse (tid : path)), seen)
          | otherwise ->
              case goAll seen path args of
                (Just r, seen') -> (Just r, seen')
                (Nothing, seen')
                  | Set.member tid seen' -> (Nothing, seen')
                  | otherwise ->
                      case Map.lookup tid unions of
                        Just u -> goAll (Set.insert tid seen') (tid : path) [ f | (_, _, fs) <- usCtors u, f <- map (subst args) fs ]
                        Nothing -> (Nothing, seen')
        TyTuple xs -> goAll seen path xs
        TyRecord fs -> goAll seen path (map snd fs)
        _ -> (Nothing, seen)
    goAll seen _ [] = (Nothing, seen)
    goAll seen path (x : xs) =
      case go seen path x of
        (Just r, seen') -> (Just r, seen')
        (Nothing, seen') -> goAll seen' path xs
    -- the parameters of a union are `TyCon "#i" []`
    subst = substShape
