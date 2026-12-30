{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
-- | COMPAT-FIX2, case 6: the shape of a record or tuple that is an argument of `Html.Lazy.lazyN`.
--
-- In JavaScript a record is an object with an identity, and Html.Lazy skips the view function when the argument is the same object. Here a
-- record is a value: its box is made again whenever it is needed. So two arguments are the same when each field is the same by itself:
-- the same reference (a String: the same text), the same bits of a scalar, and a record or tuple in the record again field by field. Nothing
-- else is looked into. This also skips where the program made a new record with the same fields, which Elm draws again.
--
-- The shape is a text that runtime/fmn_vdom_diff.h (`fmn_vdb_box_same`) follows: one letter for each field in the order of the struct
-- (p reference, i d eight bytes, c four, e one), and `( .. )` for a record or tuple in a box of its own. It comes from the exact type of
-- the argument (a record of more than 255 references, Firmiana.Mono.Spill, has none: it is compared as a reference, so it is always
-- drawn again): the variables of lazyN are keyed by it (Firmiana.Mono.Kernel.forcedExact, Firmiana.Mono.Marks).
module Firmiana.Mono.CGen.LazyShape
  ( lazyShape
  )
  where


import Firmiana.Mono.Class
import qualified Firmiana.Mono.Erase as Erase
import Firmiana.Mono.Layout (isWide)

import Firmiana.Mono.CGen.Base (Info(..), clsOf)


-- | the shape of a type that is held as a struct
lazyShape :: Info -> MType -> Maybe String
lazyShape info t
  | c@(CStruct _) <- clsOf info t, not (isWide [c]) = Just (shape info t)
  | otherwise = Nothing


shape :: Info -> MType -> String
shape info t
  | Just (_, f) <- Erase.erasedField (iUnions info) t, CStruct _ <- clsOf info t = shape info f
  | isWide [clsOf info t] = "p"
  | otherwise =
      case t of
        TyRecord fs -> "(" ++ concatMap (shape info . snd) fs ++ ")"
        TyTuple ts -> "(" ++ concatMap (shape info) ts ++ ")"
        _ ->
          case clsOf info t of
            CI64 -> "i"
            CF64 -> "d"
            CU32 -> "c"
            CEnum -> "e"
            CUnit -> "e"
            _ -> "p"
