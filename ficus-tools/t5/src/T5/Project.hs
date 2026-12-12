{-# LANGUAGE LambdaCase #-}
-- | Facts about all modules together: which constructors belong to which type, which data types become record
-- aliases (R3), fields, fixities and top level names.
module T5.Project
  ( Project(..), TypeInfo(..), ConInfo(..), QName
  , buildProject, conArgs, conFieldNames, lookupCon, lookupSyn, hsTy, qname, derivedClasses
  ) where

import Data.Data (Data)
import Data.Foldable (toList)
import Data.Graph (SCC(..), stronglyConnComp)
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import GHC.Hs
import GHC.Types.Name.Occurrence (occNameString)
import GHC.Types.Name.Reader (rdrNameOcc)
import GHC.Types.SrcLoc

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
  , prCons :: Map.Map QName ConInfo
  , prFields :: Map.Map QName [QName]      -- ^ field -> the types that declare it
  , prFixity :: Map.Map QName Fixity
  , prSyns :: Map.Map QName ([String], Ty)
  , prTops :: Map.Map String (Set.Set String)
  }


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
  }
  where
    raw = [ ((hmName m, occ n), (m, vars, defn)) | m <- mods, L _ (TyClD _ (DataDecl _ n vars _ defn)) <- hsmodDecls (hmAst m) ]
    synonyms = [ ((hmName m, occ n), typeRefs m rhs) | m <- mods, L _ (TyClD _ (SynDecl _ n _ _ rhs)) <- hsmodDecls (hmAst m) ]

    candidates =
      [ (q, typeRefs m (toList (dd_cons d)))
      | (q, (m, _, d)) <- raw, [con] <- [toList (dd_cons d)], ConDeclH98 { con_args = RecCon _ } <- [unLoc con] ]
    cyclic = Set.fromList $ concat
      [ ks | CyclicSCC ks <- stronglyConnComp [ (q, q, rs) | (q, rs) <- candidates ++ synonyms ] ]
    candidateSet = Set.fromList (map fst candidates)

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
