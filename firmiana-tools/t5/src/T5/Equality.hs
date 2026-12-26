{-# LANGUAGE LambdaCase #-}
-- | R17: comparisons. Firmiana compares by structure (`==`, `compare`, and everything built on them, at any depth), Haskell by the
-- instances of Eq and Ord. GHC says for every name which instances it got, and at which types: that is the list of all
-- comparisons, whatever the function is called. A type is compared as in Haskell only if it is known here to be.
module T5.Equality (Use(..), comparisons, differs, inside, refuse) where

import Data.List (isPrefixOf, nub)
import qualified Data.Map.Strict as Map
import Data.Maybe (listToMaybe, mapMaybe)
import qualified Data.Set as Set

import T5.Fmn
import T5.Front
import T5.Project
import T5.Translate (Emitted(..))
import T5.Types


data Use = Use
  { usPos :: Pos
  , usName :: String       -- ^ the function that got the instance
  , usClass :: String      -- ^ Eq or Ord
  , usType :: Ty
  }


-- | Every Eq and Ord that a name of the module gets, and the methods of these classes for which GHC does not say which.
comparisons :: HMod -> [Use]
comparisons m = [ Use p (name p) c t | (p, ts) <- Map.toList (hieGiven hie), (c, t) <- nub (mapMaybe classOf ts) ] ++
  [ Use p (nrOcc n) "Eq" TyOther | (p, is) <- Map.toList (hieIds hie), n : _ <- [[ n | Ident n _ <- is, nrMod n == Just "GHC.Classes", nrOcc n `elem` methods ]]
                                 , Map.member p (hieTys hie), null [ () | Just _ <- map classOf (Map.findWithDefault [] p (hieGiven hie)) ] ]
  where
    hie = hmHie m
    methods = ["==", "/=", "compare", "<", "<=", ">", ">=", "max", "min"]
    name p = maybe "?" (nrOcc . idName) (listToMaybe (Map.findWithDefault [] p (hieIds (hmHie m))))


classOf :: Ty -> Maybe (String, Ty)
classOf = \case
  TyCon c [t] | nrOcc c `elem` ["Eq", "Ord"], nrMod c == Just "GHC.Classes" -> Just (nrOcc c, t)
  _ -> Nothing


-- | Why Firmiana may compare two values of the type in another way than Haskell does. Nothing: it does not. A type variable is
-- decided where the function is called, with another `Use`. What is not known to be the same is a reason too.
differs :: Project -> Use -> Maybe String
differs p u = go Set.empty (usType u)
  where
    ordered = usClass u == "Ord"
    go seen t = case expand p t of
      TyVar _ -> Nothing
      TyForall _ t' -> go seen t'
      TyQual _ t' -> go seen t'
      TyCon c as
        | Just q <- qname c, q `elem` reviewed -> Nothing
        | Just q <- qname c, Just ti <- Map.lookup q (prTypes p) ->
            let self = (q, map showTy as)
            in if self `Set.member` seen then Nothing
               -- a type that contains itself at larger and larger types
               else if Set.size seen > 200 then Just (nrOcc c ++ " at too many types")
               else if ordered && tiAlias ti then Just (nrOcc c ++ ", a record (Firmiana orders the fields by name)")
               else (\w -> nrOcc c ++ ": " ++ w) <$> first (map (go (Set.insert self seen)) (fields p q as))
        | nrOcc c `elem` (if ordered then same else same ++ onlyEqual), maybe False library (nrMod c) -> first (map (go seen) as)
        | otherwise -> Just (nrOcc c)
      TyFun _ _ -> Just "a function"
      t' -> Just ("unknown type " ++ showTy t')
    first ws = listToMaybe (mapMaybe id ws)


library :: String -> Bool
library m = any (`isPrefixOf` m) ["GHC.", "Data.", "Network.HTTP.Types."]


-- | The types of the fields.
fields :: Project -> QName -> [Ty] -> [Ty]
fields p q as = case Map.lookup q (prFieldTys p) of
  Just (vs, ts) -> map (subst (Map.fromList (zip vs as))) ts
  Nothing -> [TyOther]


