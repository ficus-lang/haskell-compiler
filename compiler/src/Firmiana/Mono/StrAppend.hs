{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.StrAppend
  ( strGrowOn
  , strGrowParamsOn
  , strGrowPartsOn
  , isStrAppend
  , isStrJoin
  , strJoinKernel
  , strGrowKernel
  , strGrowLetters
  , isStrGrown
  )
  where


-- STR-4 (docs/notes/STR-4.md): `++` on two Strings, and its three forms that consume operands (runtime/fmn_strgrow.h). The Rc pass makes the
-- forms (Firmiana.Mono.Rc.StrGrow); the specializer never sees them. Their signatures are in Firmiana.Mono.Kernel.
--
-- Slice 3: also `String.join` that consumes its list (`String.concat` is a join), and the parameters that a result appends to are owned
-- (Firmiana.Mono.BorrowGrow). Slice 4: also a tuple or a record of which the result appends to a part.
--
-- Switches: `FIRMIANA_NO_STRGROW=1` (all of it off), `FIRMIANA_NO_STRGROW_PARAMS=1` (slices 3 and 4 off), `FIRMIANA_NO_STRGROW_PARTS=1` (slice 4 off).


import Data.Maybe (isJust)
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Class


{-# NOINLINE strGrowOn #-}
strGrowOn :: Bool
strGrowOn = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_STRGROW"))


{-# NOINLINE strGrowParamsOn #-}
strGrowParamsOn :: Bool
strGrowParamsOn = strGrowOn && unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_STRGROW_PARAMS"))


{-# NOINLINE strGrowPartsOn #-}
strGrowPartsOn :: Bool
strGrowPartsOn = strGrowParamsOn && unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_STRGROW_PARTS"))


-- | is this kernel `String.join` (borrowing the separator and the list)?
isStrJoin :: String -> Bool
isStrJoin = (== "elm/core:String.join")


-- | the form of `String.join` that consumes the list
strJoinKernel :: String
strJoinKernel = "firmiana:String.joinR"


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


-- | is this kernel one of the forms that the Rc pass makes (`++` or `String.join` that consumes)?
isStrGrown :: String -> Bool
isStrGrown name =
  name == strJoinKernel || isJust (strGrowLetters name)
