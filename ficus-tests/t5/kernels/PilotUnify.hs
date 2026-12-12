{-# LANGUAGE QuasiQuotes #-}
module PilotUnify where

-- Type.Instantiate, Type.UnionFind, Type.Unify, Type.Occurs and the readout of Type.Type on made up types: types with shared
-- variables are unified one pair after the other in one store.

import qualified Data.List as List
import qualified Data.Map.Strict as Map

import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Prim.TypeVar as Var
import qualified Elm.ModuleName as ModuleName
import qualified KernelShow as Show
import qualified Type.Error as ET
import qualified Type.Instantiate as Instantiate
import qualified Type.Occurs as Occurs
import qualified Type.Store as Store
import Type.Type (Check, Variable)
import qualified Type.Type as Type
import qualified Type.UnionFind as UF
import qualified Type.Unify as Unify


unifyLines :: [String]
unifyLines =
  [ "cases " ++ Show.list (\seed -> Store.run (session 3 (1 + seed `mod` 3) seed)) [1 .. 400]
  , "cases " ++ show (List.foldl' (\sum seed -> (sum * 31 + Show.checksum (Show.hexBytes (Store.run (session (2 + seed `mod` 4) (1 + seed `mod` 5) seed)))) `mod` 1000000007) 7 [401 .. 6000])
  , "points " ++ Show.list (\seed -> Store.run (points 40 seed)) [1 .. 50]
  , "large " ++ show (Show.checksum (Show.hexBytes (Store.run (large 300))))
  ]


-- | Some pairs of types over the same variables, up to the first failure or cycle: the solver does not go on with such types either.
session :: Int -> Int -> Int -> Check String
session depth count seed =
  do  flexes <- mapM (\name -> fmap ((,) name) (if child seed 9 `mod` 4 == 0 && name == Var.a then Type.nameToRigid name else if child seed 8 `mod` 3 == 0 && name == Var.b then Type.mkFlexVar else Type.nameToFlex name)) (variables ++ rows)
      let free = Map.fromList (map (\(name, var) -> (name, Type.VarN var)) flexes)
      pairs free (map snd flexes) (map (\i -> (tipe depth (child seed (2 * i)), tipe depth (child seed (2 * i + 1)))) [1 .. count])


pairs :: Map.Map Var.Var Type.Type -> [Variable] -> [(Can.Type, Can.Type)] -> Check String
pairs free flexes todo =
  case todo of
    [] ->
      do  ends <- mapM readout flexes
          return ("/" ++ List.intercalate "," ends)

    (t1, t2) : rest ->
      do  v1 <- variable Map.empty =<< Instantiate.fromSrcType free t1
          v2 <- variable Map.empty =<< Instantiate.fromSrcType free t2
          answer <- Unify.unify v1 v2
          case answer of
            Unify.Ok vars ->
              do  cycles <- mapM Occurs.occurs (v1 : flexes)
                  if or cycles then return ("cycle" ++ concatMap Show.bool cycles) else do
                    end <- readout v1
                    same <- UF.equivalent v1 v2
                    more <- pairs free flexes rest
                    return ("ok" ++ show (length vars) ++ Show.bool same ++ end ++ ";" ++ more)

            Unify.Err vars e1 e2 ->
              return ("err" ++ show (length vars) ++ failure e1 ++ "~" ++ failure e2)

            Unify.Runaway infinite ->
              return ("runaway" ++ Show.bool infinite)


-- | The annotation can only be read if there is no cycle and no error in it.
readout :: Variable -> Check String
readout var =
  do  cycle' <- Occurs.occurs var
      if cycle' then return "cycle" else do
        broken <- hasError var
        if broken then fmap failure (Type.toErrorType var) else do
          Can.Forall names canonical <- Type.toAnnotation var
          return (Show.list name (Map.keys names) ++ canType canonical)


hasError :: Variable -> Check Bool
hasError var =
  do  Type.Descriptor content _ _ _ <- UF.get var
      case content of
        Type.Error -> return True
        Type.Alias _ _ args real -> fmap or (mapM hasError (real : map snd args))
        Type.Structure flat ->
          case flat of
            Type.App1 _ _ args -> fmap or (mapM hasError args)
            Type.Fun1 a b -> fmap or (mapM hasError [a, b])
            Type.EmptyRecord1 -> return False
            Type.Record1 fields ext -> fmap or (mapM hasError (ext : Map.elems fields))
            Type.Unit1 -> return False
            Type.Pair1 a b -> fmap or (mapM hasError [a, b])
            Type.Triple1 a b c -> fmap or (mapM hasError [a, b, c])
        _ -> return False


-- | As the solver does it, without its pools.
variable :: Map.Map Var.Var Variable -> Type.Type -> Check Variable
variable names t =
  case t of
    Type.VarN v -> return v
    Type.PlaceHolder x -> maybe Type.mkFlexVar return (Map.lookup x names)
    Type.AppN home x args -> structure . Type.App1 home x =<< mapM (variable names) args
    Type.FunN a b -> do { v <- variable names a; w <- variable names b; structure (Type.Fun1 v w) }
    Type.AliasN home x args real ->
      do  vars <- mapM (\(arg, sub) -> fmap ((,) arg) (variable names sub)) args
          inner <- variable (Map.fromList vars) real
          fresh (Type.Alias home x vars inner)
    Type.RecordN fields ext -> do { vars <- traverse (variable names) fields; e <- variable names ext; structure (Type.Record1 vars e) }
    Type.EmptyRecordN -> structure Type.EmptyRecord1
    Type.UnitN -> structure Type.Unit1
    Type.PairN a b -> do { v <- variable names a; w <- variable names b; structure (Type.Pair1 v w) }
    Type.TripleN a b c -> do { v <- variable names a; w <- variable names b; x <- variable names c; structure (Type.Triple1 v w x) }


structure :: Type.FlatType -> Check Variable
structure flat =
  fresh (Type.Structure flat)


fresh :: Type.Content -> Check Variable
fresh content =
  UF.fresh (Type.Descriptor content Type.noRank Type.noMark Nothing)



-- MADE UP TYPES


child :: Int -> Int -> Int
child seed i =
  (Show.random (Show.random (seed * 37 + i * 101 + 11))) `div` 16


variables :: [Var.Var]
variables =
  [ Var.a, Var.b, Var.c, Var.genAny 3, Var.genNumber 0, Var.genComparable 0, Var.genAppendable 0, Var.genCompAppend 0, Var.genComparable 2 ]


anyVar :: Int -> Var.Var
anyVar seed =
  case drop (seed `mod` length variables) variables of
    x : _ -> x
    [] -> Var.a


-- | What can stand after `{ ... |`
rowVar :: Int -> Var.Var
rowVar seed =
  case seed `mod` 3 of
    0 -> Var.genAny 4
    1 -> Var.genAny 5
    _ -> Var.genAny 6


rows :: [Var.Var]
rows =
  map rowVar [0, 1, 2]


tipe :: Int -> Int -> Can.Type
tipe depth seed =
  let sub i = tipe (depth - 1) (child seed i) in
  case child seed 0 `mod` (if depth <= 0 then 7 else 20) of
    0 -> Can.TType ModuleName.basics T.int []
    1 -> Can.TType ModuleName.string T.string []
    2 -> Can.TUnit
    3 -> Can.TType ModuleName.basics T.float []
    n | n < 7 -> Can.TVar (anyVar (child seed 1))
    7 -> Can.TType ModuleName.list T.list [sub 1]
    8 -> Can.TType ModuleName.list T.list [sub 1]
    9 -> Can.TType ModuleName.result T.result [sub 1, sub 2]
    10 -> Can.TPair (sub 1) (sub 2)
    11 -> Can.TTriple (sub 1) (sub 2) (sub 3)
    12 -> Can.TAlias ModuleName.basics T.maybe [(Var.a, sub 1), (Var.b, sub 2)] (Can.Holey (Can.TPair (Can.TVar Var.b) (Can.TType ModuleName.list T.list [Can.TVar Var.a])))
    13 -> Can.TAlias ModuleName.basics T.value [] (Can.Filled (closed (sub 1)))
    n | n < 17 -> Can.TLambda (sub 1) (sub 2)
      | otherwise -> Can.TRecord (Map.fromList (map (\i -> (field i, Can.FieldType (fromIntegral i) (sub i))) (filter (\i -> child seed (20 + i) `mod` 2 == 0) [1 .. 5]))) (if child seed 30 `mod` 3 == 0 then Nothing else Just (rowVar (child seed 31)))


-- | An alias without arguments has no variables in its type: neither the occurs check nor toAnnotation looks for them there.
closed :: Can.Type -> Can.Type
closed t =
  case t of
    Can.TLambda a b -> Can.TLambda (closed a) (closed b)
    Can.TVar _ -> Can.TUnit
    Can.TType home x args -> Can.TType home x (map closed args)
    Can.TRecord fields _ -> Can.TRecord (Map.map (\(Can.FieldType i sub) -> Can.FieldType i (closed sub)) fields) Nothing
    Can.TUnit -> Can.TUnit
    Can.TPair a b -> Can.TPair (closed a) (closed b)
    Can.TTriple a b c -> Can.TTriple (closed a) (closed b) (closed c)
    Can.TAlias home x args real -> Can.TAlias home x (map (fmap closed) args) (case real of { Can.Holey sub -> Can.Holey sub; Can.Filled sub -> Can.Filled (closed sub) })


field :: Int -> N.Name
field i =
  case i of
    1 -> [N.ascii|x|]
    2 -> [N.ascii|yy|]
    3 -> [N.ascii|name|]
    4 -> [N.ascii|z|]
    _ -> [N.ascii|b|]



-- POINTS


points :: Int -> Int -> Check String
points count seed =
  do  vars <- mapM (\_ -> Type.mkFlexVar) [1 .. count]
      let at i = case drop (i `mod` count) vars of { x : _ -> return x; [] -> Type.mkFlexVar }
      mapM_ (\i -> do { x <- at (child seed i); y <- at (child seed (i + 100)); number <- Type.mkFlexNumber; d <- UF.get number; UF.union x y d }) [1 .. 25]
      redundant <- mapM UF.redundant vars
      same <- mapM (\i -> do { x <- at i; y <- at (child seed i); UF.equivalent x y }) [1 .. count]
      return (concatMap Show.bool redundant ++ concatMap Show.bool same)


-- | A chain of functions over lists and records, as long as the number says, unified with its copy.
large :: Int -> Check String
large size =
  do  a <- Type.nameToFlex Var.a
      b <- Type.nameToFlex Var.b
      let chain end = List.foldl' (\t i -> Can.TLambda (Can.TType ModuleName.list T.list [Can.TRecord (Map.fromList [(field (i `mod` 5 + 1), Can.FieldType 0 (tipe 3 i))]) Nothing]) t) end [1 .. size]
      flexes <- mapM (\name' -> fmap ((,) name' . Type.VarN) (Type.nameToFlex name')) (variables ++ rows)
      let free v = Map.insert Var.c (Type.VarN v) (Map.fromList flexes)
      v1 <- variable Map.empty =<< Instantiate.fromSrcType (free a) (chain (Can.TVar Var.c))
      v2 <- variable Map.empty =<< Instantiate.fromSrcType (free b) (chain (Can.TVar Var.c))
      answer <- Unify.unify v1 v2
      end <- readout v1
      return (case answer of { Unify.Ok vars -> "ok" ++ show (length vars) ++ end; Unify.Err _ _ _ -> "err"; Unify.Runaway _ -> "runaway" })



-- SHOWN


name :: Var.Var -> String
name v =
  Var.varToChars v ++ "'"


typeName :: ModuleName.Canonical -> T.Name -> String
typeName (ModuleName.Canonical _ _) t =
  T.nameToChars t


canType :: Can.Type -> String
canType t =
  case t of
    Can.TLambda a b -> "(" ++ canType a ++ ">" ++ canType b ++ ")"
    Can.TVar v -> name v
    Can.TType home x args -> typeName home x ++ Show.list canType args
    Can.TRecord fields ext -> "{" ++ concatMap (\(x, Can.FieldType _ sub) -> N.toChars x ++ ":" ++ canType sub ++ ",") (Map.toList fields) ++ maybe "" name ext ++ "}"
    Can.TUnit -> "()"
    Can.TPair a b -> "(" ++ canType a ++ "," ++ canType b ++ ")"
    Can.TTriple a b c -> "(" ++ canType a ++ "," ++ canType b ++ "," ++ canType c ++ ")"
    Can.TAlias home x args real -> typeName home x ++ Show.list (\(v, sub) -> name v ++ canType sub) args ++ "=" ++ (case real of { Can.Holey sub -> "h" ++ canType sub; Can.Filled sub -> "f" ++ canType sub })


failure :: ET.Type -> String
failure t =
  case t of
    ET.Lambda a b cs -> "(" ++ List.intercalate ">" (map failure (a : b : cs)) ++ ")"
    ET.Infinite -> "inf"
    ET.Error -> "?"
    ET.FlexVar v -> name v
    ET.FlexSuper super v -> superType super ++ name v
    ET.RigidVar v -> "!" ++ name v
    ET.RigidSuper super v -> "!" ++ superType super ++ name v
    ET.Type home x args -> typeName home x ++ Show.list failure args
    ET.Record fields ext -> "{" ++ concatMap (\(x, sub) -> N.toChars x ++ ":" ++ failure sub ++ ",") (Map.toList fields) ++ (case ext of { ET.Closed -> ""; ET.FlexOpen v -> name v; ET.RigidOpen v -> "!" ++ name v }) ++ "}"
    ET.Unit -> "()"
    ET.Pair a b -> "(" ++ failure a ++ "," ++ failure b ++ ")"
    ET.Triple a b c -> "(" ++ failure a ++ "," ++ failure b ++ "," ++ failure c ++ ")"
    ET.Alias home x args real -> typeName home x ++ Show.list (\(v, sub) -> name v ++ failure sub) args ++ "=" ++ failure real


superType :: ET.Super -> String
superType super =
  case super of
    ET.Number -> "n"
    ET.Comparable -> "c"
    ET.Appendable -> "a"
    ET.CompAppend -> "ca"
