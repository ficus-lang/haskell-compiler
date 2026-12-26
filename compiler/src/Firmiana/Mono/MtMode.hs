{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.MtMode
  ( mtDefine
  , pick
  , rcIsOne
  )
  where


-- T1c-1 (docs/T1C-REFRESH.md sections 5 and 8; runtime/fmn_mt_base.h): the runtime mode of a program. An ST program gets the ST text of
-- the runtime files (Firmiana.Mono.Embed.embedFiles: the C of before, byte for byte); an MT program gets their MT text (embedFilesMt) and
-- `#define FMN_MT 1` at the top. T1c-2: the mode is chosen per program (Firmiana.Mono.MtSelect: by the reachability of Concurrent.spawn
-- and spawnWith) and given to these functions; the generator keeps it in its state (gMt).


-- | the first line of an MT program's C (nothing for an ST program)
mtDefine :: Bool -> String
mtDefine mt = if mt then "#define FMN_MT 1\n" else ""


-- | the ST or the MT text of a runtime piece
pick :: Bool -> String -> String -> String
pick mt st mtText = if mt then mtText else st


-- | the C test "the object at expr has count 1": `expr->rc == 1` in an ST program (the text of before); in an MT program the read goes
-- through FMN_RC_READ (a relaxed atomic load under ThreadSanitizer, a plain load otherwise), so that a uniqueness test of an object
-- another thread counts atomically is not a data race (T1c-1 review 1, S2)
rcIsOne :: Bool -> String -> String
rcIsOne mt e = if mt then "FMN_RC_READ(" ++ e ++ ") == 1" else e ++ "->rc == 1"
