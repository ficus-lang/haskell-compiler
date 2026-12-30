{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.CGen.StaticData
  ( SV
  , Check
  , staticOn
  , staticIds
  , staticClosureClones
  , staticSection
  , verifyChecks
  )
  where


-- Firmiana H22-2 (docs/H22-DESIGN.md sections 3.2, 3.3): top level values whose body is a closed residual become static C data.
--
-- A value is static when its body (seen through the counts that the Rc pass put in: MDup, MDrop, MOwn) is built only of literals,
-- constructors, tuples, records, list literals and cells, lets, the closures of function clones (a let binds each variable the clone
-- captures) and other static values. Its global is then initialised in C (`static T gN = ...;`, after the tentative definition of the
-- prototypes) instead of by a line of `fmn_init`, and is not dropped at the end of a test build: it holds no count.
--
-- Objects: the header { FMN_IMMORTAL, tag, nptr, 0 }, so a count never reaches zero (ST: counted from FMN_IMMORTAL like the other
-- statics; MT: FMN_IMMORTAL is shared and sticky, a count that never changes, and the final sweep leaves it alone), and a static object
-- is never unique (an update copies it, a reuse never takes its cell). Then the reference leaves and the scalar leaves in the order
-- of Firmiana.Mono.Layout: a constructor and a list cell as the generator lays them out (fmn_o_*), a struct held as a reference in a box
-- (FMN_TAG_BOX), a closure as { header, code, captured leaves } (the layout of the closure's fmn_k_* type, under a name of its own,
-- fmn_cs_*). Strings are the static literals (staticLiteral), nullary constructors fmn_nul<tag>, a closure without captures its
-- static cloN. A vector (H22-3: `Vector.fromList` of a static list) is a fmn_vector with its elements in place
-- (Firmiana.Mono.CGen.StaticVector). Objects are emitted children first, and objects of equal content are shared (one C object), except an object that
-- holds a Float, directly or below it (rev 775). A NaN or an infinite Float is never static. FMN_DROP_ALL's layout check reads only
-- registered (heap) objects and recognises a static child by its count (FMN_IS_STATIC in MT), so it needs nothing.
--
-- Verify mode (Firmiana.Mono.Cte, FIRMIANA_CTE_VERIFY=1): for each static value whose original initialiser was kept (the clone
-- `NAME@cte-verify` of the same key), `fmn_init` compares the value the initialiser computed with the static data after the last
-- value is made, and aborts naming the value when they differ: a checker per static object (tag, nptr, every leaf; a Float by its
-- bits, a string by its bytes, a closure by its code, which is the identity of its clone, and its captured leaves).
-- FIRMIANA_NO_CTE=1 turns this off with the pass.


import Control.Monad (forM, forM_, when)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Class
import Firmiana.Mono.Cte (isVerifyCopy, verifySuffix)
import Firmiana.Mono.Ir
import Firmiana.Mono.Layout (classType, classTag, nptrOf, headRefsOf, objType, objectDefWith)
import qualified Firmiana.Mono.Spill as Spill

import Firmiana.Mono.CGen.Base (CG, Info(..), emit, isFunction, needObj)
import Firmiana.Mono.CGen.CText (constText, globalName, staticLiteral)
import Firmiana.Mono.CGen.Closures (closureClonesOf)
import Firmiana.Mono.CGen.StaticVector (vectorCheck, vectorDef)
import Firmiana.Mono.CGen.Values (nullary)
import Firmiana.Mono.CGen.VectorHelpers (vecDesc, vecElem, vecStore)
import qualified Firmiana.Mono.VecStore as VecStore
import Firmiana.Mono.VecStore (Store)


staticOn :: () -> Bool
staticOn () =
  production () && staticOnEnv


{-# NOINLINE staticOnEnv #-}
staticOnEnv :: Bool
staticOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_CTE"))



-- STATIC VALUES (recognition)


-- | a value as static data, at a class
data SV
  = SLit Class String               -- a scalar constant (C text)
  | SStr String                     -- a string literal
  | SNul Int                        -- a nullary constructor object
  | SClo CloneId                    -- the static closure of a function clone without captures
  | SObj Obj                        -- an object of this section
  | SShared CloneId SV              -- the object of an earlier static value, by reference: what it is made of is not walked again
  | SStruct [(Class, SV)]           -- a struct: its fields at their classes


data Obj = Obj ObjKind String [(Class, SV)]       -- the kind, the tag (C text), the fields at their classes


data ObjKind
  = OData [Class]                   -- a constructor, a list cell or a box: the object type of the field classes
  | OClosure CloneId [Class]        -- a closure of the clone: its captured variables' classes
  | OVector Class Store             -- a vector: its element's class and storage; the fields are the elements


-- | the static values of the program (in the order of the clones): their data, at the value's class
staticIds :: Info -> CloneId -> [MDef] -> Map.Map CloneId SV
staticIds info root clones
  | not (staticOn ()) = Map.empty
  | otherwise = List.foldl' visit Map.empty clones
  where
    visit acc d
      | mdClone d == root || isFunction d || isVerifyCopy d = acc
      | Just _ <- constText info d = acc
      | Just b <- mdBody d, Just (k, sv) <- valueOf info acc Map.empty b, Just sv' <- at (mdResult d) k sv, within cellCap sv' =
          Map.insert (mdClone d) sv' acc
      | otherwise = acc


-- | H22-3: the most parts of one static value written out as a tree. A value of nested `let`s that share their parts is exponentially
-- larger than its code; above the cap it is built at run time. (Above what Firmiana.Mono.Cte writes: FIRMIANA_CTE_BYTES.)
cellCap :: Int
cellCap = 200000


-- | the value written out has at most n parts (an earlier value's object, taken by reference, is one); the walk stops after n
within :: Int -> SV -> Bool
within n top = go n [top]
  where
    go left todo =
      case todo of
        [] -> True
        sv : rest
          | left <= 0 -> False
          | otherwise -> go (left - 1) (partsOf sv ++ rest)
    partsOf sv =
      case sv of
        SObj (Obj _ _ fs) -> map snd fs
        SStruct fs -> map snd fs
        _ -> []


-- | another static value as a part of this one: an object by reference, the rest (scalars, structs) as it is
byReference :: CloneId -> SV -> SV
byReference c sv =
  case sv of
    SObj _ -> SShared c sv
    _ -> sv


-- | the function clones that are used as closures, where a static value counts only the closures that its static data names
staticClosureClones :: Info -> Map.Map CloneId SV -> [MDef] -> [MDef]
staticClosureClones info statics = closureClonesOf info (\d -> svClosures <$> Map.lookup (mdClone d) statics)
  where
    svClosures sv =
      case sv of
        SClo c -> [c]
        SObj (Obj kind _ fs) -> [ c | OClosure c _ <- [kind] ] ++ concatMap (svClosures . snd) fs
        SStruct fs -> concatMap (svClosures . snd) fs
        _ -> []


-- | a static value at another class: a struct where a reference is held is boxed
at :: Class -> Class -> SV -> Maybe SV
at want own sv
  | want == own = Just sv
  | CRef <- want, CStruct fs <- own, SStruct fields <- sv = Just (SObj (Obj (OData [CStruct fs]) "FMN_TAG_BOX" [(CStruct fs, SStruct fields)]))
  | otherwise = Nothing


type SEnv = Map.Map String (Class, SV)


valueOf :: Info -> Map.Map CloneId SV -> SEnv -> MExpr -> Maybe (Class, SV)
valueOf info statics env e =
  let cls = mRep e
      sub = valueOf info statics env
      field c x = do { (k, sv) <- sub x; at c k sv }
  in
  case mNode e of
    MDup _ b -> sub b
    MDrop _ b -> sub b
    MOwn b -> sub b
    MLit l -> (\sv -> (cls, sv)) <$> literal cls l
    MCtor _ tag (Key [])
      | cls == CEnum -> Just (cls, SLit CEnum (show tag))
      | cls == CRef -> Just (cls, SNul tag)
    MCall (MExpr _ (MCtor _ tag (Key parts))) args | cls == CRef, Just cs <- mapM byClass parts, length cs == length args ->
      do  fs <- mapM (\(c, a) -> (\sv -> (c, sv)) <$> field c a) (zip cs args)
          Just (cls, SObj (Obj (OData cs) (show tag ++ "u") fs))
    MCall (MExpr _ (MKernel "elm/core:List.cons" (Key [ByClass c]))) [h, t] | cls == CRef ->
      do  hv <- field c h
          tv <- field CRef t
          Just (cls, SObj (Obj (OData [c, CRef]) "1u" [(c, hv), (CRef, tv)]))
    MCall (MExpr _ (MKernel "elm/core:Vector.fromList" key)) [xs] | cls == CRef ->
      do  (k, sv) <- sub xs
          let c = vecElem info key
          elements <- if k == CRef then listElements c sv else Nothing
          Just (cls, SObj (Obj (OVector c (vecStore info key)) "FMN_TAG_VECTOR" [ (c, x) | x <- elements ]))
    MList xs | cls == CRef ->
      do  vs <- mapM (\x -> (\sv -> (boxed (mRep x), sv)) <$> field (boxed (mRep x)) x) xs
          Just (cls, foldr (\(c, sv) acc -> SObj (Obj (OData [c, CRef]) "1u" [(c, sv), (CRef, acc)])) (SNul 0) vs)
    MTuple xs | CStruct fcs <- cls, length fcs == length xs ->
      do  fs <- mapM (\(c, x) -> (\sv -> (c, sv)) <$> field c x) (zip fcs xs)
          Just (cls, SStruct fs)
    MRecord kvs | CStruct fcs <- cls, length fcs == length kvs ->
      do  fs <- mapM (\(c, (_, x)) -> (\sv -> (c, sv)) <$> field c x) (zip fcs kvs)
          Just (cls, SStruct fs)
    MLetVal n v b ->
      do  kv <- sub v
          (k, sv) <- valueOf info statics (Map.insert n kv env) b
          if k == cls then Just (k, sv) else Nothing
    MLocal n ->
      do  (k, sv) <- Map.lookup n env
          sv' <- at cls k sv
          Just (cls, sv')
    MGlobal c ->
      do  d <- Map.lookup c (iClones info)
          if isFunction d
            then
              case Map.findWithDefault [] c (iCaptured info) of
                [] | cls == CRef -> Just (cls, SClo c)
                caps | cls == CRef ->
                  do  fs <- mapM (\(n, k) -> do { (k', sv) <- Map.lookup n env; if k' == k then Just (k, sv) else Nothing }) caps
                      Just (cls, SObj (Obj (OClosure c (map fst fs)) "FMN_TAG_CLOSURE" fs))
                _ -> Nothing
            else
              case (Map.lookup c statics, constText info d) of
                (Just sv, _) -> (\sv' -> (cls, sv')) <$> at cls (mdResult d) (byReference c sv)
                (Nothing, Just txt) | cls == mdResult d -> Just (cls, SLit cls txt)
                _ -> Nothing
    _ -> Nothing
  where
    byClass p = case p of { ByClass c -> Just c; _ -> Nothing }


boxed :: Class -> Class
boxed c = case c of { CStruct _ -> CRef; _ -> c }


-- | the elements of a static list, at the element class of a vector (the list holds a struct in a box); only of a value that is a
-- List, so a data object with the tag 1 is a cons cell
listElements :: Class -> SV -> Maybe [SV]
listElements c sv =
  case sv of
    SShared _ inner -> listElements c inner
    SNul 0 -> Just []
    SObj (Obj (OData [h, CRef]) "1u" [(_, x), (_, rest)]) | h == boxed c ->
      do  element <- case (c, x) of
                       (CStruct _, SObj (Obj (OData [_]) "FMN_TAG_BOX" [(_, inner)])) -> Just inner
                       (CStruct _, _) -> Nothing
                       _ -> Just x
          (element :) <$> listElements c rest
    _ -> Nothing


-- | the C text of a scalar literal, or the string; Nothing for a NaN or an infinite Float (no C text) and for other mixes
literal :: Class -> MLit -> Maybe SV
literal cls l =
  case (l, cls) of
    (LInt n, CI64) -> Just (SLit CI64 (int64Text n))
    (LInt n, CEnum) -> Just (SLit CEnum (show n))
    (LInt n, CF64) -> Just (SLit CF64 (show (fromIntegral n :: Double)))
    (LFloat x, CF64) | not (isNaN x || isInfinite x) -> Just (SLit CF64 (show x))
    (LChar c, CU32) -> Just (SLit CU32 ("UINT32_C(" ++ show c ++ ")"))
    (LUnit, CUnit) -> Just (SLit CUnit "0")
    (LString s, CRef) -> Just (SStr s)
    _ -> Nothing


int64Text :: Integer -> String
int64Text n0 =
  let m = n0 `mod` 18446744073709551616
      n = if m >= 9223372036854775808 then m - 18446744073709551616 else m
  in if n == -9223372036854775808 then "(-INT64_C(9223372036854775807) - 1)" else "INT64_C(" ++ show n ++ ")"



-- EMISSION


-- | what was emitted for an object: its name, C type, tag, nptr and the checks of its leaves (member, check)
data Emitted = Emitted String String Kind Int [(String, Check)]


-- | the kind of an object for its checker: the tag of a data object, or the code of a closure and the codes of the other clones of
-- its definition (a copy that Known made of the clone, which holds the captured values in its code: compared by definition only)
data Kind = KData String | KClo String [String] | KVec String Int (Maybe [Check])     -- element type, length, element checks


-- | how a leaf of the static data is compared with a value computed at run time
data Check
  = CkEq Class String                -- a scalar: equal (a Float: the same bits)
  | CkStr String                     -- a string: the same bytes as this literal (C text of the literal object)
  | CkNul Int                        -- a nullary constructor object of this tag
  | CkClo [String]                   -- a closure without captures of this code, or of another clone of its definition (Known's copies)
  | CkObj String                     -- one of this section's objects (its name)
  | CkStruct [Check]                 -- a struct: its fields


data Em =
  Em
    { emShared :: Map.Map String String     -- the objects emitted, by content (objects without a Float)
    , emNext :: Int
    , emObjs :: [Emitted]                   -- reversed
    , emDone :: Map.Map CloneId (String, Check, Bool)     -- each static value emitted: its initialiser, check, and whether it holds a Float
    , emTypes :: Set.Set String             -- the closure types defined
    , emCodes :: [MDef]                     -- the function clones that are closures (they have a code descriptor)
    }


-- | the static objects and the static globals' definitions (after the closures' code descriptors); with the checkers when some
-- original initialiser was kept. Returns the checks of each static value.
staticSection :: Info -> [MDef] -> Map.Map CloneId SV -> CG (Map.Map CloneId Check)
staticSection info clones statics =
  if Map.null statics && not (any isVerifyCopy clones) then return Map.empty else
  do  emit ("/* H22-2: " ++ show (Map.size statics) ++ " static values (Firmiana.Mono.CGen.StaticData) */")
      (em, checks) <- go (Em Map.empty 0 [] Map.empty Set.empty (staticClosureClones info statics clones)) [ d | d <- clones, Map.member (mdClone d) statics ] []
      emit ("/* H22-2: " ++ show (emNext em) ++ " static objects */")
      when (any isVerifyCopy clones) (checkers (reverse (emObjs em)))
      emit ""
      return (Map.fromList checks)
  where
    go em ds acc =
      case ds of
        [] -> return (em, acc)
        d : rest ->
          case Map.lookup (mdClone d) statics of
            Nothing -> go em rest acc
            Just sv ->
              do  (em', txt, ck, floaty) <- initOf info em (mdResult d) sv
                  emit ("static FMN_UNUSED " ++ classType (mdResult d) ++ " " ++ globalName d ++ " = " ++ txt ++ ";")
                  go em' { emDone = Map.insert (mdClone d) (txt, ck, floaty) (emDone em') } rest ((mdClone d, ck) : acc)


-- | the C initialiser of a static value at a class, its check, and whether it holds a Float
initOf :: Info -> Em -> Class -> SV -> CG (Em, String, Check, Bool)
initOf info em _ sv =
  case sv of
    SLit c txt -> return (em, txt, CkEq c txt, c == CF64)
    SStr s -> do { t <- staticLiteral s; return (em, t, CkStr t, False) }
    SNul tag -> do { t <- nullary tag; return (em, t, CkNul tag, False) }
    SClo c -> return (em, "(&clo" ++ cid c ++ ".h)", CkClo (("&code" ++ cid c) : sameDef info em c), False)
    SStruct fs ->
      do  (em', parts) <- foldFields em fs
          let txt = if null parts then "{ 0 }" else "{ " ++ List.intercalate ", " [ t | (t, _, _) <- parts ] ++ " }"
          return (em', txt, CkStruct [ k | (_, k, _) <- parts ], any (\(_, _, f) -> f) parts)
    SObj o -> object info em o
    SShared c inner ->
      case Map.lookup c (emDone em) of
        Just (txt, ck, floaty) -> return (em, txt, ck, floaty)
        Nothing -> initOf info em CRef inner
  where
    foldFields e fs =
      case fs of
        [] -> return (e, [])
        (c, x) : rest ->
          do  (e1, t, k, f) <- initOf info e c x
              (e2, more) <- foldFields e1 rest
              return (e2, (t, k, f) : more)


cid :: CloneId -> String
cid (CloneId n) = show n


-- | the leaves of a field (a struct field is flattened into the object), with their classes
leaves :: Info -> Em -> (Class, SV) -> CG (Em, [(Class, String, Check, Bool)])
leaves info em (c, sv) =
  case (c, sv) of
    (CStruct _, SStruct fs) ->
      do  (em', parts) <- leavesAll info em fs
          return (em', parts)
    _ ->
      do  (em', t, k, f) <- initOf info em c sv
          return (em', [(c, t, k, f)])


leavesAll :: Info -> Em -> [(Class, SV)] -> CG (Em, [(Class, String, Check, Bool)])
leavesAll info em fs =
  case fs of
    [] -> return (em, [])
    x : rest ->
      do  (e1, ls) <- leaves info em x
          (e2, more) <- leavesAll info e1 rest
          return (e2, ls ++ more)


-- | an object: its children first, then the definition (or the equal object emitted before)
object :: Info -> Em -> Obj -> CG (Em, String, Check, Bool)
object info em (Obj (OVector c st) _ fs) = vector info em c st fs
object info em (Obj kind tag fs) =
  do  (em1, ls) <- leavesAll info em fs
      let refs = [ l | l@(CRef, _, _, _) <- ls ]
          scalars = [ l | l@(k, _, _, _) <- ls, k /= CRef ]
          floaty = any (\(_, _, _, f) -> f) ls
          fcs = map fst fs
          nptr = headRefsOf fcs
          total = nptrOf fcs
          (ty, extra, codeTxt) = shapeOf kind
          inits = codeTxt ++ refInits (Spill.members total) [ t | (_, t, _, _) <- refs ] ++ [ t | (_, t, _, _) <- scalars ]
          body = "{ { FMN_IMMORTAL, " ++ tag ++ ", " ++ show nptr ++ ", 0 }" ++ concatMap (", " ++) inits ++ " }"
          key = ty ++ " " ++ body
          members = [ (path, k) | (path, (_, _, k, _)) <- zip (Spill.paths total) refs ] ++ [ ("s" ++ show i, k) | (i, (_, _, k, _)) <- zip [0 :: Int ..] scalars ]
      case (floaty, Map.lookup key (emShared em1)) of
        (False, Just name) -> return (em1, "(&" ++ name ++ ".h)", CkObj name, False)
        _ ->
          do  declareType (emTypes em1) ty extra kind
              let name = "cte_o" ++ show (emNext em1)
                  tagCheck = case kind of { OClosure c _ -> KClo ("&code" ++ cid c) (sameDef info em1 c); _ -> KData tag }
              emit ("static " ++ ty ++ " " ++ name ++ " = " ++ body ++ ";")
              let em2 = em1 { emNext = emNext em1 + 1
                            , emShared = if floaty then emShared em1 else Map.insert key name (emShared em1)
                            , emObjs = Emitted name ty tagCheck nptr members : emObjs em1
                            , emTypes = Set.insert ty (emTypes em1) }
              return (em2, "(&" ++ name ++ ".h)", CkObj name, floaty)


-- | the initialisers of the reference members; a spill cell of a wide object (Firmiana.Mono.Spill) is a compound literal, which has
-- static storage outside a function
refInits :: [Spill.Ref] -> [String] -> [String]
refInits members ts =
  case members of
    [] -> []
    Spill.Direct _ : rest -> take 1 ts ++ refInits rest (drop 1 ts)
    Spill.Spill _ size : rest ->
      let cell = "(void *)&(struct { fmn_hdr h; fmn_ref r[" ++ show size ++ "]; }){ { FMN_IMMORTAL, FMN_TAG_BOX, " ++ show size ++ ", 0 }, { "
                 ++ List.intercalate ", " (take size ts) ++ " } }"
      in cell : refInits rest (drop size ts)


-- | an object's C type, the members before its fields, and their initialisers. Total in the kind (the translator takes no case
-- that relies on what the equations of `object` have matched): a vector does not come here
shapeOf :: ObjKind -> (String, String, [String])
shapeOf kind =
  case kind of
    OData cs -> (objType cs, "", [])
    OClosure c cs -> ("fmn_cs_" ++ concatMap classTag cs, "const fmn_code *code; ", ["&code" ++ cid c])
    OVector _ _ -> ("fmn_vector", "", [])


-- | the C type of an object, before its first static object
declareType :: Set.Set String -> String -> String -> ObjKind -> CG ()
declareType defined ty extra kind =
  case kind of
    OData cs -> needObj cs
    OClosure _ cs -> when (not (Set.member ty defined)) (emit (objectDefWith extra ty cs))
    OVector _ _ -> return ()


-- | a vector: the elements' initialisers at their stored type, then the definition (or the equal one emitted before)
vector :: Info -> Em -> Class -> Store -> [(Class, SV)] -> CG (Em, String, Check, Bool)
vector info em c st fs =
  do  desc <- vecDesc info c
      (em1, parts) <- elements em fs
      let ty = VecStore.storeType st c
          texts = [ VecStore.toStore st t | (t, _, _) <- parts ]
          floaty = any (\(_, _, f) -> f) parts
          key = vectorDef "" ty desc texts
          checks =
            case c of
              CRef -> Just [ k | (_, k, _) <- parts ]
              CStruct _ -> Just [ k | (_, k, _) <- parts ]
              _ -> Nothing
      case (floaty, Map.lookup key (emShared em1)) of
        (False, Just name) -> return (em1, "(&" ++ name ++ ".h)", CkObj name, False)
        _ ->
          do  let name = "cte_o" ++ show (emNext em1)
              emit (vectorDef name ty desc texts)
              let em2 = em1 { emNext = emNext em1 + 1
                            , emShared = if floaty then emShared em1 else Map.insert key name (emShared em1)
                            , emObjs = Emitted name "fmn_vector" (KVec ty (length fs) checks) 0 [] : emObjs em1 }
              return (em2, "(&" ++ name ++ ".h)", CkObj name, floaty)
  where
    elements e xs =
      case xs of
        [] -> return (e, [])
        (k, x) : rest ->
          do  (e1, t, ck, f) <- initOf info e k x
              (e2, more) <- elements e1 rest
              return (e2, (t, ck, f) : more)



-- VERIFY MODE


-- | the helpers and one checker per static object: 1 when the value at `a` (computed by an initialiser) has the content that the
-- static object holds in memory (so a fault of the emitted data is found too, not only one of the evaluator): each scalar leaf equal
-- to the object's (a Float by its bits), a string of the same bytes, the same nullary object, the same closure, and each reference
-- leaf of the object the one that was emitted for it, with a value that passes that object's checker
checkers :: [Emitted] -> CG ()
checkers objs =
  do  emit "static FMN_UNUSED int fmn_cte_feq(double a, double b) { return memcmp(&a, &b, sizeof a) == 0; }"
      emit "static FMN_UNUSED int fmn_cte_str(fmn_ref a, fmn_ref b) { return a->tag == FMN_TAG_STRING && FMN_STR(a)->len == FMN_STR(b)->len && memcmp(FMN_STR(a)->data, FMN_STR(b)->data, (size_t)FMN_STR(b)->len) == 0; }"
      emit "static FMN_UNUSED void fmn_cte_fail(const char *name) { fprintf(stderr, \"FIRMIANA_CTE_VERIFY: the static data of %s differs from what its initialiser computes\\n\", name); abort(); }"
      forM_ objs (\(Emitted name _ _ _ _) -> emit ("static FMN_UNUSED int " ++ checkerName name ++ "(fmn_ref a);"))
      forM_ objs $ \(Emitted name ty tag nptr members) ->
        do  let conds = [ checkText k ("p->" ++ m) ("q->" ++ m) | (m, k) <- members ]
                start =
                  do  emit ("  const " ++ ty ++ " *p = (const " ++ ty ++ " *)a, *q = &" ++ name ++ ";")
                      emit "  if (a == &q->h) return 1;"
                end =
                  do  emit ("  if (q->h.nptr != " ++ show nptr ++ ") return 0;")      -- (the count of a static object moves in ST: not compared)
                      emit ("  return " ++ (if null conds then "1" else List.intercalate "\n    && " conds) ++ ";")
            emit ("static int " ++ checkerName name ++ "(fmn_ref a) {")
            case tag of
              KVec elemTy n checks -> mapM_ emit (vectorCheck name elemTy n (fmap (map checkText) checks))
              KData _ ->
                do  start
                    emit "  if (!(a->tag == q->h.tag && a->nptr == q->h.nptr)) return 0;"
                    end
              KClo _ others ->
                do  start
                    emit "  if (a->tag != FMN_TAG_CLOSURE) return 0;"
                    emit ("  if (p->code != q->code) return " ++ anyCode "a" others ++ ";      /* a copy of the same definition (Known) */")
                    emit "  if (a->nptr != q->h.nptr) return 0;"
                    end
            emit "}"


-- | the closure `x` has one of these codes
anyCode :: String -> [String] -> String
anyCode x codes =
  if null codes then "0" else "(" ++ List.intercalate " || " [ "((const fmn_clo *)" ++ x ++ ")->code == " ++ c | c <- codes ] ++ ")"


-- | the code descriptors of the other clones of a function clone's definition that are closures in this program
sameDef :: Info -> Em -> CloneId -> [String]
sameDef info em c =
  case Map.lookup c (iClones info) of
    Nothing -> []
    Just d -> [ "&code" ++ cid (mdClone o) | o <- emCodes em, mdName o == mdName d, mdClone o /= c ]


checkerName :: String -> String
checkerName name = "fmn_cte_ck_" ++ name


-- | the C condition that the value `x` (computed at run time) is the static value `y` (the static data in memory, or a constant):
-- both are expressions without effects
checkText :: Check -> String -> String -> String
checkText k x y =
  case k of
    CkEq CF64 _ -> "fmn_cte_feq(" ++ x ++ ", " ++ y ++ ")"
    CkEq CUnit _ -> "1"
    CkEq _ _ -> "(" ++ x ++ ") == (" ++ y ++ ")"
    CkStr t -> "(" ++ y ++ ") == " ++ t ++ " && fmn_cte_str(" ++ x ++ ", " ++ y ++ ")"
    CkNul tag -> "(" ++ y ++ ")->tag == " ++ show tag ++ "u && (" ++ x ++ ") == (" ++ y ++ ")"
    CkClo codes ->
      "(" ++ y ++ ")->tag == FMN_TAG_CLOSURE && " ++ anyCode ("(" ++ y ++ ")") (take 1 codes)
      ++ " && ((" ++ x ++ ") == (" ++ y ++ ") || ((" ++ x ++ ")->tag == FMN_TAG_CLOSURE && " ++ anyCode ("(" ++ x ++ ")") codes ++ "))"
    CkObj name -> "(" ++ y ++ ") == &" ++ name ++ ".h && " ++ checkerName name ++ "(" ++ x ++ ")"
    CkStruct ks -> if null ks then "1" else "(" ++ List.intercalate " && " [ checkText kk (x ++ ".f" ++ show i) (y ++ ".f" ++ show i) | (i, kk) <- zip [0 :: Int ..] ks ] ++ ")"


-- | the pairs of a static value and the copy of its original initialiser (same definition and key)
verifyPairs :: [MDef] -> [(MDef, MDef)]
verifyPairs clones =
  let originals = Map.fromListWith (++) [ ((mdName d, mdKey d), [d]) | d <- clones, not (isVerifyCopy d), not (isFunction d) ]
  in [ (o, c) | c <- clones, isVerifyCopy c
              , let base = take (length (mdName c) - length verifySuffix) (mdName c)
              , [o] <- [Map.findWithDefault [] (base, mdKey c) originals] ]


-- | the lines of `fmn_init` that compare each static value with its kept initialiser (after every value is made); a value that is
-- not static data (a constant has no global: it is compared as C text) is compared as the text of its constant
verifyChecks :: Info -> [MDef] -> Map.Map CloneId Check -> CG ()
verifyChecks info clones checks =
  do  rows <- forM (verifyPairs clones) $ \(o, c) ->
        let copyText = maybe (globalName c) id (constText info c)
        in case (Map.lookup (mdClone o) checks, constText info o) of
             (Just k, _) -> return (Just (checkText k copyText (globalName o), o))
             (Nothing, Just txt) -> return (Just (checkText (CkEq (mdResult o) txt) copyText txt, o))
             _ -> return Nothing
      let done = [ r | Just r <- rows ]
      forM_ done (\(cond, o) -> emit ("if (!(" ++ cond ++ ")) fmn_cte_fail(\"" ++ safeName (mdName o) ++ "\");"))
      let missing = length rows - length done
      when (missing > 0) (emit ("/* H22-2: " ++ show missing ++ " kept initialisers of values that are not static data: not compared */"))


safeName :: String -> String
safeName = concatMap (\ch -> if ch == '"' || ch == '\\' then ['\\', ch] else [ch])

