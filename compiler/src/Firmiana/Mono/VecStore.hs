{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
-- Firmiana (G30, docs/G30-PLAN.md): how a Vector stores its elements.
--
-- A value of a sized type (Firmiana.Mono.Sized) occupies the 8 byte slot of Int or Float everywhere (SIZED-PLAN recommendation d),
-- except as an element of a Vector: there `Int8 Int16 Int32 Word8 Word16 Word32` take their natural width and `Float32` is a C
-- `float`. A read widens the element into its slot and a write narrows the slot into the element; both are exact, because a
-- sized value is always in the range of its type (and a Float32 always holds exactly a float). Every other element type (Int,
-- Float, Word64, Char, records, references) is stored in the C type of its class, as before, so the C text of a program without
-- such a vector does not change.
--
-- The store is chosen from the exact element type, which every Vector intrinsic has in its key (Firmiana.Mono.Kernel.forcedExact),
-- and only for the overlay's types (Sized.sizedEnabled: a module `Word8` of the project is ordinary code, as in the E3c review M1).
module Firmiana.Mono.VecStore
  ( Store(..)
  , storeOf
  , storeType
  , narrowC
  , toStore
  , fromStore
  )
  where


import qualified Data.Map.Strict as Map

import Firmiana.Mono.Class (Class, MType(..))
import Firmiana.Mono.Ir (UnionShape)
import Firmiana.Mono.Layout (classType)
import qualified Firmiana.Mono.Sized as Sized
import Firmiana.Mono.Sized (Sized(..))


-- | the element storage of a Vector: the C type of the element's class (`Slot`), or a sized type at its natural width
data Store = Slot | Narrow Sized
  deriving (Eq, Ord, Show)


-- | the store of a Vector whose elements have this exact type
storeOf :: Map.Map String UnionShape -> MType -> Store
storeOf unions t =
  case t of
    TyCon n [] | Just s <- Sized.sizedEnabled unions n, s /= U64 -> Narrow s
    _ -> Slot


-- | the C type of a stored element (the argument of FMN_VECTOR_AT and of sizeof)
storeType :: Store -> Class -> String
storeType st c =
  case st of
    Slot -> classType c
    Narrow s -> narrowC s


-- | the C type of a sized type at its natural width
narrowC :: Sized -> String
narrowC s =
  case s of
    I8 -> "int8_t"; I16 -> "int16_t"; I32 -> "int32_t"
    U8 -> "uint8_t"; U16 -> "uint16_t"; U32 -> "uint32_t"; U64 -> "uint64_t"
    F32 -> "float"


-- | a value of the element's class (C text) as a stored element: narrowed (exact) or as it is
toStore :: Store -> String -> String
toStore st x =
  case st of
    Slot -> x
    Narrow s -> "(" ++ narrowC s ++ ")(" ++ x ++ ")"


-- | a stored element (C text) as a value of the element's class: widened (exact) or as it is
fromStore :: Store -> Class -> String -> String
fromStore st c x =
  case st of
    Slot -> x
    Narrow _ -> "(" ++ classType c ++ ")(" ++ x ++ ")"
