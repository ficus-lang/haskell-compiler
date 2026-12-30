{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Spec.Types
  ( sizedOfNode
  , shapeType
  , patClass
  , nodeType
  , classOfTy
  , customResult
  , resultTypeOf
  , classOfName
  , classOfT
  , rowFieldsT
  , rowTypesT
  , classOfM
  , boxed
  , mtypeOf
  , appClassOf
  , customTypeOf
  , floatLiteralAt
  , exprClass
  , ownFields
  , keyOfType
  , peelFun
  , typeArg
  )
  where


-- Firmiana.Mono.Spec: types of nodes, uses and patterns, and their value classes.


import Control.Monad.State.Strict (gets)
import qualified Data.List as List
import qualified Data.Map.Strict as Map
import qualified Firmiana.Mono.VDom as VDom
import qualified AST.Canonical as Can
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.WellKnown as WK
import Firmiana.Mono.Class
import Firmiana.Mono.Effects (effectClassOf)
import Firmiana.Mono.Erase (Reps, TypeRep(..))
import qualified Firmiana.Mono.Sized as Sized
import qualified Reporting.Annotation as A
import Type.Dump (Ctx(..), moduleChars, regionText)
import Type.Readout
import qualified Type.Recorder as Recorder

import Firmiana.Mono.Spec.Base (Env, S(..), SM, SEnv(..), report)



-- (SIZED) the sized type of a node, when it is one of the overlay's
sizedOfNode :: SEnv -> Recorder.Key -> SM (Maybe Sized.Sized)
sizedOfNode se key =
  case nodeType se key of
    Just t | Right (TyCon tid _) <- mtypeOf (seEnv se) t ->
      do  unions <- gets sUnions
          return (Sized.sizedEnabled unions tid)
    _ -> return Nothing


-- the member of the exact type `t` that the language needs, as a type
shapeType :: WK.Shape -> MType -> MType
shapeType shape t =
  case shape of
    WK.Binary -> TyFun t (TyFun t t)
    WK.Compare -> TyFun t (TyFun t (TyCon "elm/core:Basics.Order" []))
    WK.Equal -> TyFun t (TyFun t (TyCon "elm/core:Basics.Bool" []))
    WK.Unary -> TyFun t t
    WK.FromInt -> TyFun (TyCon "elm/core:Basics.Int" []) t
    WK.FromFloat -> TyFun (TyCon "elm/core:Basics.Float" []) t
    WK.Value -> t
    WK.Hash -> TyFun t (TyCon "elm/core:Basics.Int" [])
    WK.ToString -> TyFun t (TyCon "elm/core:String.String" [])
    WK.Step -> TyFun t (TyCon "elm/core:Maybe.Maybe" [t])
    WK.Enumerate -> TyCon "elm/core:List.List" [t]
    WK.Shift -> TyFun (TyCon "elm/core:Basics.Int" []) (TyFun t t)


patClass :: SEnv -> Can.Pattern -> SM Class
patClass se (A.At region p) =
  case nodeType se (Recorder.patKey region p) of
    Nothing -> report "internal: no type for a pattern" >> return CRef
    Just t -> classOfTy se t



-- TYPES AND CLASSES


-- the type of a node with its dead variables defaulted
nodeType :: SEnv -> Recorder.Key -> Maybe TType
nodeType se key =
  fmap (applyDefault (\n -> not (Map.member n (seEnv se)))) (Map.lookup key (_nodes (_typed (seCtx se))))


classOfTy :: SEnv -> TType -> SM Class
classOfTy se t =
  do  enums <- gets sEnums
      case unresolvedNumber (seEnv se) t of
        Just n -> report ("internal: the `number` variable " ++ n ++ " of a node in " ++ seDid se ++ " is not resolved (not defaulted to Int)")
        Nothing -> return ()
      return (classOfT enums (seEnv se) t)


-- | CLO-RET 2: a custom type as the id and the classes of its arguments (MDef's mdResType)
customResult :: SEnv -> TType -> SM (Maybe (String, [Class]))
customResult se t0 =
  do  enums <- gets sEnums
      let go t =
            case t of
              TCon h n args -> Just (moduleChars h ++ "." ++ N.toChars (T.nameToName n), map (classOfT enums (seEnv se)) args)
              TAlias _ _ _ real -> go real
              TVar n _ _ | Just (ByType (TyCon n' args)) <- Map.lookup n (seEnv se) -> Just (n', map (classOfM enums) args)
              _ -> Nothing
      return (go t0)


-- | the same for the type of the body of a clone
resultTypeOf :: SEnv -> Can.Expr -> SM (Maybe (String, [Class]))
resultTypeOf se (A.At region e) =
  maybe (return Nothing) (customResult se) (nodeType se (Recorder.exprKey region e))


-- (A3c) a `number` variable that is neither a variable of the clone (in the environment) nor defaulted (`applyDefault` makes a
-- dead one Int): its values could be Int or Float, so no representation can be chosen.  Every node type is defaulted, so this
-- is a path of the specializer that skipped the defaulting (F7 was one); the build stops with an internal error, never a crash
unresolvedNumber :: Env -> TType -> Maybe String
unresolvedNumber env t =
  case t of
    TVar n KNumber _ | not (Map.member n env) -> Just n
    TVar _ _ _ -> Nothing
    TCon _ _ args -> firstJust args
    TFun a b -> firstJust [a, b]
    TPair a b -> firstJust [a, b]
    TTriple a b c -> firstJust [a, b, c]
    TRecord fields _ -> firstJust (Map.elems fields)
    TAlias _ _ _ real -> unresolvedNumber env real
    _ -> Nothing
  where
    firstJust ts = case [ n | Just n <- map (unresolvedNumber env) ts ] of { n : _ -> Just n; [] -> Nothing }


classOfT :: Reps -> Env -> TType -> Class
classOfT enums env t =
  case t of
    TCon h n args ->
      let name = moduleChars h ++ "." ++ N.toChars (T.nameToName n)
      in classOfName enums name (map go args)
    TFun _ _ -> CRef
    TUnit -> CUnit
    TPair a b -> CStruct [boxed (go a), boxed (go b)]
    TTriple a b c -> CStruct [boxed (go a), boxed (go b), boxed (go c)]
    TRecord fields Nothing -> CStruct (map (boxed . go) (Map.elems fields))
    TRecord _ (Just _) -> maybe CRef (CStruct . map snd) (rowFieldsT enums env t)
    TVar n _ _ ->
      case Map.lookup n env of
        Just (ByClass c) -> c
        Just (ByType m) -> classOfM enums m
        Just (ByApp _) -> CRef
        Just (ByLayout fs) -> CStruct (map snd fs)
        Nothing -> CRef
    TAlias _ _ _ real -> go real
    TRef _ -> CRef
    TError -> CRef
  where
    go = classOfT enums env


-- all the fields of a record type with their (boxed) classes, in the order of N.Name (shorter names first, then by
-- characters; Elm's Map of fields) that is the order of the struct. An extensible record `{ a | x : Float }` is
-- completed from the layout that its row variable has in the key (ByLayout: the fields the variable stands for)
rowFieldsT :: Reps -> Env -> TType -> Maybe [(String, Class)]
rowFieldsT enums env t =
  case t of
    TRecord fs Nothing -> Just (own fs)
    TRecord fs (Just ext) ->
      case strip ext of
        TVar n _ _ | Just ls <- layoutOf n -> Just (List.sortOn (\(k, _) -> (length k, k)) (own fs ++ ls))
        TRecord fs2 e2 -> rowFieldsT enums env (TRecord (Map.union fs fs2) e2)
        _ -> Nothing
    TVar n _ _ | Just ls <- layoutOf n -> Just ls
    TAlias _ _ _ real -> rowFieldsT enums env real
    _ -> Nothing
  where
    layoutOf n =
      case Map.lookup n env of
        Just (ByLayout ls) -> Just ls
        Just (ByType (TyRecord ms)) -> Just [ (k, boxed (classOfM enums m)) | (k, m) <- ms ]       -- COMPAT-FIX2: a marked row
        _ -> Nothing
    own fs = [ (N.toChars k, boxed (classOfT enums env v)) | (k, v) <- Map.toList fs ]


-- the arguments' classes are only looked at for an erased type (ERASE-1)
classOfName :: Reps -> String -> [Class] -> Class
classOfName enums name args =
  case name of
    _ | Map.member ("sized:" ++ name) enums, Just s <- Sized.sizedOfTypeId name -> Sized.classOfSized s
    _ | Just c <- effectClassOf name -> c           -- E1: the platform kernel types (Firmiana.Mono.Effects)
    "elm/core:Basics.Int" -> CI64
    "elm/core:Basics.Float" -> CF64
    "elm/core:Char.Char" -> CU32
    "elm/core:Basics.Bool" -> CEnum
    "elm/core:String.String" -> CRef         -- declared as a one constructor type in elm/core, but a built-in
    "elm/core:List.List" -> CRef
    "elm/core:Elm.JsArray.JsArray" -> CRef   -- declared without constructors, a built-in (runtime/fmn_jsarray.h)
    "elm/json:Json.Encode.Value" -> CRef      -- declared with one constructor without fields: built-ins (runtime/fmn_json.h, fmn_bytes.h)
    "elm/json:Json.Decode.Decoder" -> CRef
    "elm/bytes:Bytes.Bytes" -> CRef
    _ | name `elem` VDom.vdomTypeNames -> CRef      -- DOM-a: declared with one constructor without fields: runtime/fmn_vdom.h
    "elm/regex:Regex.Regex" -> CRef            -- declared with one constructor without fields: the compiled program (runtime/fmn_regex.h)
    "elm/file:File.File" -> CRef               -- WEB-file: declared with one constructor without fields: runtime/fmn_file.h
    "author/project:FmnOverlayRegex.Caps" -> CRef
    _ ->
      case Map.lookup name enums of
        Just RepEnum -> CEnum
        Just (RepErased field) -> erasedClass enums args field
        _ -> CRef


-- | ERASE-1: the class of the field of an erased type, with the classes of the type's arguments at its parameters. Firmiana.Mono.Erase
-- marks only types for which this ends; a part of a record or tuple is not followed further than its own class.
erasedClass :: Reps -> [Class] -> MType -> Class
erasedClass enums args field =
  case field of
    TyCon ('#' : ds) [] | [(i, "")] <- reads ds, c : _ <- drop i args -> c
    TyCon n xs -> classOfName enums n (map go xs)
    TyFun _ _ -> CRef
    TyRecord fs -> CStruct [ boxed (go x) | (_, x) <- fs ]
    TyTuple xs -> CStruct (map (boxed . go) xs)
    TyUnit -> CUnit
  where
    go = erasedClass enums args


classOfM :: Reps -> MType -> Class
classOfM enums t =
  case t of
    TyCon n args -> classOfName enums n (map (classOfM enums) args)
    TyFun _ _ -> CRef
    TyRecord fs -> CStruct [ boxed (classOfM enums x) | (_, x) <- fs ]
    TyTuple xs -> CStruct (map (boxed . classOfM enums) xs)
    TyUnit -> CUnit


-- a struct that reaches an unconstrained variable is boxed (STAGE3-DESIGN section 0); so is a struct that is a
-- field of a struct, a field of a constructor or an element of a list: the layout of a type then does not
-- depend on the key, and the only places that convert are the variable positions (CGen `adapt`)
boxed :: Class -> Class
boxed c =
  case c of
    CStruct _ -> CRef
    _ -> c


mtypeOf :: Env -> TType -> Either String MType
mtypeOf env t =
  case t of
    TCon h n args -> TyCon (moduleChars h ++ "." ++ N.toChars (T.nameToName n)) <$> mapM go args
    TFun a b -> TyFun <$> go a <*> go b
    TUnit -> Right TyUnit
    TPair a b -> (\x y -> TyTuple [x, y]) <$> go a <*> go b
    TTriple a b c -> (\x y z -> TyTuple [x, y, z]) <$> go a <*> go b <*> go c
    TRecord fields Nothing -> TyRecord <$> mapM (\(k, v) -> (,) (N.toChars k) <$> go v) (Map.toList fields)
    TRecord _ (Just _) -> TyRecord <$> rowTypesT env t
    TVar n k _ ->
      case Map.lookup n env of
        Just (ByType m) -> Right m
        Just _ -> Left ("the variable " ++ n ++ " is used at an exact type but is keyed by class")
        Nothing | KNumber <- k -> Left ("internal: the `number` variable " ++ n ++ " is not resolved (not defaulted to Int)")
        Nothing -> Right (TyCon "ref" [])
    TAlias _ _ _ real -> go real
    TRef _ -> Right (TyCon "ref" [])
    TError -> Left "type error node"
  where
    go = mtypeOf env


-- | COMPAT-FIX2, case 4: the fields that a row or an extensible record stands for, with their exact types, in the order of `rowFieldsT`.
-- A row variable that is marked (Firmiana.Mono.Marks) is keyed by them (`ByType (TyRecord ..)`, Spec.Keys), so that `==` on a record
-- `{ r | id : String }` and on what holds one has its exact type. A row that nothing fixes stands for no field (RP6), as an empty layout does.
rowTypesT :: Env -> TType -> Either String [(String, MType)]
rowTypesT env t =
  case t of
    TRecord fs ext ->
      do  own <- mapM (\(k, v) -> (,) (N.toChars k) <$> mtypeOf env v) (Map.toList fs)
          more <- maybe (Right []) (rowTypesT env) ext
          return (List.sortOn (\(k, _) -> (length k, k)) (own ++ [ (k, m) | (k, m) <- more, k `notElem` map fst own ]))
    TVar n _ _ ->
      case Map.lookup n env of
        Just (ByType (TyRecord ms)) -> Right ms
        Just (ByLayout []) -> Right []
        Nothing -> Right []
        Just _ -> Left "an extensible record in an exact type, whose row is keyed by its layout"
    TAlias _ _ _ real -> rowTypesT env real
    TRef _ -> Right []
    _ -> Left "an extensible record of something that is no record"


appClassOf :: Reps -> Env -> TType -> AppClass
appClassOf enums env t =
  case t of
    TCon h n [e] | moduleChars h ++ "." ++ N.toChars (T.nameToName n) == "elm/core:List.List" -> AList (boxed (classOfT enums env e))
    TCon _ _ _ -> AStr
    TAlias _ _ _ real -> appClassOf enums env real
    TVar n _ _ ->
      case Map.lookup n env of
        Just (ByApp a) -> a
        Just (ByType (TyCon "elm/core:List.List" [e])) -> AList (boxed (classOfM enums e))
        _ -> AStr
    _ -> AStr


-- (ATTACH A3) the exact type of a node when it is a custom type that has well known members (`Money`), else Nothing
customTypeOf :: SEnv -> Recorder.Key -> SM (Maybe MType)
customTypeOf se key =
  case nodeType se key of
    Just t | Right m@(TyCon tid _) <- mtypeOf (seEnv se) t ->
      do  tops <- gets sTops
          return (if Map.member (tid ++ "$$fromInt") tops || Map.member (tid ++ "$$neg") tops then Just m else Nothing)
    _ -> return Nothing


-- (A3b) the type of a Float literal when it is not Float: Float32 (Left) or a custom type with `fromFloat` (Right)
floatLiteralAt :: SEnv -> Recorder.Key -> SM (Maybe (Either Sized.Sized MType))
floatLiteralAt se key =
  case nodeType se key of
    Just t | Right m@(TyCon tid _) <- mtypeOf (seEnv se) t ->
      do  tops <- gets sTops
          unions <- gets sUnions
          return $ case Sized.sizedEnabled unions tid of
            Just s | Sized.isFloat s -> Just (Left s)
            _ | Map.member (tid ++ "$$fromFloat") tops -> Just (Right m)
            _ -> Nothing
    _ -> return Nothing


-- the class of a node of the Canonical tree, from its recorded type
exprClass :: SEnv -> A.Region -> Can.Expr_ -> SM Class
exprClass se region e =
  case nodeType se (Recorder.exprKey region e) of
    Just t -> classOfTy se t
    Nothing -> report ("internal: no type for " ++ Recorder.exprKind e ++ " at " ++ regionText region) >> return CRef


-- (RP5) the fields an extensible record type writes (its own and those of record rows), not those of a row variable
ownFields :: TType -> Map.Map N.Name TType
ownFields t =
  case strip t of
    TRecord fs (Just ext) -> Map.union fs (ownFields ext)
    TRecord fs Nothing -> fs
    _ -> Map.empty


keyOfType :: SEnv -> Maybe TType -> SM Key
keyOfType se mt =
  case mtypeOf (seEnv se) (maybe TUnit id mt) of
    Right m -> return (Key [ByType m])
    Left why -> report ("cannot key an operator: " ++ why) >> return (Key [ByClass CRef])


-- the first n parameter types of a function type and what is left
peelFun :: Int -> TType -> Maybe ([TType], TType)
peelFun n t
  | n == 0 = Just ([], t)
  | otherwise =
      case t of
        TFun a b -> (\(as, r) -> (a : as, r)) <$> peelFun (n - 1) b
        TAlias _ _ _ real -> peelFun n real
        _ -> Nothing


-- | the one type argument of a type (`Cmd msg`), through aliases
typeArg :: TType -> Maybe TType
typeArg t =
  case t of
    TCon _ _ [a] -> Just a
    TAlias _ _ _ real -> typeArg real
    _ -> Nothing
