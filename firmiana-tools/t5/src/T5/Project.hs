{-# LANGUAGE LambdaCase #-}
-- | Facts about all modules together: which constructors belong to which type, which data types become record
-- aliases (R3), fields, fixities and top level names.
module T5.Project
  ( Project(..), TypeInfo(..), ConInfo(..), PatSyn(..), Methods, QName
  , higherKinded, synArity, memberName, discards, instanceHead, aliasOf
  , buildProject, conArgs, conFieldNames, lookupCon, lookupSyn, hsTy, qname, derivedClasses
  ) where

import Data.Data (Data)
import Data.Foldable (toList)
import Data.Char (isAlphaNum, isDigit, isLower)
import Data.List (nub)
import Data.Graph (SCC(..), stronglyConnComp)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import GHC.Hs hiding (PatSyn)
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (RdrName, rdrNameOcc)
import GHC.Types.SrcLoc

import T5.Late
import T5.Front
import T5.Generic


type QName = (String, String)


data ConInfo = ConInfo
  { ciName :: String
  , ciArity :: Int
  , ciFields :: Maybe [String]
  , ciType :: QName
  }


data TypeInfo = TypeInfo
  { tiCons :: [ConInfo]
  , tiVars :: [String]
  , tiNewtype :: Bool
  , tiAlias :: Bool          -- ^ R3: emitted as a record alias
  , tiRecursive :: Bool      -- ^ a single constructor record that cannot be an alias, because it contains itself
  }


data Project = Project
  { prModules :: Set.Set String
  , prTypes :: Map.Map QName TypeInfo
  , prFieldTys :: Map.Map QName ([String], [Ty])      -- ^ the variables of a data type, and the types of all its fields
  , prShows :: Map.Map QName [(ConInfo, [Ty])]        -- ^ R16: the types without variables that derive Show: constructors, types of their parts
  , prCons :: Map.Map QName ConInfo
  , prFields :: Map.Map QName [QName]      -- ^ field -> the types that declare it
  , prFixity :: Map.Map QName Fixity
  , prSyns :: Map.Map QName ([String], Ty)
  , prTops :: Map.Map String (Set.Set String)
  , prInstances :: Map.Map QName (Map.Map String Methods)
      -- ^ type -> class -> methods: the classes of R25, for instances in the module of their type
  , prMembers :: Map.Map QName (Map.Map String String)      -- ^ type -> method (R10, R11, R25) -> its name in the Firmiana module
  , prPatSyns :: Map.Map QName PatSyn
  , prGenerics :: Map.Map QName [(String, String)]          -- ^ R18: functions over a Functor, Monad or Monoid: class, variable
  , prLate :: Set.Set QName                                  -- ^ R24: top level values that read a cell: functions of ()
  , prSigVars :: Map.Map QName [String]                      -- ^ the type variables of their signatures, in the order of the `forall`
  }


type Methods = [(String, (LocatedN RdrName, MatchGroup GhcPs (LHsExpr GhcPs)))]


-- | A pattern synonym: its variables, its pattern, and how it builds a value (Nothing: as the pattern says).
data PatSyn = PatSyn
  { psMod :: HMod
  , psVars :: [LocatedN RdrName]
  , psPat :: LPat GhcPs
  , psBuild :: Maybe (MatchGroup GhcPs (LHsExpr GhcPs))
  , psComplete :: [String]          -- ^ the COMPLETE pragma it is in
  }


-- | Classes whose functions are passed as arguments (R18).
higherKinded :: [String]
higherKinded = ["Functor", "Applicative", "Monad", "Monoid", "Semigroup"]


qname :: NameRef -> Maybe QName
qname n = fmap (\m -> (m, nrOcc n)) (nrMod n)


lookupCon :: Project -> NameRef -> Maybe ConInfo
lookupCon p n = qname n >>= \q -> Map.lookup q (prCons p)


occ :: LIdP GhcPs -> String
occ = occNameString . rdrNameOcc . unLoc


buildProject :: [HMod] -> Project
buildProject mods = Project
  { prModules = Set.fromList (map hmName mods)
  , prTypes = types
  , prFieldTys = Map.fromList
      [ (q, ([ tv v | L _ v <- hsQTvExplicit vs ], [ hsTy m (unLoc t) | L _ ConDeclH98 { con_args = as } <- toList (dd_cons d), t <- conArgs as ])) | (q, (m, vs, d)) <- raw ]
  , prShows = Map.fromList
      [ (q, zip (concatMap (conInfo q . unLoc) cons) [ map (hsTy m . unLoc) (conArgs as) | L _ ConDeclH98 { con_args = as } <- cons ])
      | (q, (m, vs, d)) <- raw, null (hsQTvExplicit vs), "Show" `elem` [ occ n | HsTyVar _ _ n <- map unLoc (derivedClasses d) ], let cons = toList (dd_cons d) ]
  , prCons = Map.fromList [ ((m, ciName c), c) | ((m, _), t) <- Map.toList types, c <- tiCons t ]
  , prFields = Map.fromListWith (++)
      [ ((m, f), [(m, t)]) | ((m, t), ti) <- Map.toList types, c <- take 1 (tiCons ti) ++ drop 1 (tiCons ti), f <- maybe [] id (ciFields c) ]
  , prFixity = Map.fromList
      [ ((hmName m, occ o), fx)
      | m <- mods
      , FixitySig _ os fx <- foldTree (on (\(s :: FixitySig GhcPs) -> [s])) (map unLoc (hsmodDecls (hmAst m)))
      , o <- os ]
  , prSyns = Map.fromList
      [ ((hmName m, occ n), ([ tv v | L _ v <- hsQTvExplicit vs ], hsTy m (unLoc rhs)))
      | m <- mods, L _ (TyClD _ (SynDecl _ n vs _ rhs)) <- hsmodDecls (hmAst m) ]
  , prTops = Map.fromList [ (hmName m, Set.fromList (concatMap (topNames . unLoc) (hsmodDecls (hmAst m)))) | m <- mods ]
  , prInstances = instances
  , prMembers = Map.mapWithKey members instances
  , prPatSyns = Map.fromList
      [ ((hmName m, occ n), PatSyn m (vars args) rhs build (concat [ ns | ns <- completes m, occ n `elem` ns ]))
      | m <- mods, L _ (ValD _ (PatSynBind _ (PSB { psb_id = n, psb_args = args, psb_def = rhs, psb_dir = dir }))) <- hsmodDecls (hmAst m)
      , let build = case dir of { ExplicitBidirectional mg -> Just mg; _ -> Nothing } ]
  , prGenerics = Map.fromList
      [ ((hmName m, occ n), cs)
      | m <- mods, L _ (SigD _ (TypeSig _ ns t)) <- hsmodDecls (hmAst m)
      , let cs = [ c | c@(k, v) <- contexts (sig_body (unLoc (hswc_body t))), k `elem` higherKinded, v `notElem` stateInner (hsTy m (unLoc (sig_body (unLoc (hswc_body t))))) ], not (null cs), n <- ns ]
  , prLate = lateValues mods
  , prSigVars = Map.fromList
      [ ((hmName m, occ n), case sig_bndrs (unLoc (hswc_body t)) of
          HsOuterExplicit { hso_bndrs = vs } -> [ tv v | L _ v <- vs ]
          _ -> nub (foldTree (on (\case { HsTyVar _ _ v | isTyVarName (occ v) -> [occ v]; _ -> [] } :: HsType GhcPs -> [String])) (sig_body (unLoc (hswc_body t)))))
      | m <- mods, L _ (SigD _ (TypeSig _ ns t)) <- hsmodDecls (hmAst m), n <- ns ]
  }
  where
    -- the variables that are the monad under a StateT: there is one such monad (T5.Monads), so they are no parameters
    stateInner = \case
      TyCon c as -> [ nrOcc v | nrOcc c == "StateT", TyVar v <- take 1 (drop 1 as) ] ++ concatMap stateInner as
      TyFun a b -> stateInner a ++ stateInner b
      TyForall _ a -> stateInner a
      TyQual _ a -> stateInner a
      TyApp _ as -> concatMap stateInner as
      _ -> []
    isTyVarName v = case v of { c : _ -> isLower c || c == '_'; [] -> False }
    vars = \case { PrefixCon _ ns -> ns; InfixCon a b -> [a, b]; RecCon _ -> [] }
    completes m = [ map occ ns | L _ (SigD _ (CompleteMatchSig _ ns _)) <- hsmodDecls (hmAst m) ]

    instances = Map.fromListWith Map.union
      [ ((hmName m, t), Map.singleton c (methods i))
      | m <- mods, L _ (InstD _ (ClsInstD _ i)) <- hsmodDecls (hmAst m), Just (c, t, _) <- [instanceHead i]
      , c `elem` ["Functor", "Applicative", "Monad", "Foldable", "Traversable", "Monoid", "Semigroup"], Map.member (hmName m, t) types ]
    methods i = [ (occ n, (n, mg)) | L _ FunBind { fun_id = n, fun_matches = mg } <- toList (cid_binds i) ]

    -- R25: the methods get the same names in every module; a name that the module uses already, or that two types of
    -- the module need, is followed by the type's name
    members (m, t) classes = Map.fromList [ (k, name k) | k <- ks classes ]
      where
        tops = Set.toList (Map.findWithDefault Set.empty m (Map.fromList [ (hmName x, Set.fromList (concatMap (topNames . unLoc) (hsmodDecls (hmAst x)))) | x <- mods, hmName x == m ]))
        others = concat [ ks cs | ((m', t'), cs) <- Map.toList instances, m' == m, t' /= t ]
        name k = case aliasOf classes k of
          Just a | a `elem` tops -> a
          _ | k' `elem` map (filter isAlphaNum) tops || k `elem` others -> k' ++ t
            | otherwise -> k'
            where k' = if k == "foldM" then "foldl" else k
    ks classes = concat [ maybe [] (const (provides c classes)) (Map.lookup c classes) | c <- ["Functor", "Applicative", "Monad", "Foldable", "Traversable"] ]
    provides c classes = case c of
      "Functor" -> ["map"]
      "Applicative" -> ["ok", "andMap", "map2", "traverse", "sequence", "forEach", "forEachA"]
      "Monad" -> ["chain", "foldM"]
      "Foldable" -> [ n | Just ms <- [Map.lookup c classes], (n, _) <- ms ]
      _ -> ["traverse"]

    raw = [ ((hmName m, occ n), (m, vars, defn)) | m <- mods, L _ (TyClD _ (DataDecl _ n vars _ defn)) <- hsmodDecls (hmAst m) ]
    synonyms = [ ((hmName m, occ n), typeRefs m rhs) | m <- mods, L _ (TyClD _ (SynDecl _ n _ _ rhs)) <- hsmodDecls (hmAst m) ]

    candidates =
      [ (q, typeRefs m (toList (dd_cons d)))
      | (q, (m, _, d)) <- raw, [con] <- [toList (dd_cons d)], ConDeclH98 { con_args = RecCon _ } <- [unLoc con] ]
    cyclic = Set.fromList $ concat
      [ ks | CyclicSCC ks <- stronglyConnComp [ (q, q, rs) | (q, rs) <- candidates ++ synonyms ] ]
    candidateSet = Set.fromList (map fst candidates) `Set.difference` ordered
    -- R17: a record that is compared is a constructor around the record. Firmiana compares records by the names of their
    -- fields, Haskell by their places or by the instance
    ordered = Set.fromList ([ q | (q, (_, _, d)) <- raw, c <- derivedClasses d, HsTyVar _ _ n <- [unLoc c], occ n == "Ord" ]
      ++ [ (hmName m, t) | m <- mods, L _ (InstD _ (ClsInstD _ i)) <- hsmodDecls (hmAst m), Just ("Ord", t, _) <- [instanceHead i] ])

    types = Map.fromList [ (q, info q vars d) | (q, (_, vars, d)) <- raw ]
    info q vars d = TypeInfo
      { tiCons = concatMap (conInfo q . unLoc) (toList (dd_cons d))
      , tiVars = [ tv v | L _ v <- hsQTvExplicit vars ]
      , tiNewtype = case dd_cons d of { NewTypeCon _ -> True; _ -> False }
      , tiAlias = q `Set.member` candidateSet && not (q `Set.member` cyclic)
      , tiRecursive = q `Set.member` candidateSet && q `Set.member` cyclic
      }
    tv = \case
      UserTyVar _ _ n -> occ n
      KindedTyVar _ _ n _ -> occ n

    typeRefs :: Data a => HMod -> a -> [QName]
    typeRefs m x = [ q | HsTyVar _ _ n <- foldTree (on (\(t :: HsType GhcPs) -> [t])) x, Just i <- [identAt (hmHie m) (posOf (locA n)) (occ n)], Just q <- [qname (idName i)] ]


lookupSyn :: Project -> NameRef -> Maybe ([String], Ty)
lookupSyn p n = qname n >>= \q -> Map.lookup q (prSyns p)


-- | `pure = ok`: the method is a function the module has already.
aliasOf :: Map.Map String Methods -> String -> Maybe String
aliasOf classes k = case k of
  "ok" -> Map.lookup "Applicative" classes >>= lookup "pure" >>= renaming . snd
  _ -> Nothing
  where
    renaming mg = case unLoc (mg_alts mg) of
      [L _ (Match { m_pats = [], m_grhss = GRHSs { grhssGRHSs = [L _ (GRHS _ [] (L _ (HsVar _ n)))] } })] -> Just (occ n)
      _ -> Nothing


memberName :: Project -> QName -> String -> Maybe String
memberName p q k = Map.lookup q (prMembers p) >>= Map.lookup k


-- | How the type runs `a *> b`, and so `traverse_`: an instance that has its own `*>` stops at the first failure, as `>>`
-- does; the default is `<*>`, which may collect the failures of both. Nothing: the type is no Monad.
discards :: Project -> QName -> Maybe Bool
discards p q = Map.lookup q (prInstances p) >>= \cs -> () <$ Map.lookup "Monad" cs >> pure (maybe False (any ((== "*>") . fst)) (Map.lookup "Applicative" cs))


-- | The class, the type and the type's arguments of an instance.
instanceHead :: ClsInstDecl GhcPs -> Maybe (String, String, [LHsType GhcPs])
instanceHead i = go (sig_body (unLoc (cid_poly_ty i)))
  where
    go (L _ t) = case t of
      HsQualTy _ _ b -> go b
      HsParTy _ b -> go b
      HsForAllTy _ _ b -> go b
      HsAppTy _ (L _ (HsTyVar _ _ c)) a -> (\(n, as) -> (occ c, n, as)) <$> headOf a []
      _ -> Nothing
    headOf (L _ t) as = case t of
      HsTyVar _ _ n -> Just (occ n, as)
      HsAppTy _ f a -> headOf f (a : as)
      HsParTy _ b -> headOf b as
      _ -> Just ("?", as)


-- | The single variable constraints of a signature: class and variable.
contexts :: LHsType GhcPs -> [(String, String)]
contexts (L _ t) = case t of
  HsForAllTy _ _ b -> contexts b
  HsQualTy _ c b -> concatMap one (unLoc c) ++ contexts b
  _ -> []
  where
    one (L _ c) = case c of
      HsAppTy _ (L _ (HsTyVar _ _ k)) (L _ (HsTyVar _ _ v)) -> [(occ k, occ v)]
      HsParTy _ x -> one x
      _ -> []


-- | How many arguments a type takes that its synonym does not name (`type M = State S` takes one). Nothing: not known.
synArity :: Project -> QName -> Maybe Int
synArity p q = case Map.lookup q (prSyns p) of
  Nothing -> Nothing
  Just (_, rhs) -> missing rhs
  where
    missing = \case
      TyCon c as -> (\n -> max 0 (n - length as)) <$> arity c
      _ -> Just 0
    arity c = case qname c of
      Just k | Just t <- Map.lookup k (prTypes p) -> Just (length (tiVars t))
             | Just (vs, _) <- Map.lookup k (prSyns p) -> (+ length vs) <$> synArity p k
      _ | 'T' : 'u' : 'p' : 'l' : 'e' : d <- nrOcc c, not (null d), all isDigit d -> Just (read d)
      _ -> lookup (nrOcc c) [ ("Either", 2), ("Map", 2), ("State", 2), ("StateT", 3), ("ST", 2), ("IO", 1), ("Maybe", 1), ("List", 1), ("[]", 1), ("Set", 1), ("IntMap", 1) ]
             `orJust` 0
    orJust a d = Just (maybe d id a)


-- | A written type as a 'Ty', names resolved through the HIE file.
hsTy :: HMod -> HsType GhcPs -> Ty
hsTy m = go
  where
    ref n = maybe (NameRef Nothing (occ n) 0) idName (identAt (hmHie m) (posOf (locA n)) (occ n))
    con s as = TyCon (NameRef (Just "GHC.Types") s 0) as
    go = \case
      HsForAllTy _ _ t -> go (unLoc t)
      HsQualTy _ _ t -> go (unLoc t)
      HsTyVar _ _ n | isTyVarName (occ n) -> TyVar (NameRef Nothing (occ n) 0)
                    | otherwise -> TyCon (ref n) []
      HsAppTy _ f a -> case go (unLoc f) of
        TyCon c as -> TyCon c (as ++ [go (unLoc a)])
        TyApp g as -> TyApp g (as ++ [go (unLoc a)])
        g -> TyApp g [go (unLoc a)]
      HsFunTy _ _ a b -> TyFun (go (unLoc a)) (go (unLoc b))
      HsListTy _ a -> con "List" [go (unLoc a)]
      HsTupleTy _ _ [] -> con "Unit" []
      HsTupleTy _ _ as -> con ("Tuple" ++ show (length as)) (map (go . unLoc) as)
      HsParTy _ t -> go (unLoc t)
      HsBangTy _ _ t -> go (unLoc t)
      HsDocTy _ t _ -> go (unLoc t)
      _ -> TyOther
    isTyVarName s = case s of { c : _ -> c == '_' || (c >= 'a' && c <= 'z'); _ -> False }


conInfo :: QName -> ConDecl GhcPs -> [ConInfo]
conInfo q = \case
  ConDeclH98 { con_name = n, con_args = as } -> [ConInfo (occ n) (length (conArgs as)) (conFieldNames as) q]
  ConDeclGADT { con_names = ns, con_g_args = as } ->
    [ ConInfo (occ n) (case as of { PrefixConGADT _ ts -> length ts; RecConGADT _ (L _ fs) -> length fs }) Nothing q
    | n <- toList ns ]


conArgs :: HsConDeclH98Details GhcPs -> [LHsType GhcPs]
conArgs = \case
  PrefixCon _ as -> map hsScaledThing as
  InfixCon a b -> [hsScaledThing a, hsScaledThing b]
  RecCon (L _ fs) -> [ cd_fld_type f | L _ f <- fs, _ <- cd_fld_names f ]


conFieldNames :: HsConDeclH98Details GhcPs -> Maybe [String]
conFieldNames = \case
  RecCon (L _ fs) -> Just [ occNameString (rdrNameOcc (unLoc (foLabel n))) | L _ f <- fs, L _ n <- cd_fld_names f ]
  _ -> Nothing


topNames :: HsDecl GhcPs -> [String]
topNames = \case
  ValD _ FunBind { fun_id = n } -> [occ n]
  ValD _ PatBind { pat_lhs = p } -> [ occ n | VarPat _ n <- foldTree (on (\(q :: Pat GhcPs) -> [q])) p ]
  _ -> []


derivedClasses :: HsDataDefn GhcPs -> [LHsType GhcPs]
derivedClasses d = concatMap (clause . unLoc . deriv_clause_tys . unLoc) (dd_derivs d)
  where
    clause = \case
      DctSingle _ t -> [sig_body (unLoc t)]
      DctMulti _ ts -> map (sig_body . unLoc) ts
