{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Extern
  ( FfiType(..)
  , signature
  , isPolymorphic
  , canSymbol
  , prototype
  , callText
  , protoMarker
  , userExterns
  , argC
  , argText
  , resultText
  , display
  , classify
  , scalarC
  )
  where


-- Firmiana (FFI-a1, docs/FFI-DESIGN.md FFI-D2, FFI-D3): the C side of a call of a pure `extern`.
--
-- The compiler writes the C prototype from the Firmiana type (no user header is included). An argument is passed in its natural C
-- width (the call site narrows the 8 byte slot); a String is two arguments, `const char *` and `size_t`, borrowed for the call. A
-- result is widened to the slot; a Bool result is normalized (any non zero is True), a Char result is repaired (a surrogate or a
-- value above U+10FFFF is U+FFFD), and a String result is the owned string a shim built with `fmn_ffi_string` (it copies and
-- repairs the bytes). Every argument is borrowed (Firmiana.Mono.Kernel.kernelSig gives the letters), so the Rc pass adds no count
-- for a call and C must not keep or write argument data.


import qualified Data.List as List
import qualified Data.Map as Map

import qualified AST.Canonical as Can
import qualified AST.Extern as Extern
import qualified Reporting.Annotation as A
import Firmiana.Mono.Class (MType(..))
import qualified Firmiana.Mono.Sized as Sized


data FfiType
  = FInt
  | FFloat
  | FBool
  | FChar
  | FString
  | FBytes                -- ^ IO-d: elm/bytes `Bytes` (FFI-D2's Bytes row: runtime/fmn_ffi_bytes.h)
  | FSized Sized.Sized
  deriving (Eq, Show)


-- | the argument and result types of an extern at its (monomorphic) type, or why it cannot cross the FFI
signature :: String -> MType -> Either String ([FfiType], FfiType)
signature what t =
  let (args, res) = peel t
  in
  if null args
    then Left (what ++ " has no arguments: an extern is a C function of at least one argument (constants from C are not supported)")
    else
      case (mapM classify args, classify res) of
        (Just as, Just r) -> Right (as, r)
        _ ->
          let bad = case [ x | x <- args ++ [res], classify x == Nothing ] of { x : _ -> x; [] -> res }
          in Left (what ++ ": the type `" ++ display bad ++ "` cannot cross the C FFI. An extern takes and returns Int, Float, Bool, Char,"
                   ++ " String, Bytes, the sized integers (Int8 .. Word64) and Float32; a record, a tuple, a list, a custom type or a function"
                   ++ " goes through an opaque handle type (`extern type`, not implemented yet) or a port")
  where
    peel (TyFun a b) = let (as, r) = peel b in (a : as, r)
    peel x = ([], x)


classify :: MType -> Maybe FfiType
classify t =
  case t of
    TyCon "elm/core:Basics.Int" [] -> Just FInt
    TyCon "elm/core:Basics.Float" [] -> Just FFloat
    TyCon "elm/core:Basics.Bool" [] -> Just FBool
    TyCon "elm/core:Char.Char" [] -> Just FChar
    TyCon "elm/core:String.String" [] -> Just FString
    TyCon "elm/bytes:Bytes.Bytes" [] -> Just FBytes
    TyCon tid [] | Just s <- Sized.sizedOfTypeId tid -> Just (FSized s)
    _ -> Nothing


display :: MType -> String
display t =
  case t of
    TyCon n [] -> short n
    TyCon n args -> unwords (short n : map atom args)
    TyFun a b -> atom a ++ " -> " ++ display b
    TyRecord fs -> "{ " ++ List.intercalate ", " [ f ++ " : " ++ display x | (f, x) <- fs ] ++ " }"
    TyTuple xs -> "( " ++ List.intercalate ", " (map display xs) ++ " )"
    TyUnit -> "()"
  where
    -- `elm/core:List.List` is shown as `List`
    short n = reverse (takeWhile (/= '.') (reverse n))
    atom x =
      case x of
        TyCon _ (_ : _) -> "(" ++ display x ++ ")"
        TyFun _ _ -> "(" ++ display x ++ ")"
        _ -> display x


-- | the C symbol of a canonical definition that is an extern
canSymbol :: Can.Def -> Maybe String
canSymbol def =
  case def of
    Can.TypedDef _ _ [] (A.At _ (Can.VarKernel home n)) _ -> Extern.symbolOf home n
    Can.Def _ [] (A.At _ (Can.VarKernel home n)) -> Extern.symbolOf home n
    _ -> Nothing


-- | the extern's definition has type variables (an extern has one monomorphic type)
isPolymorphic :: Can.Def -> Bool
isPolymorphic def =
  case def of
    Can.TypedDef _ freeVars _ _ _ -> not (Map.null freeVars)
    Can.Def _ _ _ -> True


-- | the comment at the end of every prototype: the generator includes the FFI runtime (runtime/fmn_ffi_impl.h) when it is present
protoMarker :: String
protoMarker = "/* fmn_ffi_ extern */"


-- | FFI-b: the program declares an extern (pure or task) of a user's C symbol: the generator then also includes
-- runtime/fmn_ffi_vec.h, which a shim library may call although the program uses none of its Vector externs. The runtime's own
-- shims (fmn_io_..., IO-a) do not count, so the C of the other programs does not change.
userExterns :: String -> Bool
userExterns body =
  any user (lines body)
  where
    user l = protoMarker `List.isInfixOf` l && not (any (`List.isPrefixOf` l) ["extern int fmn_", "extern void fmn_", "extern int64_t fmn_", "extern fmn_ref fmn_"])


-- | the C prototype of the symbol
prototype :: String -> ([FfiType], FfiType) -> String
prototype sym (args, res) =
  "extern " ++ resultC res ++ " " ++ sym ++ "(" ++ List.intercalate ", " (concatMap argC args) ++ "); " ++ protoMarker


argC :: FfiType -> [String]
argC t =
  case t of
    FString -> ["const char *", "size_t"]
    FBytes -> ["const uint8_t *", "size_t"]
    _ -> [scalarC t]


resultC :: FfiType -> String
resultC t =
  case t of
    FString -> "fmn_ref"
    FBytes -> "fmn_ref"
    _ -> scalarC t


scalarC :: FfiType -> String
scalarC t =
  case t of
    FInt -> "int64_t"
    FFloat -> "double"
    FBool -> "int"
    FChar -> "uint32_t"
    FString -> "fmn_ref"
    FBytes -> "fmn_ref"
    FSized s -> sizedC s


sizedC :: Sized.Sized -> String
sizedC s =
  case s of
    Sized.I8 -> "int8_t"
    Sized.I16 -> "int16_t"
    Sized.I32 -> "int32_t"
    Sized.U8 -> "uint8_t"
    Sized.U16 -> "uint16_t"
    Sized.U32 -> "uint32_t"
    Sized.U64 -> "uint64_t"
    Sized.F32 -> "float"


-- | the C expression of a call; the arguments are atoms (variables, literals) in their slot representation, so a String atom can
-- be named twice
callText :: String -> ([FfiType], FfiType) -> [String] -> String
callText sym (args, res) vals =
  resultText res (sym ++ "(" ++ List.intercalate ", " (concat (zipWith argText args vals)) ++ ")")


-- | the C arguments of one argument atom
argText :: FfiType -> String -> [String]
argText t v =
  case t of
    FString -> ["FMN_STR(" ++ v ++ ")->data", "(size_t)FMN_STR(" ++ v ++ ")->len"]
    FBytes -> ["(const uint8_t *)FMN_VEC(" ++ v ++ ")->data", "(size_t)FMN_VEC(" ++ v ++ ")->len"]
    FInt -> [v]
    FFloat -> [v]
    _ -> ["(" ++ scalarC t ++ ")(" ++ v ++ ")"]


-- | the slot value of a C result
resultText :: FfiType -> String -> String
resultText t c =
  case t of
    FInt -> c
    FFloat -> c
    FString -> c
    FBytes -> c
    FBool -> "(uint8_t)((" ++ c ++ ") != 0)"
    FChar -> "fmn_ffi_char(" ++ c ++ ")"
    FSized Sized.F32 -> "(double)(" ++ c ++ ")"
    FSized _ -> "(int64_t)(" ++ c ++ ")"
