{-# OPTIONS_GHC -Wall #-}
-- | H22-8 (docs/H22-DESIGN.md section 5.2, option a'): the byte and word views of a Vector and its bit count, three kernel functions of
-- overlay/Vector.elm (`toWord64s`, `fromWord64s`, `countBits`) on runtime/fic_vector_view.h.
--
-- They are Vector kernels (`elm/core:Vector.<name>`, Ficus.Mono.Spec.Resolve redirects the overlay's functions to them) but not in
-- Ficus.Mono.Kernel.vectorKernels: the two views have no type variable, so they have no element key (`forcedExact`, Ficus.Mono.Marks),
-- and none of the three needs one, since the runtime reads the element size from the object. The views consume their vector (signature
-- `o`, in place when it has one owner), countBits borrows it.
--
-- FICUS_NO_VECVIEW=1: the views always copy (the generated call passes 0 for `inplace`), the off switch of the in-place change.
module Ficus.Mono.VecView
  ( viewKernels
  , viewArgClasses
  , viewCText
  , viewRuntimeUsed
  )
  where


import qualified Data.List as List
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Ficus.Mono.Class (Class(..))


-- | name, arity and ownership signature (Ficus.Mono.Kernel.kernelSig) of each kernel
viewKernels :: [(String, Int, String)]
viewKernels =
  [ ("toWord64s", 1, "o"), ("fromWord64s", 2, "so"), ("countBits", 1, "b") ]


viewInPlace :: Bool
viewInPlace = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FICUS_NO_VECVIEW"))
{-# NOINLINE viewInPlace #-}


-- | the classes of the arguments of a view kernel (Nothing: not one of them)
viewArgClasses :: String -> Maybe [Class]
viewArgClasses op =
  case op of
    "toWord64s" -> Just [CRef]
    "fromWord64s" -> Just [CI64, CRef]
    "countBits" -> Just [CRef]
    _ -> Nothing


-- | the C expression of a call, given its argument atoms
viewCText :: String -> [String] -> String
viewCText op vs =
  case (op, vs) of
    ("toWord64s", [v]) -> "fic_vector_view_words(" ++ v ++ ", " ++ flag ++ ")"
    ("fromWord64s", [n, v]) -> "fic_vector_view_bytes(" ++ n ++ ", " ++ v ++ ", " ++ flag ++ ")"
    ("countBits", [v]) -> "fic_vector_view_count_bits(" ++ v ++ ")"
    _ -> error ("Ficus.Mono.VecView: no kernel Vector." ++ op ++ " of " ++ show (length vs) ++ " arguments")
  where
    flag = if viewInPlace then "1" else "0"


-- | does the C text of a program call the view runtime? (Ficus.Mono.CGen.Program then emits runtime/fic_vector_view.h)
viewRuntimeUsed :: String -> Bool
viewRuntimeUsed body =
  "fic_vector_view_" `List.isInfixOf` body