-- | The compiler's types that compare as in Haskell although their fields do not say so.
reviewed :: [QName]
reviewed =
  -- written by hand (kernel/): bytes in Haskell, a text in Firmiana; `compare` is a member with Haskell's order
  [ ("String", "String"), ("Data.Utf8", "Utf8"), ("Bytes.Cursor", "Cursor")
  -- a Double in a value: Firmiana finds a value equal to itself, Haskell not if it has a NaN. A literal of a program is never NaN.
  , ("Firmiana.Mono.Ir", "MLit")
  ]


-- | Types of libraries whose values Firmiana compares as Haskell does, when it does so for their arguments. Map and Set (Dict in Firmiana) are
-- compared as lists of their entries, whatever the shape of the trees; ByteString has the members `eq` and `compare`.
same :: [String]
same =
  [ "List", "[]", "Maybe", "Unit", "()", "Bool", "Ordering", "Char", "Int", "Integer", "Word"
  , "Word8", "Word16", "Word32", "Word64", "Int8", "Int16", "Int32", "Int64", "Text"
  , "Map", "Set", "IntMap", "IntSet", "ByteString" ] ++ [ "Tuple" ++ show n | n <- [2 .. 7 :: Int] ]


-- | The same for `==` only. Either: Ok comes before Err. GeneralCategory: T5.Char.Category has the categories that the compiler asks for.
-- HeaderName: Kernel.Http has the names in small letters.
onlyEqual :: [String]
onlyEqual = ["Either", "ExitCode", "GeneralCategory", "HeaderName"]


-- | The comparisons of a module that Firmiana may do in another way, each with its reason: UNMAPPED. The instances in a `deriving` are
-- no comparisons (the types that use them are looked at where they are compared). What GHC puts together for a whole function or module has
-- no name; it counts when no name explains it.
refusals :: Project -> HMod -> [Issue]
refusals p m =
  [ Issue Unmapped "R17" (usName u ++ " compares " ++ shown (usType u) ++ ", not as Haskell does: " ++ w) (usPos u)
  | (u, w) <- wrong, not (derived u), named u || cause w `notElem` explained ]
  where
    wrong = [ (u, w) | u <- comparisons m, Just w <- [differs p u] ]
    named u = usName u /= "?"
    derived u = usName u `elem` ["Eq", "Ord"]
    explained = [ cause w | (u, w) <- wrong, named u ]
    -- "Number: Double": the type at the end of the way
    cause w = case break (== ':') w of { (_, _ : ' ' : w') -> cause w'; _ -> w }
    shown t = let s = showTy t in if length s > 60 then take 60 s ++ " .." else s


-- | Put into the declarations where they are, so that they and what needs them do not compile.
refuse :: Project -> HMod -> [Emitted] -> [Emitted]
refuse p m es = map mark es ++ [ Emitted (TopHole i) [i] (isPos i) False | i <- found, not (any (has i) es) ]
  where
    found = refusals p m
    has i e = isFun e && within (isPos i) (emPos e)
    isFun e = case emTop e of { TopFun {} -> True; _ -> False }
    mark e = case ([ i | i <- found, has i e ], emTop e) of
      (is@(i : _), TopFun n t ps b) -> e { emTop = TopFun n t ps (App (Hole i) [b]), emIssues = is ++ emIssues e }
      _ -> e
    within (l, c, _, _) (l1, c1, l2, c2) = (l, c) >= (l1, c1) && (l, c) <= (l2, c2)


-- | The types that a type mentions, through the fields of the compiler's types, whose structure in Firmiana is not what Haskell compares, or
-- that are not known: for the table.
inside :: Project -> Ty -> [String]
inside p = Set.toList . snd . go (Set.empty, Set.empty)
  where
    go (seen, found) t = case expand p t of
      TyCon c as
        | Just q <- qname c, Map.member q (prTypes p), q `notElem` reviewed || q == ("Firmiana.Mono.Ir", "MLit") ->
            if (q, map showTy as) `Set.member` seen || Set.size seen > 2000 then (seen, found)
            else foldl go (Set.insert (q, map showTy as) seen, found) (fields p q as)
        | maybe False (`elem` reviewed) (qname c) -> foldl go (seen, found) as
        | nrOcc c `elem` same, nrOcc c `notElem` ["Map", "Set", "IntMap", "IntSet", "ByteString"] -> foldl go (seen, found) as
        | otherwise -> foldl go (seen, Set.insert (nrOcc c) found) as
      TyFun _ _ -> (seen, Set.insert "->" found)
      TyVar _ -> (seen, found)
      _ -> (seen, Set.insert "?" found)
