{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.UnboxClosure
  ( closureSlotsOn
  , Types
  , typesOf
  , TKey
  , Canon(..)
  , canonOf
  , fitsCanon
  , siteCanon
  , ctorArgs
  , unknownArgs
  , valueClones
  , opens
  , openAlts
  )
  where


-- CLO-RET slice 2 (docs/notes/CLO-RET.md): closures that return a custom type as slots (rule 2, Firmiana.Mono.Unbox).
--
-- A worker of rule 2 has the layout of its family, the clones that tail call each other. A call of a function value does not know which
-- clone it reaches, so the clones behind closures take the layout of their TYPE: all its constructors, with the classes of the type's
-- arguments put in (`Canon`). Two sides that name the same `TKey` (the type and the classes of every constructor's fields) mean the same
-- struct and the same use of every slot, whatever the type arguments were.
--
--   * a clone knows its result type from the specializer (`mdResType`);
--   * `case f x of alts` knows it from the constructors of the patterns and their classes (`siteCanon`; not when a constructor that no
--     pattern names has a field of a class the patterns do not tell);
--   * a tail call of a function value in a worker has the type of the worker.
--
-- Such a site becomes a case on `unflat (f x)`, where `unflat` is a clone that takes a cell apart into slots. The program means the same
-- as before; the generator (CGen.ClosureRet) writes that call as a test of the closure's typed entry, which returns the slots without a
-- cell, and `unflat` of the boxed result for a closure without one. A type has the layout only when the program has both a closure that
-- returns it as slots and a call that takes it so; every other family of workers stays as it was.
--
-- Not for the types that contain themselves (their cells are reused by the code that takes them apart), nor for enumerations, erased
-- types and the kernel's own types. FIRMIANA_NO_CLOSLOTS=1 turns the slice off (so does FIRMIANA_NO_CLORET=1: the entries are its).


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import Data.Maybe (isJust)
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Borrow (recursiveTypes)
import Firmiana.Mono.Class
import Firmiana.Mono.Effects (kernelTypeIds)
import qualified Firmiana.Mono.Erase as Erase
import Firmiana.Mono.Ir
import Firmiana.Mono.RowShape (rowSlot)
import qualified Firmiana.Mono.Sized as Sized
import Firmiana.Mono.Spec.Types (boxed, classOfName)
import Firmiana.Mono.UnboxLayout


{-# NOINLINE closureSlotsOn #-}
closureSlotsOn :: Bool
closureSlotsOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_CLOSLOTS")) && closureEntriesOn


{-# NOINLINE closureEntriesOn #-}
closureEntriesOn :: Bool
closureEntriesOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_CLORET"))


-- TYPES


data Types =
  Types
    { tyReps :: Erase.Reps
    , tyUnions :: Map.Map String UnionShape
    , tyRecursive :: Set.Set String
    , tyByCtor :: Map.Map String [String]        -- the types with a constructor of this name
    }


typesOf :: MProgram -> Types
typesOf program =
  Types
    { tyReps = Erase.repsOf (Map.union (Sized.sizedEnums unions) (Map.map usEnum unions)) unions
    , tyUnions = unions
    , tyRecursive = recursiveTypes unions
    , tyByCtor = Map.fromListWith (++) [ (n, [t]) | (t, u) <- Map.toList unions, (n, _, _) <- usCtors u ]
    }
  where unions = mpUnions program


-- | what a layout stands for: the type, and the field classes of its constructors, by tag
type TKey = (String, [(Int, [Class])])


data Canon = Canon { cnKey :: TKey, cnLayout :: Layout }


-- the class of a type argument, and whether it is known: a struct inside a tuple or a record is boxed, so a pattern there gives a
-- reference class for a struct too
type Args = Map.Map Int (Class, Bool)


-- | the layout of a type with arguments of these classes; Nothing: the type has none
canonOf :: Types -> (String, [Class]) -> Maybe Canon
canonOf ty (tid, args) = canonWith ty tid (Map.fromList (zip [0 :: Int ..] (map (\c -> (c, True)) args)))


canonWith :: Types -> String -> Args -> Maybe Canon
canonWith ty tid args =
  case Map.lookup tid (tyUnions ty) of
    Just u | plainUnion ty tid u ->
      do  ctors <- mapM (\(n, t, fs) -> (,,) n t <$> mapM (fieldClass ty args) fs) (List.sortOn (\(_, t, _) -> t) (usCtors u))
          lay <- either (const Nothing) Just (mkLayout [ (n, t, Nothing, cs) | (n, t, cs) <- ctors ])
          return (Canon (tid, [ (t, cs) | (_, t, cs) <- ctors ]) lay)
    _ -> Nothing


-- a type whose values are cells that the program itself builds and matches, and that does not contain itself
plainUnion :: Types -> String -> UnionShape -> Bool
plainUnion ty tid u =
  not (usEnum u) && not (isJust (usErased u)) && tid `notElem` kernelTypeIds && not (Set.member tid (tyRecursive ty))
    && classOfName (tyReps ty) tid [] == CRef
    && any (\(_, _, fs) -> not (null fs)) (usCtors u)
    && not (any (\(_, _, fs) -> any hasRow fs) (usCtors u))


-- an extensible record: its layout is that of the row, which the shape does not know
hasRow :: MType -> Bool
hasRow t =
  case t of
    TyCon _ xs -> any hasRow xs
    TyFun a b -> hasRow a || hasRow b
    TyRecord fs -> any (\(n, x) -> n == rowSlot || hasRow x) fs
    TyTuple xs -> any hasRow xs
    TyUnit -> False


paramIndex :: MType -> Maybe Int
paramIndex t =
  case t of
    TyCon ('#' : ds) [] | [(i, "")] <- reads ds -> Just i
    _ -> Nothing


-- the class of a field, with the classes of the type's arguments put in; Nothing: it depends on an argument that is not known
fieldClass :: Types -> Args -> MType -> Maybe Class
fieldClass ty args t =
  case t of
    _ | Just i <- paramIndex t -> case Map.lookup i args of { Just (c, True) -> Just c; _ -> Nothing }
    TyCon n xs
      | Erase.isErased (tyUnions ty) n -> classOfName (tyReps ty) n <$> mapM (fieldClass ty args) xs
      | otherwise -> Just (classOfName (tyReps ty) n (map (const CRef) xs))
    TyFun _ _ -> Just CRef
    TyRecord fs -> CStruct <$> mapM (inner . snd) fs
    TyTuple xs -> CStruct <$> mapM inner xs
    TyUnit -> Just CUnit
  where
    inner x
      | Just i <- paramIndex x = fmap (boxed . fst) (Map.lookup i args)
      | otherwise = boxed <$> fieldClass ty args x


-- | a constructor leaf (name, tag, classes of the arguments) that the layout holds as it is
fitsCanon :: Canon -> String -> Int -> [Class] -> Bool
fitsCanon cn n t cs =
  case Map.lookup t (lCtors (cnLayout cn)) of
    Just ct -> cName ct == n && cFields ct == cs
    Nothing -> False


-- | the layout of the type that the alternatives of a case match, when they tell the class of every field of every constructor
siteCanon :: Types -> [(MPat, MExpr)] -> Maybe Canon
siteCanon ty alts =
  do  let pats = [ (n, t, map mpRep ps) | (MPat _ (PCtor n t ps), _) <- alts ]
          named tid = [ [ fs | (n', t', fs) <- maybe [] usCtors (Map.lookup tid (tyUnions ty)), n' == n, t' == t, length fs == length cs ] | (n, t, cs) <- pats ]
          tids = case pats of
            (n, _, _) : _ -> [ tid | tid <- Map.findWithDefault [] n (tyByCtor ty), all (not . null) (named tid) ]
            [] -> []
      tid <- case tids of { [x] -> Just x; _ -> Nothing }
      let fields = concat [ zip fs cs | ([fs], (_, _, cs)) <- zip (named tid) pats ]
      args <- bindAll Map.empty fields
      cn <- canonWith ty tid args
      if and [ fitsCanon cn n t cs | (n, t, cs) <- pats ] then Just cn else Nothing
  where
    bindAll m [] = Just m
    bindAll m ((t, c) : rest) = bindOne m (t, c) >>= \m' -> bindAll m' rest
    bindOne m (t, c) =
      case (t, c) of
        _ | Just i <- paramIndex t -> addArg i (c, True) m
        (TyTuple xs, CStruct cs) | length xs == length cs -> bindInner m (zip xs cs)
        (TyRecord fs, CStruct cs) | length fs == length cs -> bindInner m (zip (map snd fs) cs)
        _ -> Just m
    bindInner m [] = Just m
    bindInner m ((t, c) : rest) = maybe (Just m) (\i -> addArg i (c, c /= CRef) m) (paramIndex t) >>= \m' -> bindInner m' rest
    addArg i (c, sure) m =
      case Map.lookup i m of
        Nothing -> Just (Map.insert i (c, sure) m)
        Just (c', sure')
          | sure && sure' -> if c == c' then Just m else Nothing
          | boxed c /= boxed c' -> Nothing
          | sure -> Just (Map.insert i (c, True) m)
          | otherwise -> Just m


-- | the classes of the type's arguments that a constructor (name, tag, classes of its fields) tells, for the arguments that are fields
ctorArgs :: Types -> String -> String -> Int -> [Class] -> [(Int, Class)]
ctorArgs ty tid n t cs =
  concat
    [ [ (i, c) | (f, c) <- zip fs cs, Just i <- [paramIndex f] ]
    | (n', t', fs) <- maybe [] usCtors (Map.lookup tid (tyUnions ty)), n' == n, t' == t, length fs == length cs ]


-- CALLS


-- | the arguments of a call of a function value (not of a known function, a kernel function or a constructor)
unknownArgs :: Map.Map CloneId MDef -> MExpr -> Maybe [MExpr]
unknownArgs defs e =
  case mNode e of
    MCall h args@(_ : _) | mRep e == CRef ->
      case mNode h of
        MKernel _ _ -> Nothing
        MCtor _ _ _ -> Nothing
        MGlobal c | Just d <- Map.lookup c defs, mdKind d == Function -> Nothing
        _ -> Just args
    _ -> Nothing


-- | the clones that an expression uses as values (not as the head of a call)
valueClones :: MExpr -> [CloneId]
valueClones e =
  case mNode e of
    MCall h args | MGlobal _ <- mNode h -> concatMap valueClones args
    MGlobal c -> [c]
    _ -> concatMap valueClones (children e)


-- PATTERNS


-- | alternatives that `openAlts` brings to the form of rule 2 (a constructor with variables, or a last wildcard): the arguments of the
-- constructors are patterns that always match
opens :: [(MPat, MExpr)] -> Bool
opens alts =
  not (null alts) && and [ isCtor p | (p, _) <- take (length alts - 1) alts ] && all (ok . fst) alts
  where
    isCtor p = case mpNode p of { PCtor _ _ _ -> True; _ -> False }
    ok p = case mpNode p of { PCtor _ _ ps -> all always ps; PWild -> True; _ -> False }


always :: MPat -> Bool
always p =
  case mpNode p of
    PWild -> True
    PVar _ -> True
    PTuple ps -> all always ps
    PRecord _ -> True
    PAlias q _ -> always q
    _ -> False


-- | an argument that is a tuple or record pattern becomes a variable that a case in the alternative takes apart, and an argument that is a
-- struct where the layout holds a reference (the field is a type variable of a generic function) becomes the reference, which that case
-- opens: `fresh` names the variables, `fieldsOf` gives the classes in the layout
openAlts :: Monad m => m String -> (Int -> Maybe [Class]) -> [(MPat, MExpr)] -> m [(MPat, MExpr)]
openAlts fresh fieldsOf = mapM alt
  where
    alt (p, b) =
      case mpNode p of
        PCtor n t ps ->
          do  let held = maybe (map mpRep ps) id (fieldsOf t)
              (ps', b') <- fields (zip ps held) b
              return (p { mpNode = PCtor n t ps' }, b')
        _ -> return (p, b)
    fields [] b = return ([], b)
    fields ((q, c) : rest) b =
      do  (q', wrap) <- field q c
          (rest', b') <- fields rest b
          return (q' : rest', wrap b')
    field q c =
      case mpNode q of
        PWild -> return (q, id)
        PVar _ | not (isStruct (mpRep q) && c == CRef) -> return (q, id)
        _ -> do  v <- fresh
                 let vc = if c == CRef then CRef else mpRep q
                 return (MPat vc (PVar v), \b -> MExpr (mRep b) (MCase (local vc v) [(q, b)]))
    isStruct c = case c of { CStruct _ -> True; _ -> False }
