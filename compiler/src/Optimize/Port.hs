{-# LANGUAGE PatternGuards #-}
{-# LANGUAGE QuasiQuotes, TemplateHaskell #-}
-- Firmiana (JS-b): every function takes `js`, True in a build to JavaScript (Compile.compileJs), where a `Word64` payload has converters
-- of its own (Canonicalize.FmnPayload lets it through there); False keeps Elm's converters exactly. (JS-c3) So do the sized types and
-- Vector (Firmiana.JsPorts).
module Optimize.Port
  ( toEncoder
  , toFlagsDecoder
  , toDecoder
  )
  where


import Prelude hiding (maybe, null)
import Control.Monad (foldM)
import qualified Data.Map as Map

import qualified Crash

import qualified AST.Canonical as Can
import qualified Canonicalize.FmnPayload as FmnPayload
import qualified Firmiana.JsPorts as JsPorts
import qualified AST.Optimized as Opt
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Utils.Type as Type
import qualified Data.Index as Index
import qualified Elm.ModuleName as ModuleName
import qualified Elm.String as ES
import qualified Optimize.Names as Names



-- ENCODE


toEncoder :: Bool -> Can.Type -> Names.Tracker Opt.Expr
toEncoder js tipe =
  case tipe of
    Can.TAlias _ _ args alias ->
      (toEncoder js) (Type.dealias args alias)

    Can.TLambda _ _ ->
      $(Crash.crash 'toEncoder) "function"

    Can.TVar _ ->
      $(Crash.crash 'toEncoder) "type variable"

    Can.TUnit ->
      Opt.Function [dollar] <$> encode [N.ascii|null|]

    Can.TPair a b ->
      (encodePair js) a b

    Can.TTriple a b c ->
      (encodeTriple js) a b c

    -- Firmiana (JS-b, E3 D5): a `Word64` (a BigInt) of a build to JavaScript: a JSON number, exact up to 2^53, an error above it
    Can.TType home name []
      | js, FmnPayload.isWord64 home name ->
          do  portEncode <- Names.registerGlobal home FmnPayload.word64PortEncode
              float <- encode [N.ascii|float|]
              return (Opt.Call portEncode [ float ])

    -- Firmiana (JS-c3): the sized scalars and Vector of a build to JavaScript (Firmiana.JsPorts)
    Can.TType home name args
      | js, Just p <- JsPorts.payload home name args ->
          case p of
            JsPorts.SizedInt -> encode [N.ascii|int|]
            JsPorts.Float32 -> encode [N.ascii|float|]
            JsPorts.Vector kd@(Just _) _ -> Names.registerGlobal home (JsPorts.encodeName kd)
            JsPorts.Vector Nothing arg ->
              do  vecEncode <- Names.registerGlobal home (JsPorts.encodeName Nothing)
                  encoder <- (toEncoder js) arg
                  return (Opt.Call vecEncode [ encoder ])

    Can.TType home name args
      | Just t <- FmnPayload.elmLike home name args ->      -- Firmiana (E3c): never run (a build to C), only kept total
          (toEncoder js) t

    Can.TType _ name args ->
      case args of
        []
          | name == T.float  -> encode [N.ascii|float|]
          | name == T.int    -> encode [N.ascii|int|]
          | name == T.bool   -> encode [N.ascii|bool|]
          | name == T.string -> encode [N.ascii|string|]
          | name == T.value  -> Names.registerGlobal ModuleName.basics N.identity

        [arg]
          | name == T.maybe -> (encodeMaybe js) arg
          | name == T.list  -> (encodeList js) arg
          | name == T.array -> (encodeArray js) arg

        _ ->
          $(Crash.crash 'toEncoder) "bad custom type"

    Can.TRecord _ (Just _) ->
      $(Crash.crash 'toEncoder) "bad record"

    Can.TRecord fields Nothing ->
      let
        encodeField (name, Can.FieldType _ fieldType) =
          do  encoder <- (toEncoder js) fieldType
              let value = Opt.Call encoder [Opt.Access (Opt.VarLocal dollar) name]
              return $ Opt.Pair (Opt.Str (ES.fromName name)) value
      in
      do  object <- encode [N.ascii|object|]
          keyValuePairs <- traverse encodeField (Map.toList fields)
          Names.registerFieldDict fields $
            Opt.Function [dollar] (Opt.Call object [Opt.List keyValuePairs])



-- ENCODE HELPERS


encodeMaybe :: Bool -> Can.Type -> Names.Tracker Opt.Expr
encodeMaybe js tipe =
  do  null <- encode [N.ascii|null|]
      encoder <- (toEncoder js) tipe
      destruct <- Names.registerGlobal ModuleName.maybe [N.ascii|destruct|]
      return $ Opt.Function [dollar] $
        Opt.Call destruct [ null, encoder, Opt.VarLocal dollar ]


encodeList :: Bool -> Can.Type -> Names.Tracker Opt.Expr
encodeList js tipe =
  do  list <- encode [N.ascii|list|]
      encoder <- (toEncoder js) tipe
      return $ Opt.Call list [ encoder ]


encodeArray :: Bool -> Can.Type -> Names.Tracker Opt.Expr
encodeArray js tipe =
  do  array <- encode [N.ascii|array|]
      encoder <- (toEncoder js) tipe
      return $ Opt.Call array [ encoder ]


encodePair :: Bool -> Can.Type -> Can.Type -> Names.Tracker Opt.Expr
encodePair js a b =
  let
    let_ arg index body =
      Opt.Destruct (Opt.Destructor arg (Opt.Index index (Opt.Root dollar))) body

    encodeArg arg tipe =
      do  encoder <- (toEncoder js) tipe
          return $ Opt.Call encoder [ Opt.VarLocal arg ]
  in
  do  list <- encode [N.ascii|list|]
      identity <- Names.registerGlobal ModuleName.basics N.identity
      arg1 <- encodeArg N.a a
      arg2 <- encodeArg N.b b
      return $ Opt.Function [dollar] $
        let_ N.a Index.first $
        let_ N.b Index.second $
          Opt.Call list [ identity, Opt.List [ arg1, arg2 ] ]


encodeTriple :: Bool -> Can.Type -> Can.Type -> Can.Type -> Names.Tracker Opt.Expr
encodeTriple js a b c =
  let
    let_ arg index body =
      Opt.Destruct (Opt.Destructor arg (Opt.Index index (Opt.Root dollar))) body

    encodeArg arg tipe =
      do  encoder <- (toEncoder js) tipe
          return $ Opt.Call encoder [ Opt.VarLocal arg ]
  in
  do  list <- encode [N.ascii|list|]
      identity <- Names.registerGlobal ModuleName.basics N.identity
      arg1 <- encodeArg N.a a
      arg2 <- encodeArg N.b b
      arg3 <- encodeArg N.c c
      return $ Opt.Function [dollar] $
        let_ N.a Index.first $
        let_ N.b Index.second $
        let_ N.c Index.third $
          Opt.Call list [ identity, Opt.List [ arg1, arg2, arg3 ] ]


dollar :: N.Name
dollar = [N.ascii|$|]



-- FLAGS DECODER


toFlagsDecoder :: Bool -> Can.Type -> Names.Tracker Opt.Expr
toFlagsDecoder js tipe =
  case tipe of
    Can.TUnit ->
      do  succeed <- decode [N.ascii|succeed|]
          return $ Opt.Call succeed [ Opt.Unit ]

    _ ->
      (toDecoder js) tipe



-- DECODE


toDecoder :: Bool -> Can.Type -> Names.Tracker Opt.Expr
toDecoder js tipe =
  case tipe of
    Can.TLambda _ _ ->
      $(Crash.crash 'toDecoder) "functions should not be allowed through input ports"

    Can.TVar _ ->
      $(Crash.crash 'toDecoder) "type variables should not be allowed through input ports"

    Can.TAlias _ _ args alias ->
      (toDecoder js) (Type.dealias args alias)

    Can.TUnit ->
      decodeUnit

    Can.TPair a b ->
      (decodePair js) a b

    Can.TTriple a b c ->
      (decodeTriple js) a b c

    -- Firmiana (JS-b, E3 D5): a whole number from 0 to 2^53, else the failure C gives ("Expecting a WORD64 ..."); (JS-c3) or a BigInt
    -- from 0 to 2^64 - 1 (Firmiana.JsPorts)
    Can.TType home name []
      | js, FmnPayload.isWord64 home name ->
          Names.registerGlobal home JsPorts.decoderName

    -- Firmiana (JS-c3): the sized scalars and Vector of a build to JavaScript (Firmiana.JsPorts)
    Can.TType home name args
      | js, Just p <- JsPorts.payload home name args ->
          case p of
            JsPorts.Vector kd arg ->
              do  vecDecode <- Names.registerGlobal home (JsPorts.decodeName kd arg)
                  decoder <- (toDecoder js) arg
                  return (Opt.Call vecDecode [ decoder ])
            _ -> Names.registerGlobal home JsPorts.decoderName

    Can.TType home name args
      | Just t <- FmnPayload.elmLike home name args ->      -- Firmiana (E3c): never run (a build to C), only kept total
          (toDecoder js) t

    Can.TType _ name args ->
      case args of
        []
          | name == T.float  -> decode [N.ascii|float|]
          | name == T.int    -> decode [N.ascii|int|]
          | name == T.bool   -> decode [N.ascii|bool|]
          | name == T.string -> decode [N.ascii|string|]
          | name == T.value  -> decode [N.ascii|value|]

        [arg]
          | name == T.maybe -> (decodeMaybe js) arg
          | name == T.list  -> (decodeList js) arg
          | name == T.array -> (decodeArray js) arg

        _ ->
          $(Crash.crash 'toDecoder) "bad type"

    Can.TRecord _ (Just _) ->
      $(Crash.crash 'toDecoder) "bad record"

    Can.TRecord fields Nothing ->
      (decodeRecord js) fields



-- DECODE MAYBE


decodeMaybe :: Bool -> Can.Type -> Names.Tracker Opt.Expr
decodeMaybe js tipe =
  do  nothing <- Names.registerGlobal ModuleName.maybe [N.ascii|Nothing|]
      just    <- Names.registerGlobal ModuleName.maybe [N.ascii|Just|]

      oneOf <- decode [N.ascii|oneOf|]
      null  <- decode [N.ascii|null|]
      map_  <- decode [N.ascii|map|]

      subDecoder <- (toDecoder js) tipe

      return $
        Opt.Call oneOf
          [ Opt.List
              [ Opt.Call null [ nothing ]
              , Opt.Call map_ [ just, subDecoder ]
              ]
          ]


-- DECODE LIST


decodeList :: Bool -> Can.Type -> Names.Tracker Opt.Expr
decodeList js tipe =
  do  list <- decode [N.ascii|list|]
      decoder <- (toDecoder js) tipe
      return $ Opt.Call list [ decoder ]



-- DECODE ARRAY


decodeArray :: Bool -> Can.Type -> Names.Tracker Opt.Expr
decodeArray js tipe =
  do  array <- decode [N.ascii|array|]
      decoder <- (toDecoder js) tipe
      return $ Opt.Call array [ decoder ]



-- DECODE TUPLES


decodeUnit :: Names.Tracker Opt.Expr
decodeUnit =
  do  null <- decode [N.ascii|null|]
      return (Opt.Call null [ Opt.Unit ])


decodePair :: Bool -> Can.Type -> Can.Type -> Names.Tracker Opt.Expr
decodePair js a b =
  do  succeed <- decode [N.ascii|succeed|]
      (indexAndThen js) 0 a =<<
        (indexAndThen js) 1 b (Opt.Call succeed [Opt.Pair (toLocal 0) (toLocal 1)])


decodeTriple :: Bool -> Can.Type -> Can.Type -> Can.Type -> Names.Tracker Opt.Expr
decodeTriple js a b c =
  do  succeed <- decode [N.ascii|succeed|]
      (indexAndThen js) 0 a =<<
        (indexAndThen js) 1 b =<<
          (indexAndThen js) 2 c (Opt.Call succeed [Opt.Triple (toLocal 0) (toLocal 1) (toLocal 2)])


toLocal :: Int -> Opt.Expr
toLocal index =
  Opt.VarLocal (Names.fromVarIndex index)


indexAndThen :: Bool -> Int -> Can.Type -> Opt.Expr -> Names.Tracker Opt.Expr
indexAndThen js i tipe decoder =
  do  andThen <- decode [N.ascii|andThen|]
      index <- decode [N.ascii|index|]
      typeDecoder <- (toDecoder js) tipe
      return $
        Opt.Call andThen
          [ Opt.Function [Names.fromVarIndex i] decoder
          , Opt.Call index [ Opt.Int i, typeDecoder ]
          ]



-- DECODE RECORDS


decodeRecord :: Bool -> Map.Map N.Name Can.FieldType -> Names.Tracker Opt.Expr
decodeRecord js fields =
  let
    toFieldExpr name _ =
      Opt.VarLocal name

    record =
      Opt.Record (Map.mapWithKey toFieldExpr fields)
  in
    do  succeed <- decode [N.ascii|succeed|]
        foldM (fieldAndThen js) (Opt.Call succeed [record]) =<<
          Names.registerFieldDict fields (Map.toList fields)


fieldAndThen :: Bool -> Opt.Expr -> (N.Name, Can.FieldType) -> Names.Tracker Opt.Expr
fieldAndThen js decoder (key, Can.FieldType _ tipe) =
  do  andThen <- decode [N.ascii|andThen|]
      field <- decode [N.ascii|field|]
      typeDecoder <- (toDecoder js) tipe
      return $
        Opt.Call andThen
          [ Opt.Function [key] decoder
          , Opt.Call field [ Opt.Str (ES.fromName key), typeDecoder ]
          ]



-- GLOBALS HELPERS


encode :: N.Name -> Names.Tracker Opt.Expr
encode name =
  Names.registerGlobal ModuleName.jsonEncode name


decode :: N.Name -> Names.Tracker Opt.Expr
decode name =
  Names.registerGlobal ModuleName.jsonDecode name
