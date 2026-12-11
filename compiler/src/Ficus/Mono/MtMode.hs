{-# OPTIONS_GHC -Wall #-}
module Ficus.Mono.MtMode
  ( mtOn
  , mtDefine
  , pick
  , rcIsOne
  )
  where


-- T1c-1 (docs/T1C-REFRESH.md sections 5 and 8; runtime/fic_mt_base.h): the runtime mode of a program. An ST program gets the ST text of
-- the runtime files (Ficus.Mono.Embed.embedFiles: the C of before, byte for byte); an MT program gets their MT text (embedFilesMt) and
-- `#define FIC_MT 1` at the top. For now FICUS_MT=1 chooses MT for every program (measurement and tests); T1c-2 chooses it by the
-- reachability of Concurrent.spawn.


import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)


{-# NOINLINE mtOn #-}
mtOn :: Bool
mtOn = unsafePerformIO (fmap (== Just "1") (lookupEnv "FICUS_MT"))


-- | the first line of an MT program's C (nothing for an ST program)
mtDefine :: String
mtDefine = if mtOn then "#define FIC_MT 1\n" else ""


-- | the ST or the MT text of a runtime piece
pick :: String -> String -> String
pick st mt = if mtOn then mt else st


-- | the C test "the object at expr has count 1": `expr->rc == 1` in an ST program (the text of before); in an MT program the read goes
-- through FIC_RC_READ (a relaxed atomic load under ThreadSanitizer, a plain load otherwise), so that a uniqueness test of an object
-- another thread counts atomically is not a data race (T1c-1 review 1, S2)
rcIsOne :: String -> String
rcIsOne e = if mtOn then "FIC_RC_READ(" ++ e ++ ") == 1" else e ++ "->rc == 1"

