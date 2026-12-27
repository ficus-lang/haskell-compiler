{-# OPTIONS_GHC -Wall #-}
-- | VEC-REC slice 1 (docs/notes/VEC-REC.md): a flat record is read from a Vector field by field, not as one struct.
--
-- gcc and clang copy a struct 16 bytes at a time. Where the last writes to the element were stores of 8 bytes, or 16 bytes at another
-- offset, each such load needs bytes of two stores: the processor cannot forward them, and the read waits until the stores are in the
-- cache (n-body: half of its time). A field is loaded as it was stored. The value is the same; no pass and no checker knows of this.
--
-- Not for a struct of one or two fields (at most one load of 16 bytes), of a nested struct, or of more than `most` fields.
--
-- FIRMIANA_NO_RECCOPY=1: the whole struct, as before.
module Firmiana.Mono.CGen.RecCopy
  ( fieldwise
  )
  where


import qualified Data.List as List
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Class (Class(..))
import Firmiana.Mono.Layout (classType)


-- Measured on records of 3 to 48 fields that are read whole and passed on (docs/notes/VEC-REC.md): up to 32 fields the instructions of clang
-- are fewer at every width and those of gcc the same (6 to 16 Floats: 2.7% more in the whole program); at 48 gcc's text grows
most :: Int
most = 32


recCopyOn :: () -> Bool
recCopyOn () =
  production () && recCopyOnEnv


{-# NOINLINE recCopyOnEnv #-}
recCopyOnEnv :: Bool
recCopyOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_RECCOPY"))


-- | the statements that declare the variable `g` of the class with the value of the element `x` (an lvalue in C); Nothing: copy it whole
fieldwise :: Class -> String -> String -> Maybe String
fieldwise c g x =
  case c of
    CStruct fs | length fs >= 3 && length fs <= most && all flat fs && recCopyOn () ->
      let p = "q_" ++ g
          ty = classType c
      in Just (ty ++ " *" ++ p ++ " = &" ++ x ++ "; " ++ ty ++ " " ++ g ++ " = { "
               ++ List.intercalate ", " [ p ++ "->f" ++ show k | (k, _) <- zip [0 :: Int ..] fs ] ++ " };")
    _ -> Nothing
  where
    flat f = case f of { CStruct _ -> False; _ -> True }
