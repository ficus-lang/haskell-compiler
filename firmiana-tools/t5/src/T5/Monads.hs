{-# LANGUAGE LambdaCase #-}
-- | R10, R11, R18, R22: which Firmiana module has the functions of a monad, and types of those functions for the places
-- where they are passed as arguments.
module T5.Monads
  ( Monad'(..), monadOf, elemTy, withElem, methodTy, libMethod, deepExpand, matchTy, tyWord, tyKey, Container(..), containerOf
  , keyTy, keyVars, keysIn, unordered, sizedModule, libUnitMonads
  ) where

import Data.Char (isAlphaNum, toUpper)
import Data.List (isPrefixOf)
import qualified Data.Map.Strict as Map

import T5.Fmn
import T5.Front
import T5.Project
import T5.Types


data Monad'
  = MProj QName                  -- ^ a project type with an instance (R25)
  | MLib String                  -- ^ a library type: the module T5.<name>
  | MVar String                  -- ^ a type variable: the functions are parameters (R18)
  | MNone Kind String String     -- ^ no rule


monadOf :: Project -> Ty -> Monad'
monadOf p t = case expand p t of
  TyApp (TyVar f) _ -> MVar (nrOcc f)
  TyCon c as
    | Just q <- qname c, Just cs <- Map.lookup q (prInstances p), any (`Map.member` cs) ["Functor", "Applicative", "Monad"] -> MProj q
    | otherwise -> case nrOcc c of
        "Maybe" -> MLib "Maybe"
        "Either" -> MLib "Either"
        "List" -> MLib "List"
        "[]" -> MLib "List"
        "State" -> MLib "State"
        "StateT" | _ : inner : _ <- as -> case expand p inner of
          TyCon i _ | nrOcc i == "Identity" -> MLib "State"
                     | nrOcc i == "Either" -> MLib "StateResult"
                     -- the monad of the type checker, the only one of the project under a StateT
                     | qname i == Just ("Type.Store.Persistent", "M") -> MLib "StateM"
                     | otherwise -> MNone Unmapped "R22" ("StateT over " ++ nrOcc i)
          -- `Monad m => StateT s m a`: only Type.Type has such functions, and uses them at that monad
          _ -> MLib "StateM"
        "IO" -> MLib "IO"
        "Identity" -> MLib "Identity"
        "ST" -> MNone Unmapped "R24" "ST"
        "Q" -> MNone Unmapped "R13" "Q (Template Haskell)"
        -- a functor only
        n | n `elem` ["Map", "IntMap"], containers c -> MLib "Map"
          | otherwise -> MNone Unmapped "R10" ("functor or monad " ++ n)
  TyFun _ _ -> MNone Unmapped "R10" "functions as a functor"
  _ -> MNone Unmapped "R10" "unknown monad"


-- | The library monads in which a failed step has a value, and IO, where a step may fail or exit: an argument must not be
-- evaluated before the steps in front of it.
libUnitMonads :: [String]
libUnitMonads = ["Maybe", "Either", "List", "IO"]


-- | `m a` -> `a`
elemTy :: Project -> Ty -> Maybe Ty
elemTy p t = case tyArgs (expand p t) of
  [] -> Nothing
  as -> Just (last as)


-- | `m a` and `b` -> `m b`
withElem :: Project -> Ty -> Ty -> Ty
withElem p t b = case expand p t of
  TyCon c as | not (null as) -> TyCon c (init as ++ [b])
  TyApp f as | not (null as) -> TyApp f (init as ++ [b])
  u -> u


-- | The type of a method at the monad of the first type, for the element types.
methodTy :: Project -> Ty -> String -> [Ty] -> Maybe Ty
methodTy p mt k ts = case (k, ts) of
  ("ok", [a]) -> Just (a --> m a)
  ("map", [a, b]) -> Just ((a --> b) --> (m a --> m b))
  ("andMap", [a, b]) -> Just (m a --> (m (a --> b) --> m b))
  ("chain", [a, b]) -> Just (m a --> ((a --> m b) --> m b))
  -- `*>`
  ("andDo", [a, b]) -> Just (m a --> (m b --> m b))
  ("map2", [a, b, c]) -> Just ((a --> (b --> c)) --> (m a --> (m b --> m c)))
  ("traverse", [a, b]) -> Just ((a --> m b) --> (list a --> m (list b)))
  ("forEachA", _) -> methodTy p mt "forEach" ts
  ("forEach", [a, b]) -> Just ((a --> m b) --> (list a --> m unit))
  ("sequence", [a]) -> Just (list (m a) --> m (list a))
  ("foldM", [a, b]) -> Just ((b --> (a --> m b)) --> (b --> (list a --> m b)))
  ("append", []) -> Just (mt --> (mt --> mt))
  ("empty", []) -> Just mt
  ("concat", []) -> Just (list mt --> mt)
  _ -> Nothing
  where
    (-->) = TyFun
    m = withElem p mt
    list a = TyCon (NameRef (Just "GHC.Types") "List" 0) [a]
    unit = TyCon (NameRef (Just "GHC.Tuple") "Unit" 0) []


-- | A method of a library monad as a function.
libMethod :: String -> String -> Exp
libMethod l k = case (l, k) of
  ("Maybe", "ok") -> basic "Maybe" "Just"
  ("Maybe", "map") -> qual "Maybe" "map"
  ("Either", "ok") -> basic "Result" "Ok"
  ("Either", "map") -> qual "Result" "map"
  ("List", "ok") -> qual "List" "singleton"
  ("List", "map") -> qual "List" "map"
  ("List", "append") -> Op "++"
  (_, "foldM") -> here "foldl"
  (_, "forEachA") -> here "forEach"
  _ -> here k
  where
    basic m n = Var (Ref m Nothing n)
    qual m n = Var (Ref m (Just m) n)
    here n = Var (Ref ("T5." ++ l) (Just ("T5." ++ l)) n)



-- TYPES


deepExpand :: Project -> Ty -> Ty
deepExpand p = go
  where
    go t = case expand p t of
      TyCon c as -> TyCon (short c) (map go as)
      TyApp f as -> TyApp (go f) (map go as)
      TyFun a b -> TyFun (go a) (go b)
      TyForall _ u -> go u
      TyQual _ u -> go u
      u -> u
    -- one spelling for the list type
    short c = if nrOcc c == "[]" then c { nrOcc = "List" } else c


-- | What the variables of the declared type stand for in an instance of it.
matchTy :: Project -> Ty -> Ty -> Map.Map String Ty
matchTy p = go
  where
    go poly inst = case (poly, inst) of
      (TyForall _ a, _) -> go a inst
      (TyQual _ a, _) -> go a inst
      (_, TyForall _ b) -> go poly b
      (_, TyQual _ b) -> go poly b
      (TyVar v, t) -> Map.singleton (nrOcc v) t
      (TyApp (TyVar f) as, t) -> case expand p t of
        TyCon c xs | n <- length xs - length as, n >= 0 -> Map.insert (nrOcc f) (TyCon c (take n xs)) (Map.unions (zipWith go as (drop n xs)))
        TyApp g xs | n <- length xs - length as, n >= 0 -> Map.insert (nrOcc f) (if n == 0 then g else TyApp g (take n xs)) (Map.unions (zipWith go as (drop n xs)))
        _ -> Map.empty
      (TyFun a b, TyFun c d) -> Map.union (go a c) (go b d)
      (TyCon c as, TyCon d bs)
        | nrOcc c == nrOcc d, length as == length bs -> Map.unions (zipWith go as bs)
        | poly' <- expand p poly, inst' <- expand p inst, (poly', inst') /= (poly, inst) -> go poly' inst'
      (TyFun {}, TyCon {}) | inst' <- expand p inst, inst' /= inst -> go poly inst'
      (TyCon {}, TyFun {}) | poly' <- expand p poly, poly' /= poly -> go poly' inst
      _ -> Map.empty


-- | A type as part of a variable's name: `f (Map k [a])` becomes the variable `fMapKListA`.
tyWord :: (NameRef -> String) -> Ty -> String
tyWord name = word
  where
   word = \case
    TyVar v -> cap (nrOcc v)
    TyCon c as -> con (name c) ++ concatMap word as
    TyApp f as -> word f ++ concatMap word as
    TyFun a b -> "Fn" ++ word a ++ word b
    _ -> "T"
   cap s = case filter isAlphaNum s of { c : cs -> toUpper c : cs; [] -> "T" }
   con n | "Tuple" `isPrefixOf` n || "(" `isPrefixOf` n = "Tuple"
         | n `elem` ["()", "Unit"] = "Unit"
         | otherwise = cap n


-- | Equal for equal types only: `List` of GHC and a `List` of the project differ.
tyKey :: Ty -> String
tyKey = \case
  TyVar v -> nrOcc v
  TyCon c as -> "(" ++ unwords ((maybe "" (++ ".") (nrMod c) ++ nrOcc c) : map tyKey as) ++ ")"
  TyApp f as -> "(" ++ unwords (tyKey f : map tyKey as) ++ ")"
  TyFun a b -> "(" ++ tyKey a ++ " -> " ++ tyKey b ++ ")"
  t -> showTy t


data Container = CList | CString | CMaybe | CMap | CSet | CVector | CPair | CProj QName | COther String
  deriving (Eq)


-- | Is it a name of the package containers? The project has types called Map and List too.
containers :: NameRef -> Bool
containers c = maybe False (\m -> any (`isPrefixOf` m) ["Data.Map", "Data.Set", "Data.IntMap", "Data.IntSet"]) (nrMod c) && nrOcc c `elem` ["Map", "Set", "IntMap", "IntSet"]


-- | The variables that are (part of) a key of a Map or an element of a Set somewhere in a type, also inside the project's
-- types: Firmiana wants them `comparable` where Haskell has no `Ord` (`Map.singleton`, `Map.filter`).
keyVars :: Project -> Ty -> [String]
keyVars p = go []
  where
    go seen t = case expand p t of
      u@(TyCon c as)
        | containerOf p u == CSet -> concatMap vars as
        | containerOf p u == CMap -> vars (keyTy p u) ++ concatMap (go seen) as
        | Just q <- qname c, q `notElem` seen, Just (vs, ts) <- Map.lookup q (prFieldTys p)
        , inside <- concatMap (go (q : seen)) ts -> concat [ if v `elem` inside then vars a else go seen a | (v, a) <- zip vs as ]
        | otherwise -> concatMap (go seen) as
      TyApp f as -> concatMap (go seen) (f : as)
      TyFun a b -> go seen a ++ go seen b
      TyForall _ u -> go seen u
      TyQual _ u -> go seen u
      _ -> []
    vars = \case
      TyVar v -> [nrOcc v]
      TyCon _ as -> concatMap vars as
      TyApp f as -> concatMap vars (f : as)
      _ -> []


-- | A type inside a type that is compared whose order Firmiana does not have, or has otherwise: Bool, Order and () are not
-- comparable by themselves, Ok comes before Err, and records are compared by the names of their fields. (Maybe has
-- Haskell's order; a module without any type with members refuses it.)
unordered :: Project -> Ty -> Maybe String
unordered p = go
  where
    go t = case expand p t of
      TyCon c as
        | Just ti <- (`Map.lookup` prTypes p) =<< qname c -> if tiAlias ti then Just (nrOcc c) else Nothing
        | nrOcc c `elem` ["Bool", "Either", "Unit", "()", "Ordering"] -> Just (nrOcc c)
        | otherwise -> foldr (\a b -> maybe b Just (go a)) Nothing as
      _ -> Nothing


-- | The keys of the Maps and the elements of the Sets that a type mentions.
keysIn :: Project -> Ty -> [Ty]
keysIn p = go
  where
    go t = case expand p t of
      u@(TyCon _ as)
        | containerOf p u == CSet -> as ++ concatMap go as
        | containerOf p u == CMap -> keyTy p u : concatMap go as
        | otherwise -> concatMap go as
      TyApp f as -> concatMap go (f : as)
      TyFun a b -> go a ++ go b
      TyForall _ u -> go u
      TyQual _ u -> go u
      _ -> []


-- | Type of the keys of a Map.
keyTy :: Project -> Ty -> Ty
keyTy p t = case expand p t of
  TyCon _ [k, _] -> k
  _ -> TyCon (NameRef (Just "GHC.Types") "Int" 0) []

-- | What a Foldable or Traversable function goes over.
containerOf :: Project -> Ty -> Container
containerOf p t
  | isStringTy p t = CString
  | isListTy p t = CList
  | otherwise = case expand p t of
      TyCon c _ | nrOcc c == "Maybe" -> CMaybe
                | containers c, Nothing <- (`Map.lookup` prTypes p) =<< qname c -> if nrOcc c `elem` ["Map", "IntMap"] then CMap else CSet
                | nrOcc c == "Vector", nrMod c == Just "Data.Vector" -> CVector
                | nrOcc c `elem` ["Tuple2", "(,)"] -> CPair
                | Just q <- qname c, Just cs <- Map.lookup q (prInstances p), Map.member "Foldable" cs || Map.member "Traversable" cs -> CProj q
                | otherwise -> COther (nrOcc c)
      _ -> COther "a variable container"


-- | The Firmiana module of a sized number type, boxed or not (R14). `Int`, `Int64` and `Int#` are Int.
sizedModule :: Project -> Ty -> Maybe String
sizedModule p t = case expand p t of
  TyCon c [] | fmap (take 3) (nrMod c) == Just "GHC" -> lookup (nrOcc c)
    [ (n ++ h, f) | (n, f) <- [ ("Word", "Word64"), ("Word8", "Word8"), ("Word16", "Word16"), ("Word32", "Word32"), ("Word64", "Word64")
                              , ("Int8", "Int8"), ("Int16", "Int16"), ("Int32", "Int32") ], h <- ["", "#"] ]
  _ -> Nothing
