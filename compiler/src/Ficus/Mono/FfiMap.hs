{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.FfiMap
  ( Elem(..)
  , Arg(..)
  , Res1(..)
  , Res(..)
  , Sig(..)
  , signature
  , plain
  , prototype
  , elemOf
  , isWide
  , stageText
  , callArgs
  , res1C
  , outInit
  , res1Value
  , needsSet
  )
  where


-- Ficus (FFI-b, docs/FFI-DESIGN.md FFI-D2, FFI-D3): the full mapping of a pure extern's type to its C ABI, for the types FFI-a did
-- not take: `Vector T` arguments (borrowed `const T *data, size_t len` views) and results (built by `fic_ffi_vector_alloc`), tuple
-- results (`void` return, out pointers appended) and `Maybe a` results (`int` return, 0 = Just, an out pointer for `a`). A
-- signature of scalars and Strings only is `plain` and keeps FFI-a's text (Ficus.Mono.Extern), so the C of FFI-a programs does not
-- change. The element kinds of vectors are E3's raw vector kinds (Ficus.Mono.PortFic.vectorElem, rawElem: `enum fic_el`); the C
-- loops that narrow and widen are in runtime/fic_ffi_vec.h (the twins of E3's in runtime/fic_ports_fic.h, which only programs with
-- ports contain). The statements around the call (staging, out variables, the Just cell) are written by Ficus.Mono.CGen
-- (externCallB) from the texts here.


import qualified Data.List as List

import Ficus.Mono.Class (MType(..))
import Ficus.Mono.Extern (FfiType(..), classify, display, scalarC, argC, argText, resultText, protoMarker)
import qualified Ficus.Mono.PortFic as PortFic


-- | an element kind of a Vector that crosses: its `enum fic_el` number and its C type
data Elem = Elem { elKind :: Int, elC :: String }
  deriving (Eq, Show)


data Arg = AScalar FfiType | AVector Elem
  deriving (Eq, Show)


-- | one result value
data Res1 = RScalar FfiType | RVector Elem
  deriving (Eq, Show)


data Res = ROne Res1 | RTuple [Res1] | RMaybe Res1
  deriving (Eq, Show)


data Sig = Sig [Arg] Res
  deriving (Eq, Show)


-- | the element kind of a Vector element type, when it crosses (a fixed width number)
elemOf :: MType -> Maybe Elem
elemOf e =
  do  k <- PortFic.rawElem e
      case k of
        "FIC_EL_I8" -> Just (Elem 0 "int8_t")
        "FIC_EL_I16" -> Just (Elem 1 "int16_t")
        "FIC_EL_I32" -> Just (Elem 2 "int32_t")
        "FIC_EL_I64" -> Just (Elem 3 "int64_t")
        "FIC_EL_U8" -> Just (Elem 4 "uint8_t")
        "FIC_EL_U16" -> Just (Elem 5 "uint16_t")
        "FIC_EL_U32" -> Just (Elem 6 "uint32_t")
        "FIC_EL_U64" -> Just (Elem 7 "uint64_t")
        "FIC_EL_F32" -> Just (Elem 8 "float")
        "FIC_EL_F64" -> Just (Elem 9 "double")
        _ -> Nothing


-- | 8 bytes per element: the Vector's own data is the view (zero copy before G30 too)
isWide :: Elem -> Bool
isWide e = elKind e `elem` [3, 7, 9]


-- | the argument and result types of an extern at its (monomorphic) type, or why it cannot cross the FFI
signature :: String -> MType -> Either String Sig
signature what t =
  let (args, res) = peel t
  in
  if null args
    then Left (what ++ " has no arguments: an extern is a C function of at least one argument (constants from C are not supported)")
    else Sig <$> mapM argOf args <*> resOf res
  where
    peel (TyFun a b) = let (as, r) = peel b in (a : as, r)
    peel x = ([], x)

    refuse bad why = Left (what ++ ": the type `" ++ display bad ++ "` cannot cross the C FFI" ++ why)

    general =
      ". An extern takes Int, Float, Bool, Char, String, Bytes, the sized integers (Int8 .. Word64), Float32 and a Vector of those numbers,"
      ++ " and returns one of them, a tuple of two or three of them, or a Maybe of one; a record, a list, a custom type, Json.Value, ()"
      ++ " or a function goes through an opaque handle type (`extern type`, not implemented yet) or a port"

    argOf a =
      case a of
        TyCon "elm/core:Maybe.Maybe" [_] ->
          refuse a " as an argument: a Maybe is only a result (pass a Bool and a value, or declare one extern per case)"
        TyTuple _ -> refuse a " as an argument: a tuple is only a result (pass its parts as separate arguments)"
        _ -> case one a of { Just (RScalar x) -> Right (AScalar x); Just (RVector e) -> Right (AVector e); Nothing -> refuseOne a }

    resOf r =
      case r of
        TyTuple xs | length xs `elem` [2, 3] -> RTuple <$> mapM inner xs
        TyCon "elm/core:Maybe.Maybe" [x] -> RMaybe <$> inner x
        _ -> maybe (refuseOne r) (Right . ROne) (one r)

    inner x =
      case x of
        TyTuple _ -> nested x
        TyCon "elm/core:Maybe.Maybe" [_] -> nested x
        _ -> maybe (refuseOne x) Right (one x)

    nested x =
      refuse x (" inside a tuple or Maybe result: a result tuple holds two or three single values and a Maybe one (Int, Float, Bool,"
        ++ " Char, String, a sized integer, Float32, a Vector of numbers); nested tuples and Maybes are refused")

    refuseOne x =
      case PortFic.vectorElem x of
        Just _ ->
          refuse x (": only a Vector of fixed width numbers (Int, Float, Int8 .. Word64, Float32) crosses as a C array; other"
                    ++ " Vectors go through a port or an opaque handle")
        Nothing -> refuse x general

    one x =
      case classify x of
        Just f -> Just (RScalar f)
        Nothing -> RVector <$> (PortFic.vectorElem x >>= elemOf)


-- | FFI-a's shape (scalars and Strings, one result): FFI-a's text is kept for it
plain :: Sig -> Maybe ([FfiType], FfiType)
plain (Sig args res) =
  case res of
    ROne (RScalar r) -> (\as -> (as, r)) <$> mapM (\a -> case a of { AScalar f -> Just f; AVector _ -> Nothing }) args
    _ -> Nothing


-- | the C prototype of the symbol (not for a plain signature: Ficus.Mono.Extern.prototype)
prototype :: String -> Sig -> String
prototype sym (Sig args res) =
  let ins = concatMap argProto args
      (ret, outs) =
        case res of
          ROne r -> (res1C r, [])
          RTuple rs -> ("void", map ((++ " *") . res1C) rs)
          RMaybe r -> ("int", [res1C r ++ " *"])
  in "extern " ++ ret ++ " " ++ sym ++ "(" ++ List.intercalate ", " (ins ++ outs) ++ "); " ++ protoMarker
  where
    argProto a = case a of { AScalar f -> argC f; AVector e -> ["const " ++ elC e ++ " *", "size_t"] }


-- | the C type of one result value as the shim gives it
res1C :: Res1 -> String
res1C r =
  case r of
    RScalar FString -> "fic_ref"
    RScalar f -> scalarC f
    RVector _ -> "fic_ref"


-- | the statement that makes the staging buffer of a narrow Vector argument (in the variable s), or Nothing
stageText :: Arg -> String -> String -> Maybe String
stageText a v s =
  case a of
    AVector e | not (isWide e) -> Just ("void *" ++ s ++ " = fic_ffi_vector_stage(" ++ v ++ ", " ++ show (elKind e) ++ ");")
    _ -> Nothing


-- | the C arguments of the call: each argument atom, with its staging buffer when it has one
callArgs :: [Arg] -> [String] -> [Maybe String] -> [String]
callArgs args vals stages =
  concat (zipWith3 one args vals stages)
  where
    one a v st =
      case a of
        AScalar f -> argText f v
        AVector e ->
          [ "(const " ++ elC e ++ " *)" ++ maybe ("(const void *)FIC_VECTOR(" ++ v ++ ")->data") id st
          , "(size_t)FIC_VECTOR(" ++ v ++ ")->len" ]


-- | the initial value of an out variable
outInit :: Res1 -> String
outInit r = case r of { RScalar FString -> "NULL"; RScalar FBytes -> "NULL"; RScalar _ -> "0"; RVector _ -> "NULL" }


-- | the out value must be set by the shim (a String or a Vector): its message when it is not
needsSet :: String -> Res1 -> Maybe String
needsSet sym r =
  case r of
    RScalar FString -> Just (sym ++ ": the shim did not set its String result")
    RScalar FBytes -> Just (sym ++ ": the shim did not set its Bytes result")
    RVector _ -> Just (sym ++ ": the shim did not set its Vector result")
    _ -> Nothing


-- | the slot value of one result value c (a variable); a Vector is finished (fic_ffi_vector_finish: owned, widened, checked)
res1Value :: String -> Res1 -> String -> String
res1Value sym r c =
  case r of
    RScalar f -> resultText f c
    RVector e -> "fic_ffi_vector_finish(" ++ c ++ ", " ++ show (elKind e) ++ ", \"" ++ sym ++ "\")"
