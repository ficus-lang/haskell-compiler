{-# LANGUAGE BangPatterns, OverloadedStrings, TemplateHaskell #-}
module Canonicalize.Environment.Foreign
  ( createInitialEnv
  )
  where


import Control.Monad (foldM)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Data.Map.Utils as Map

import qualified Crash

import qualified AST.Canonical as Can
import qualified AST.Source as Src
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified AST.Prim.Operator as Op
import qualified AST.Prim.TypeName as T
import qualified Canonicalize.Environment as Env
import qualified Canonicalize.Environment.BuiltinList as BuiltinList
import qualified Canonicalize.Environment.PreludeBits as PreludeBits
import qualified Canonicalize.Environment.PreludeVector as PreludeVector
import qualified Canonicalize.Members as Members
import qualified Elm.Interface as I
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified Reporting.Annotation as A
import qualified Reporting.Error.Canonicalize as Error
import qualified Reporting.Result as Result



-- RESULT


type Result i w a =
  Result.Result i w Error.Error a


-- | Firmiana (fix/elm-mode): the Bool is True for a `.fmn` module (Canonicalize.Mode)
createInitialEnv :: Bool -> ModuleName.Canonical -> Map.Map Module.Name I.Interface -> [Src.Import] -> Result i w Env.Env
createInitialEnv fmn home ifaces imports =
  do  (State vs ts0 cs bs0 qvs qts qcs) <- foldM (addImport fmn ifaces) emptyState (toSafeImports home (PreludeBits.withoutSoft (PreludeVector.withoutSoft imports)))
      -- Ficcus (PRELUDE-1): the soft prelude import of the built-in `Vector`, after all the others
      let !ts = if any PreludeVector.isSoft imports then PreludeVector.addVectorType ifaces ts0 else ts0
      -- (BITOPS) the one of the bitwise operators
      let !bs = if any PreludeBits.isSoft imports then PreludeBits.addOperators ifaces bs0 else bs0
      Result.ok (Env.Env home (Map.map infoToVar vs) ts cs bs qvs qts qcs)


infoToVar :: Env.Info Can.Annotation -> Env.Var
infoToVar info =
  case info of
    Env.Specific home tipe -> Env.Foreign home tipe
    Env.Ambiguous h hs     -> Env.Foreigns h hs



-- STATE


data State =
  State
    { _vars :: Env.Exposed N.Name Can.Annotation
    , _types :: Env.Exposed T.Name Env.Type
    , _ctors :: Env.Exposed N.Name Env.Ctor
    , _binops :: Env.Exposed Op.Name Env.Binop
    , _q_vars :: Env.Qualified N.Name Can.Annotation
    , _q_types :: Env.Qualified T.Name Env.Type
    , _q_ctors :: Env.Qualified N.Name Env.Ctor
    }


emptyState :: State
emptyState =
  State Map.empty emptyTypes Map.empty Map.empty Map.empty Map.empty Map.empty


emptyTypes :: Env.Exposed T.Name Env.Type
emptyTypes =
  Map.singleton T.list (Env.Specific ModuleName.list (Env.Union 1 ModuleName.list))



-- TO SAFE IMPORTS


toSafeImports :: ModuleName.Canonical -> [Src.Import] -> [Src.Import]
toSafeImports (ModuleName.Canonical pkg _) imports =
  if Pkg.isKernel pkg
  then filter isNormal imports
  else imports


isNormal :: Src.Import -> Bool
isNormal (Src.Import (A.At _ name) maybeAlias _) =
  if Module.isKernel name
  then
    case maybeAlias of
      Nothing -> False
      Just _  -> $(Crash.crash 'isNormal) "kernel imports cannot use `as`"
  else
    True



-- ADD IMPORTS


addImport :: Bool -> Map.Map Module.Name I.Interface -> State -> Src.Import -> Result i w State
addImport fmn ifaces (State vs ts cs bs qvs qts qcs) (Src.Import (A.At _ name) maybeAlias exposing) =
  let
    (I.Interface pkg defs unions aliases binops) = $(Map.require 'addImport) name ifaces Module.toChars
    !prefix = case maybeAlias of { Just p -> p ; Nothing -> Module.toPrefix name }
    !home = ModuleName.Canonical pkg name

    !rawTypeInfo0 =
      Map.union
        (Map.mapMaybeWithKey (unionToType home) unions)
        (Map.mapMaybeWithKey (aliasToType home) aliases)

    -- Firmiana (track E3, `.fmn` only since fix/elm-mode): the built-in `List.List` (Canonicalize.Environment.BuiltinList)
    !rawTypeInfo = BuiltinList.addListType fmn home rawTypeInfo0

    -- Firmiana (ATTACH A1): the members of types are not plain values; they are reached through their type
    (plainDefs, memberDefs) = Members.partitionDefs defs
    !vars = Map.map (Env.Specific home) plainDefs
    !types = Map.map (Env.Specific home . fst) rawTypeInfo
    !ctors = Map.foldr (addExposed . snd) Map.empty rawTypeInfo

    !memberInfo =
      Map.mapMaybeWithKey
        (\tname _ -> Map.map (Env.Specific home) <$> Map.lookup (T.nameToChars tname) memberDefs)
        types

    !qvs2 =
      Map.foldrWithKey
        (\tname ms q -> foldr (\key -> addQualified key ms) q (Members.importKeys prefix tname))
        (addQualified prefix vars qvs)
        memberInfo

    !qts2 = BuiltinList.addQualifiedTypes home prefix types qts   -- Ficcus (E3, fix listamb)
    !qcs2 = addQualified prefix ctors qcs
  in
  case exposing of
    Src.Open ->
      let
        !vs2 = addExposed vs vars
        !ts2 = addExposed ts types
        !cs2 = addExposed cs ctors
        !bs2 = addExposed bs (Map.mapWithKey (binopToBinop home) binops)
        !qvs3 = Map.foldrWithKey (\tname ms q -> addQualified (Members.exposedKey tname) ms q) qvs2 memberInfo
      in
      Result.ok (State vs2 ts2 cs2 bs2 qvs3 qts2 qcs2)

    Src.Explicit exposedList ->
      foldM
        (addExposedValue home vars rawTypeInfo memberInfo binops)
        (State vs ts cs bs qvs2 qts2 qcs2)
        exposedList


addExposed :: (Ord k) => Env.Exposed k a -> Env.Exposed k a -> Env.Exposed k a
addExposed =
  Map.unionWith Env.mergeInfo


addQualified :: (Ord k) => Module.Prefix -> Env.Exposed k a -> Env.Qualified k a -> Env.Qualified k a
addQualified prefix exposed qualified =
  Map.insertWith addExposed prefix exposed qualified



-- UNION


unionToType :: ModuleName.Canonical -> T.Name -> I.Union -> Maybe (Env.Type, Env.Exposed N.Name Env.Ctor)
unionToType home name union =
  unionToTypeHelp home name <$> I.toPublicUnion union


unionToTypeHelp :: ModuleName.Canonical -> T.Name -> Can.Union -> (Env.Type, Env.Exposed N.Name Env.Ctor)
unionToTypeHelp home name union@(Can.Union vars ctors _ _) =
  let
    addCtor dict (Can.Ctor ctor index _ args) =
      Map.insert ctor (Env.Specific home (Env.Ctor home name union index args)) dict
  in
  ( Env.Union (length vars) home
  , List.foldl' addCtor Map.empty ctors
  )



-- ALIAS


aliasToType :: ModuleName.Canonical -> T.Name -> I.Alias -> Maybe (Env.Type, Env.Exposed N.Name Env.Ctor)
aliasToType home name alias =
  aliasToTypeHelp home name <$> I.toPublicAlias alias


aliasToTypeHelp :: ModuleName.Canonical -> T.Name -> Can.Alias -> (Env.Type, Env.Exposed N.Name Env.Ctor)
aliasToTypeHelp home name (Can.Alias vars tipe) =
  (
    Env.Alias (length vars) home vars tipe
  ,
    case tipe of
      Can.TRecord fields Nothing ->
        let
          avars = map (\var -> (var, Can.TVar var)) vars
          alias =
            foldr
              (\(_,t1) t2 -> Can.TLambda t1 t2)
              (Can.TAlias home name avars (Can.Filled tipe))
              (Can.fieldsToList fields)
        in
        Map.singleton (T.nameToName name) (Env.Specific home (Env.RecordCtor home vars alias))

      _ ->
        Map.empty
  )



-- BINOP


binopToBinop :: ModuleName.Canonical -> Op.Name -> I.Binop -> Env.Info Env.Binop
binopToBinop home op (I.Binop name annotation associativity precedence) =
  Env.Specific home (Env.Binop op home name annotation associativity precedence)



-- ADD EXPOSED VALUE


addExposedValue
  :: ModuleName.Canonical
  -> Env.Exposed N.Name Can.Annotation
  -> Map.Map T.Name (Env.Type, Env.Exposed N.Name Env.Ctor)
  -> Map.Map T.Name (Env.Exposed N.Name Can.Annotation)
  -> Map.Map Op.Name I.Binop
  -> State
  -> Src.Exposed
  -> Result i w State
addExposedValue home vars types memberInfo binops (State vs ts cs bs qvs qts qcs) exposed =
  case exposed of
    Src.Lower (A.At region name) ->
      case Map.lookup name vars of
        Just info ->
          Result.ok (State (Map.insertWith Env.mergeInfo name info vs) ts cs bs qvs qts qcs)

        Nothing ->
          Result.throw (Error.ImportExposedValueNotFound region home name (Map.keys vars))

    Src.Upper (A.At region name) privacy ->
      case privacy of
        Src.Private ->
          case Map.lookup name types of
            Just (tipe, ctors) ->
              case tipe of
                Env.Union _ _ ->
                  let
                    !ts2 = Map.insert name (Env.Specific home tipe) ts
                    !qvs2 = exposeMembers name memberInfo qvs
                  in
                  Result.ok (State vs ts2 cs bs qvs2 qts qcs)

                Env.Alias _ _ _ _ ->
                  let
                    !ts2 = Map.insert name (Env.Specific home tipe) ts
                    !cs2 = addExposed cs ctors
                  in
                  Result.ok (State vs ts2 cs2 bs qvs qts qcs)

            Nothing ->
              case checkForCtorMistake (T.nameToName name) types of
                tipe:_ ->
                  Result.throw $ Error.ImportCtorByName region (T.nameToName name) tipe

                [] ->
                  Result.throw $ Error.ImportExposedTypeNotFound region home name (Map.keys types)

        Src.Public dotDotRegion ->
          case Map.lookup name types of
            Just (tipe, ctors) ->
              case tipe of
                Env.Union _ _ ->
                  let
                    !ts2 = Map.insert name (Env.Specific home tipe) ts
                    !cs2 = addExposed cs ctors
                    !qvs2 = exposeMembers name memberInfo qvs
                  in
                  Result.ok (State vs ts2 cs2 bs qvs2 qts qcs)

                Env.Alias _ _ _ _ ->
                  Result.throw (Error.ImportOpenAlias dotDotRegion name)

            Nothing ->
              Result.throw (Error.ImportExposedTypeNotFound region home name (Map.keys types))

    Src.Operator region op ->
      case Map.lookup op binops of
        Just binop ->
          let
            !bs2 = Map.insert op (binopToBinop home op binop) bs
          in
          Result.ok (State vs ts cs bs2 qvs qts qcs)

        Nothing ->
          Result.throw (Error.ImportExposedBinopNotFound region home op (Map.keys binops))


-- Firmiana (ATTACH A1): the type is exposed by name, so `Name.member` reaches its members
exposeMembers :: T.Name -> Map.Map T.Name (Env.Exposed N.Name Can.Annotation) -> Env.Qualified N.Name Can.Annotation -> Env.Qualified N.Name Can.Annotation
exposeMembers name memberInfo qvs =
  case Map.lookup name memberInfo of
    Just ms -> addQualified (Members.exposedKey name) ms qvs
    Nothing -> qvs


checkForCtorMistake :: N.Name -> Map.Map T.Name (Env.Type, Env.Exposed N.Name Env.Ctor) -> [T.Name]
checkForCtorMistake givenName types =
    Map.foldr addMatches [] types
  where
    addMatches (_, exposedCtors) matches =
      Map.foldrWithKey addMatch matches exposedCtors

    addMatch ctorName info matches =
      if ctorName /= givenName
      then matches
      else
        case info of
          Env.Specific _ (Env.Ctor _ tipeName _ _ _) -> tipeName : matches
          Env.Specific _ (Env.RecordCtor _ _ _)      -> matches
          Env.Ambiguous _ _                          -> matches
