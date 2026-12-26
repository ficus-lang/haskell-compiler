{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
-- | H22-8 (docs/H22-DESIGN.md section 5.2, option a'): the byte and word views of a Vector and its bit count, three kernel functions of
-- the overlay module Vector.Words (overlay/Vector/Words.elm: `toWord64s`, `fromWord64s`, `countBits`) on runtime/fmn_vector_view.h.
-- H22-8-FIX: a module of its own, not part of overlay/Vector.elm: `Vector` is compiled into every program, and its imports of Word8 and
-- Word64 added two modules to each (the .types and .mono dumps of the examples).
--
-- They are Vector kernels (`elm/core:Vector.<name>`, Firmiana.Mono.Spec.Resolve redirects the overlay's functions to them) but not in
-- Firmiana.Mono.Kernel.vectorKernels: the two views have no type variable, so they have no element key (`forcedExact`, Firmiana.Mono.Marks),
-- and none of the three needs one, since the runtime reads the element size from the object. The views consume their vector (signature
-- `o`, in place when it has one owner), countBits borrows it.
--
-- FIRMIANA_NO_VECVIEW=1: the views always copy (the generated call passes 0 for `inplace`), the off switch of the in-place change.
module Firmiana.Mono.VecView
  ( viewKernels
  , viewArgClasses
  , viewCText
  , viewRuntimeUsed
  , wordsModuleId
  , wordsFileName
  , wordsSource
  )
  where


import qualified Data.List as List
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Class (Class(..))
import Firmiana.Mono.Embed (embedFiles)


-- | name, arity and ownership signature (Firmiana.Mono.Kernel.kernelSig) of each kernel
viewKernels :: [(String, Int, String)]
viewKernels =
  [ ("toWord64s", 1, "o"), ("fromWord64s", 2, "so"), ("countBits", 1, "b") ]


viewInPlace :: Bool
viewInPlace = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_VECVIEW"))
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
    ("toWord64s", [v]) -> "fmn_vector_view_words(" ++ v ++ ", " ++ flag ++ ")"
    ("fromWord64s", [n, v]) -> "fmn_vector_view_bytes(" ++ n ++ ", " ++ v ++ ", " ++ flag ++ ")"
    ("countBits", [v]) -> "fmn_vector_view_count_bits(" ++ v ++ ")"
    _ -> error ("Firmiana.Mono.VecView: no kernel Vector." ++ op ++ " of " ++ show (length vs) ++ " arguments")
  where
    flag = if viewInPlace then "1" else "0"


-- | does the C text of a program call the view runtime? (Firmiana.Mono.CGen.Program then emits runtime/fmn_vector_view.h)
viewRuntimeUsed :: String -> Bool
viewRuntimeUsed body =
  "fmn_vector_view_" `List.isInfixOf` body


-- | the id prefix of the definitions of Vector.Words (Firmiana.Mono.Spec.Resolve redirects them to the kernels)
wordsModuleId :: String
wordsModuleId = "author/project:Vector.Words."


-- | the module's file, written into elm-stuff/firmiana-overlay (and firmiana-overlay-js) beside Vector.elm (terminal Make.writeOverlay)
wordsFileName :: FilePath
wordsFileName = "Vector/Words.elm"


wordsSource :: String
wordsSource =
  $(embedFiles [ "overlay/Vector/Words.elm" ])
