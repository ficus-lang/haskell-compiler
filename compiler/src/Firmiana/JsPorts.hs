{-# LANGUAGE PatternGuards #-}
{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
-- | Firmiana JS-c3 (docs/JS-VECTOR-DESIGN.md section 5): the port converters of the Firmiana payload types in a build to JavaScript.
-- Optimize.Port asks `payload` what a port type is and calls the kernels named here; Firmiana.JsOverlay adds the kernels to the rows of
-- the sized modules and of `Vector` (names that only the table defines, as JS-b's `fmnPortEncode` of Word64). Their JavaScript is
-- runtime/fmn_ports_fmn.js, one chunk emitted once (Generate.JavaScript), so a program without such a port is generated as before.
--
-- Outgoing: a Vector of a numeric kind gives a new typed array of the kind (`Int`, `Float`: Float64Array; `Word64`: BigUint64Array,
-- `Float32`, the sized integers: their own); every other Vector a plain Array of its encoded elements. A sized scalar is a JSON number.
-- Incoming: a Vector takes an Array or a typed array (always copied, each element checked by its scalar decoder; a typed array of
-- exactly the kind is sliced unchecked, except a Float64Array for `Vector Int`); the sized scalars have the range checks and texts of C (runtime/fmn_ports_fmn.h).
module Firmiana.JsPorts
  ( Payload(..)
  , payload
  , encodeName
  , decodeName
  , decoderName
  , vectorKernels
  , sizedKernels
  )
  where


import qualified AST.Canonical as Can
import qualified AST.Members as Members
import qualified AST.Prim.Name as N
import qualified AST.Prim.TypeName as T
import qualified AST.Utils.Type as Type
import qualified Elm.ModuleName as ModuleName
import qualified Firmiana.JsVector as JsVector
import Firmiana.Mono.Embed (embedFiles)
import qualified String as S



-- | a Firmiana payload type of a port
data Payload
  = SizedInt          -- ^ Int8 .. Word32: encoded by Json.Encode.int, decoded by the module's `fmnPortDecoder`
  | Float32           -- ^ encoded by Json.Encode.float, decoded by `fmnPortDecoder`
  | Vector (Maybe String) Can.Type   -- ^ the typed kind (Nothing: `any`) and the element type


payload :: ModuleName.Canonical -> T.Name -> [Can.Type] -> Maybe Payload
payload home name args =
  case (Members.typeId home name, args) of
    (tid, [arg]) | tid == "author/project:Vector.Vector" -> Just (Vector (kindOf arg) arg)
    ("author/project:Float32.Float32", []) -> Just Float32
    (tid, []) | tid `elem` [ sizedId m | (m, _, _, _) <- sizedInts ] -> Just SizedInt
    _ -> Nothing


-- | the typed kind of an element type (as Firmiana.JsVecElab.kindOf): Int and Float f64, the sized types their own
kindOf :: Can.Type -> Maybe String
kindOf t =
  case t of
    Can.TAlias _ _ args alias -> kindOf (Type.dealias args alias)
    Can.TType home name []
      | home == ModuleName.basics, name == T.int || name == T.float -> Just "f64"
      | otherwise -> lookup (Members.typeId home name) [ (sizedId m, kd) | (m, kd) <- sizedKinds ]
    _ -> Nothing


sizedId :: String -> String
sizedId m =
  "author/project:" ++ m ++ "." ++ m


-- | the sized integers up to 32 bits: module, kind, range and C's text
sizedInts :: [(String, Integer, Integer, String)]
sizedInts =
  [ ("Int8", -128, 127, "an INT8 (a whole number from -128 to 127)")
  , ("Int16", -32768, 32767, "an INT16 (a whole number from -32768 to 32767)")
  , ("Int32", -2147483648, 2147483647, "an INT32 (a whole number from -2147483648 to 2147483647)")
  , ("Word8", 0, 255, "a WORD8 (a whole number from 0 to 255)")
  , ("Word16", 0, 65535, "a WORD16 (a whole number from 0 to 65535)")
  , ("Word32", 0, 4294967295, "a WORD32 (a whole number from 0 to 4294967295)")
  ]


sizedKinds :: [(String, String)]
sizedKinds =
  [ ("Int8", "i8"), ("Int16", "i16"), ("Int32", "i32"), ("Word8", "u8"), ("Word16", "u16"), ("Word32", "u32")
  , ("Word64", "u64"), ("Float32", "f32") ]



-- NAMES (definitions of the overlay modules that only Firmiana.JsOverlay defines)


-- | Vector: the encoder of a kind (a function of the vector; `any` takes the element encoder first)
encodeName :: Maybe String -> N.Name
encodeName kd =
  N.fromString (S.fromChars ("fmnPortEncode_" ++ maybe "any" id kd))


-- | Vector: the decoder of a kind and element type, applied to the element decoder. `Int` and `Float` share the kind f64, but only
-- `Float` takes a Float64Array unchecked: a `Vector Int` checks each element as Elm's Int decoder does (`f64int`)
decodeName :: Maybe String -> Can.Type -> N.Name
decodeName kd arg =
  N.fromString (S.fromChars ("fmnPortDecode_" ++ maybe "any" id kd ++ (if kd == Just "f64" && isInt arg then "int" else "")))


isInt :: Can.Type -> Bool
isInt t =
  case t of
    Can.TAlias _ _ args alias -> isInt (Type.dealias args alias)
    Can.TType home name [] -> home == ModuleName.basics && name == T.int
    _ -> False


-- | a sized module's decoder (a Decoder value)
decoderName :: N.Name
decoderName =
  N.fromString (S.fromChars "fmnPortDecoder")



-- KERNELS


portsChunk :: JsVector.Chunk
portsChunk =
  ( "fmn_ports_fmn.js"
  , portsJs
  , [ ("elm/core", "Result", "Ok"), ("elm/core", "Result", "Err"), ("elm/core", "Result", "isOk")
    , ("elm/json", "Json.Decode", "Index") ]
  )


portsJs :: String
portsJs =
  $(embedFiles [ "runtime/fmn_ports_fmn.js" ])


-- | the rows of the Vector module: name, chunks, expression
vectorKernels :: [(String, [JsVector.Chunk], String)]
vectorKernels =
  concat
    [ [ ("fmnPortEncode_" ++ kd, [JsVector.kindChunk kd, portsChunk], "_FmnPort_vecOut(" ++ ty ++ ")")
      , ("fmnPortDecode_" ++ kd, [JsVector.kindChunk kd, portsChunk], "_FmnPort_vecIn(_FmnVec_" ++ kd ++ ", " ++ ty ++ ", " ++ raw kd ++ ")") ]
    | (kd, ty) <- JsVector.kinds ]
  ++ [ ("fmnPortDecode_f64int", [JsVector.kindChunk "f64", portsChunk], "_FmnPort_vecIn(_FmnVec_f64, null, " ++ raw "f64int" ++ ")")
     , ("fmnPortEncode_any", [portsChunk], "_FmnPort_vecOutAny")
     , ("fmnPortDecode_any", [portsChunk], "_FmnPort_vecIn(_FmnVec_any, null, 'an ARRAY')") ]


-- | C's text for a non-array where a numeric Vector is expected (runtime/fmn_ports.h fmn_pd_explain, fmn_el_name), a JS string
raw :: String -> String
raw kd =
  "'a raw vector of " ++ name ++ " elements or an ARRAY'"
  where
    name =
      maybe (error ("Firmiana.JsPorts: no kind " ++ kd)) id $ lookup kd
        [ ("f64int", "INT"), ("f64", "FLOAT"), ("f32", "FLOAT32"), ("i8", "INT8"), ("i16", "INT16"), ("i32", "INT32")
        , ("u8", "WORD8"), ("u16", "WORD16"), ("u32", "WORD32"), ("u64", "WORD64") ]


-- | the decoder row of a sized module (Int8 .. Word64, Float32), if it has one
sizedKernels :: String -> [(String, [JsVector.Chunk], String)]
sizedKernels m =
  case m of
    "Word64" -> [ ("fmnPortDecoder", [portsChunk], "_FmnPort_word64") ]
    "Float32" -> [ ("fmnPortDecoder", [portsChunk], "_FmnPort_float32") ]
    _ ->
      [ ("fmnPortDecoder", [portsChunk], "_FmnPort_sized(" ++ show lo ++ ", " ++ show hi ++ ", '" ++ what ++ "')")
      | (m', lo, hi, what) <- sizedInts, m' == m ]
