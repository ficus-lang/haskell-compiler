{-# LANGUAGE LambdaCase #-}
-- | For item 3 of T5-rules5: is there a place where Firmiana computes what a constructor, a tuple, a list or an unknown function gets, and
-- that fails or does not end, where Haskell never looks at it? With this plugin GHC does as Firmiana: before every other pass,
--
-- * `C e1 e2` (every constructor, also of tuples and lists and of newtypes, not of classes), `f e1` with a function that came as a
--   parameter or a field, and `pure e`, `return e` become `case e1 of x1 -> case e2 of x2 -> C x1 x2`;
-- * `map`, `fmap`, `<$>`, `zipWith` at lists, Maybe, Either and pairs give a result with every element computed (HeldRuntime);
-- * the functions of the lazy Data.Map are those of Data.Map.Strict.
--
-- Not changed: an argument of a function that is known (R28 decides there), a `let`, and the names given with -fplugin-opt (values that
-- need themselves, R20: t5 refuses them).
module HeldPlugin (plugin) where

import Control.Monad (foldM)

import GHC.Plugins
import GHC.Builtin.Names (eitherTyConName)
import GHC.Iface.Env (lookupNameCache)
import GHC.Types.TyThing (lookupId)


plugin :: Plugin
plugin = defaultPlugin { installCoreToDos = \skipped todos -> pure (CoreDoPluginPass "held" (pass skipped) : todos), pluginRecompile = purePlugin }


pass :: [String] -> ModGuts -> CoreM ModGuts
pass skipped guts = do
  binds <- mapM top (mg_binds guts)
  pure guts { mg_binds = binds }
  where
    here = moduleNameString (moduleName (mg_module guts))
    kept v = (here ++ "." ++ getOccString v) `elem` skipped
    top = \case
      NonRec v e | kept v -> pure (NonRec v e)
                 | otherwise -> NonRec v <$> expr emptyVarSet e
      Rec bs -> Rec <$> mapM (\(v, e) -> if kept v then pure (v, e) else (,) v <$> expr emptyVarSet e) bs


-- | `unknown`: the variables that came from a lambda or a pattern
expr :: VarSet -> CoreExpr -> CoreM CoreExpr
expr unknown e0 = case e0 of
  App _ _ -> do
    let (f, as) = collectArgs e0
    as' <- mapM (\a -> if isValArg a then expr unknown a else pure a) as
    f' <- case f of { Var _ -> pure f; _ -> expr unknown f }
    if holds f' as' then build f' as' else uncurry mkApps <$> replaced f' as'
  Lam v b -> Lam v <$> expr (extendVarSet unknown v) b
  Let b e -> Let <$> bind b <*> expr unknown e
  Case s v t as -> (\s' as' -> Case s' v t as') <$> expr unknown s <*> mapM (\(Alt c vs b) -> Alt c vs <$> expr (extendVarSetList unknown (v : vs)) b) as
  Cast e c -> (`Cast` c) <$> expr unknown e
  Tick t e -> Tick t <$> expr unknown e
  _ -> pure e0
  where
    bind = \case
      NonRec v e -> NonRec v <$> expr unknown e
      Rec bs -> Rec <$> mapM (\(v, e) -> (,) v <$> expr unknown e) bs

    holds f as = case f of
      Var v | Just c <- constructor v -> not (isClassTyCon (dataConTyCon c)) && length (filter isValArg as) >= dataConRepArity c
            | isGlobalId v -> nameOf v `elem` [("GHC.Internal.Base", "pure"), ("GHC.Internal.Base", "return")]
            | otherwise -> elemVarSet v unknown && not (isPredTy (idType v))
      _ -> False
    constructor v = case isDataConId_maybe v of { Just c -> Just c; _ -> isDataConWrapId_maybe v }

    build f as = do
      (lets, as') <- foldM one ([], []) as
      let body = mkApps f (reverse as')
          t = exprType body
      pure (foldl (\b (v, a) -> Case a v t [Alt DEFAULT [] b]) body lets)
    one (lets, done) a
      | isValArg a, work a = do
          v <- mkSysLocalM (fsLit "held") ManyTy (exprType a)
          pure ((v, a) : lets, Var v : done)
      | otherwise = pure (lets, a : done)
    work a =
      let t = exprType a
      in not (isPredTy t) && not (isUnliftedType' t) && case a of { Lam _ _ -> False; Lit _ -> False; Cast (Lam _ _) _ -> False; Var v | isGlobalId v -> False; _ -> not (isTyCoArg a) }
    isUnliftedType' t = typeLevity_maybe t /= Just Lifted


nameOf :: Var -> (String, String)
nameOf v = (maybe "" (moduleNameString . moduleName) (nameModule_maybe (varName v)), getOccString v)


-- | the function of HeldRuntime or Data.Map.Strict with the same type, and its arguments
replaced :: CoreExpr -> [CoreExpr] -> CoreM (CoreExpr, [CoreExpr])
replaced f as = case f of
  Var v | isGlobalId v -> case (nameOf v, as) of
    -- t5 gives an infinite range its length from the list that it goes with: `zip xs (map f [n ..])`
    (("GHC.Internal.Base", "map"), _) | any endless as -> pure (f, as)
                                      | otherwise -> runtime "mapList" as
    (("GHC.Internal.List", "zipWith"), _) -> runtime "zipWithList" as
    (("GHC.Internal.List", "zipWith3"), _) -> runtime "zipWith3List" as
    (("Data.Map.Internal", n), _) | n `elem` lazyMap -> (\g -> (g, as)) <$> sameHome v "Data.Map.Strict.Internal" n
    -- fmap: the functor, its dictionary, then the two types; <$>: the functor, the two types, then the dictionary
    (("GHC.Internal.Base", "fmap"), Type functor : _ : Type a : Type b : rest) -> mapping functor a b rest
    (("GHC.Internal.Data.Functor", "<$>"), Type functor : Type a : Type b : _ : rest) -> mapping functor a b rest
    _ -> pure (f, as)
  _ -> pure (f, as)
  where
    endless a = case collectArgs a of { (Var v, _) -> snd (nameOf v) == "enumFrom"; _ -> False }
    -- by the type constructor itself: the project has a `List` of its own (Data.NonEmptyList)
    mapping functor a b rest = case splitTyConApp_maybe functor of
      Just (c, ts)
        | c == listTyCon, [] <- ts -> runtime "mapList" (Type a : Type b : rest)
        | c == maybeTyCon, [] <- ts -> runtime "mapMaybe_" (Type a : Type b : rest)
        | tyConName c == eitherTyConName, [e] <- ts -> runtime "mapRight" (Type a : Type b : Type e : rest)
        | c == tupleTyCon Boxed 2, [e] <- ts -> runtime "mapPair" (Type a : Type b : Type e : rest)
      _ -> pure (f, as)
    -- in the package of the lazy one
    sameHome v m n = case nameModule_maybe (varName v) of
      Just home -> named (mkModule (moduleUnit home) (mkModuleName m)) n
      Nothing -> pure f
    runtime n as' = do
      env <- getHscEnv
      case [ m | u <- listUnitInfo (hsc_units env), unitPackageNameString u == "held-plugin", let m = mkModule (mkUnit u) (mkModuleName "HeldRuntime") ] of
        m : _ -> (\g -> (g, as')) <$> named m n
        [] -> error "HeldPlugin: -package held-plugin is missing"
    named m n = do
      env <- getHscEnv
      Var <$> (liftIO (lookupNameCache (hsc_NC env) m (mkVarOcc n)) >>= lookupId)


-- | of Data.Map.Internal: those that keep a value or a result for later
lazyMap :: [String]
lazyMap =
  [ "insert", "insertWith", "insertWithKey", "insertLookupWithKey", "adjust", "adjustWithKey", "alter", "update", "updateWithKey", "unionWith", "unionsWith", "unionWithKey", "intersectionWith", "intersectionWithKey"
  , "differenceWith", "map", "mapWithKey", "mapAccum", "mapAccumWithKey", "mapMaybe", "mapMaybeWithKey", "mapEither", "mapEitherWithKey", "fromSet", "fromList", "fromListWith", "fromListWithKey"
  , "fromAscList", "fromAscListWith", "fromDistinctAscList", "singleton", "mapKeysWith", "findWithDefault" ]
