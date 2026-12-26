{-# LANGUAGE PatternGuards #-}
-- | (P1) the field types of a custom type at an exact type.
--
-- A union shape (`Ir.UnionShape`) writes the i-th type parameter as `TyCon "#i" []`. A field that is an extensible record
-- `{ r | x : Int }` keeps its row as a slot `("#row", TyCon "#i" [])` in the field list (`Modules.canToM`): no Elm field
-- can be named `#row`. Putting in the arguments of the exact type fills the slot: a closed record row adds its fields (the
-- result is in Elm's `Name` order, the same `MType` as the record's own type); any other row is dropped.
module Firmiana.Mono.RowShape
  ( nameOrder
  , rowSlot
  , substShape
  , rowParams
  )
  where


import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Set as Set

import qualified AST.Prim.Name as N
import qualified String as S
import Firmiana.Mono.Class (MType(..))
import Firmiana.Mono.Ir (UnionShape(..))


-- | the name of the slot that holds the row variable of an extensible record field
rowSlot :: String
rowSlot = "#row"


-- | a field type of a union shape with the arguments of the exact type put in
substShape :: [MType] -> MType -> MType
substShape args ty =
  case ty of
    TyCon ('#' : ds) [] | [(i, "")] <- reads ds, i < length args -> args !! i
    TyCon c xs -> TyCon c (map go xs)
    TyFun a b -> TyFun (go a) (go b)
    TyRecord fs ->
      let (rows, own) = List.partition ((== rowSlot) . fst) fs
          own' = [ (f, go x) | (f, x) <- own ]
          extra = concat [ rs | (_, r) <- rows, TyRecord rs <- [go r] ]
      in if null rows then TyRecord own' else TyRecord (List.sortOn (nameOrder . fst) (own' ++ extra))
    TyTuple xs -> TyTuple (map go xs)
    TyUnit -> TyUnit
  where
    go = substShape args


-- the order of a record's fields: Elm's `Name` order (Map.toList of the canonical fields), which is also the struct layout
-- and the order `Debug.toString` prints (shorter names first)
nameOrder :: String -> N.Name
nameOrder = N.fromString . S.fromChars


-- | (RP5) the type parameters of a custom type that are rows: the parameter is the row of an extensible record field
-- (`type T r = T { r | x : Int }`), or it is passed at a row parameter of another custom type (followed across types, each
-- type entered once). A phantom row (`type Value p = Value String` used as `Value { p | a : A }`) is not one.
rowParams :: Map.Map String UnionShape -> String -> Set.Set Int
rowParams unions tid0 = go Set.empty tid0
  where
    go seen tid =
      case Map.lookup tid unions of
        Just u | not (Set.member tid seen) -> Set.unions [ inField (Set.insert tid seen) f | (_, _, fs) <- usCtors u, f <- fs ]
        _ -> Set.empty
    inField seen ty =
      case ty of
        TyRecord fs ->
          let own = Set.fromList [ i | (n, TyCon ('#' : ds) []) <- fs, n == rowSlot, [(i, "")] <- [reads ds] ]
          in Set.unions (own : [ inField seen x | (_, x) <- fs ])
        TyCon c xs ->
          let direct = case [ (j, i) | (j, TyCon ('#' : ds) []) <- zip [0 ..] xs, [(i, "")] <- [reads ds] ] of
                         [] -> Set.empty
                         -- T5-A7: `inner` walks all types below `c`: only for an argument that is a parameter
                         given -> let inner = go seen c in Set.fromList [ i | (j, i) <- given, Set.member j inner ]
          in Set.unions (direct : map (inField seen) xs)
        TyFun a b -> Set.union (inField seen a) (inField seen b)
        TyTuple xs -> Set.unions (map (inField seen) xs)
        TyUnit -> Set.empty
