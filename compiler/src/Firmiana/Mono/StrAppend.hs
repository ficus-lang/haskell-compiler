{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.StrAppend
  ( strGrowOn
  , isStrAppend
  , strGrowKernel
  , strGrowLetters
  )
  where


-- STR-4 (docs/notes/STR-4.md): `++` on two Strings, and its three forms that consume operands (runtime/fmn_strgrow.h). The Rc pass makes the
-- forms (Firmiana.Mono.Rc.StrGrow); the specializer never sees them. Their signatures are in Firmiana.Mono.Kernel.
--
-- Switch: `FIRMIANA_NO_STRGROW=1` (off).


import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Class


{-# NOINLINE strGrowOn #-}
strGrowOn :: Bool
strGrowOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_STRGROW"))


-- | is this kernel `++` on Strings (borrowing both)?
isStrAppend :: String -> Key -> Bool
isStrAppend name key =
  case key of
    Key [ByApp AStr] -> name == "elm/core:Basics.append"
    _ -> name == "elm/core:String.append"


-- | the form that consumes the left operand, the right one, or both. The other operand is borrowed.
strGrowKernel :: Bool -> Bool -> Maybe String
strGrowKernel left right =
  case (left, right) of
    (True, False) -> Just "firmiana:String.appendL"
    (False, True) -> Just "firmiana:String.appendR"
    (True, True) -> Just "firmiana:String.appendLR"
    (False, False) -> Nothing


-- | which operands the kernel consumes; `Nothing` when it is not one of these
strGrowLetters :: String -> Maybe (Bool, Bool)
strGrowLetters name =
  case name of
    "firmiana:String.appendL" -> Just (True, False)
    "firmiana:String.appendR" -> Just (False, True)
    "firmiana:String.appendLR" -> Just (True, True)
    _ -> Nothing
