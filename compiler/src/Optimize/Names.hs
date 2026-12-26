{-# LANGUAGE BangPatterns #-}
module Optimize.Names
  ( Tracker
  , run
  , generate
  , registerKernel
  , registerGlobal
  , registerDebug
  , registerCtor
  , registerField
  , registerFieldDict
  , registerFieldList
  --
  , fromVarIndex
  )
  where


import qualified Data.Map as Map
import qualified Data.Set as Set

import qualified String as S

import qualified AST.Canonical as Can
import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Data.Index as Index
import qualified Elm.ModuleName as ModuleName
import qualified Reporting.Annotation as A



-- GENERATOR


-- T5-A1r: a first order step type (rank 1, so it can be translated to Firmiana).
-- The fields are lazy, as the arguments passed to the continuation were.


newtype Tracker a =
  Tracker (
    Int
    -> Set.Set Opt.Global
    -> Map.Map N.Name Int
    -> TStep a
  )


data TStep a =
  TStep Int (Set.Set Opt.Global) (Map.Map N.Name Int) a


run :: Tracker a -> (Set.Set Opt.Global, Map.Map N.Name Int, a)
run (Tracker k) =
  case k 0 Set.empty Map.empty of
    TStep _uid deps fields value -> (deps, fields, value)


generate :: Tracker N.Name
generate =
  Tracker $ \uid deps fields ->
    TStep (uid + 1) deps fields (fromVarIndex uid)


registerKernel :: Module.Kernel -> a -> Tracker a
registerKernel home value =
  Tracker $ \uid deps fields ->
    TStep uid (Set.insert (Opt.toKernelGlobal home) deps) fields value


registerGlobal :: ModuleName.Canonical -> N.Name -> Tracker Opt.Expr
registerGlobal home name =
  Tracker $ \uid deps fields ->
    let global = Opt.Global home name in
    TStep uid (Set.insert global deps) fields (Opt.VarGlobal global)


registerDebug :: N.Name -> ModuleName.Canonical -> A.Region -> Tracker Opt.Expr
registerDebug name home region =
  Tracker $ \uid deps fields ->
    let global = Opt.Global ModuleName.debug name in
    TStep uid (Set.insert global deps) fields (Opt.VarDebug name home region Nothing)


registerCtor :: ModuleName.Canonical -> N.Name -> Index.ZeroBased -> Can.CtorOpts -> Tracker Opt.Expr
registerCtor home name index opts =
  Tracker $ \uid deps fields ->
    let
      global = Opt.Global home name
      newDeps = Set.insert global deps
    in
    case opts of
      Can.Normal ->
        TStep uid newDeps fields (Opt.VarGlobal global)

      Can.Enum ->
        TStep uid newDeps fields $
          case () of
            _ | name == N.true  && home == ModuleName.basics -> Opt.Bool True
              | name == N.false && home == ModuleName.basics -> Opt.Bool False
              | otherwise                                    -> Opt.VarEnum global index

      Can.Unbox ->
        TStep uid (Set.insert identity newDeps) fields (Opt.VarBox global)


identity :: Opt.Global
identity =
  Opt.Global ModuleName.basics N.identity


registerField :: N.Name -> a -> Tracker a
registerField name value =
  Tracker $ \uid d fields ->
    TStep uid d (Map.insertWith (+) name 1 fields) value


registerFieldDict :: Map.Map N.Name v -> a -> Tracker a
registerFieldDict newFields value =
  Tracker $ \uid d fields ->
    TStep uid d (Map.unionWith (+) fields (Map.map toOne newFields)) value


toOne :: a -> Int
toOne _ = 1


registerFieldList :: [N.Name] -> a -> Tracker a
registerFieldList names value =
  Tracker $ \uid deps fields ->
    TStep uid deps (foldr addOne fields names) value


addOne :: N.Name -> Map.Map N.Name Int -> Map.Map N.Name Int
addOne name fields =
  Map.insertWith (+) name 1 fields



-- FROM VAR INDEX


fromVarIndex :: Int -> N.Name
fromVarIndex index =
  N.fromString (S.varIndexed index)



-- INSTANCES


instance Functor Tracker where
  {-# INLINE fmap #-}
  fmap func (Tracker kv) =
    Tracker $ \n d f ->
      case kv n d f of
        TStep n1 d1 f1 value ->
          TStep n1 d1 f1 (func value)


instance Applicative Tracker where
  {-# INLINE pure #-}
  pure value =
    Tracker $ \n d f -> TStep n d f value

  {-# INLINE (<*>) #-}
  (<*>) (Tracker kf) (Tracker kv) =
    Tracker $ \n d f ->
      case kf n d f of
        TStep n1 d1 f1 func ->
          case kv n1 d1 f1 of
            TStep n2 d2 f2 value ->
              TStep n2 d2 f2 (func value)


instance Monad Tracker where
  return = pure

  {-# INLINE (>>=) #-}
  (>>=) (Tracker k) callback =
    Tracker $ \n d f ->
      case k n d f of
        TStep n1 d1 f1 a ->
          case callback a of
            Tracker kb -> kb n1 d1 f1
