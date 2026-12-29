{-# OPTIONS_GHC -Wall #-}
module CcFlags
  ( optimized
  , noStrictAliasing
  )
  where

-- ALIAS-1: the flags of every optimized compile of generated C (Native, NativeFfi, Win64, HostReactor through Native.ccFlags, Wasm).
--
-- The generated code and the runtime give one object two struct types: a closure is written as its fmn_k_* and read as fmn_clo, a list
-- cell is an fmn_o_* and an fmn_us_cell. gcc and clang assume at -O2 that such accesses are of different objects, and reorder them
-- (bench/notes/GCC-O2-TEST1.md in the workspace: a crash). The runtime's types are marked (FMN_ALIAS, runtime/fmn_rt.h), so the C is right
-- without the flag as well; the flag is the second guard. TinyC takes it and does nothing.
-- The Python builds have their one place in firmiana-tests/t5/ccflags.py, the shell build in firmiana-tools/pg/build_wasm.sh.


-- | -O2 with `noStrictAliasing`
optimized :: [String]
optimized =
  ["-O2", noStrictAliasing]


noStrictAliasing :: String
noStrictAliasing =
  "-fno-strict-aliasing"
