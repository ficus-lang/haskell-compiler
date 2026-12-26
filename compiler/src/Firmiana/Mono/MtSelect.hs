{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.MtSelect
  ( select
  , spawnReachable
  , spawnKernel
  )
  where


-- T1c-2 (docs/T1C-REFRESH.md section 5, T1-D12): the runtime mode of a program. MT mode (the MT text of the runtime files,
-- Firmiana.Mono.MtMode) for a native program that reaches Concurrent.spawn or Concurrent.spawnWith, ST mode (the C of before, byte for
-- byte) for every other one. Both spawns are `spawnRaw` of overlay/Concurrent.elm, a kernel (Firmiana.Mono.Concurrent.concKernels): the
-- program reaches it when one of its clones calls it. T1c-4: a native GUI too (runtime/fmn_mt_rx.h). The WASM builds (the reactor, the
-- pages, .wasm and .mjs) stay ST, as JavaScript: the processes run on one thread there, and the compiler says so (Threads, terminal).
-- FIRMIANA_MT=1 or FIRMIANA_MT=0 forces the mode for every program (tests: every example as an MT program; a spawning program as ST).


import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Ir


-- | the kernel that both spawns reach
spawnKernel :: String
spawnKernel = "elm/core:Concurrent.spawnRaw"


{-# NOINLINE forced #-}
forced :: Maybe Bool
forced =
  unsafePerformIO $
    do  v <- lookupEnv "FIRMIANA_MT"
        return (case v of { Just "1" -> Just True; Just "0" -> Just False; _ -> Nothing })


-- | MT mode for this program: `native` says the build may be MT (a native executable, C file or .gui, not WASM)
select :: Bool -> MProgram -> Bool
select native program =
  case forced of
    Just b -> b
    Nothing -> native && spawnReachable program


-- | a clone of the program calls the spawn kernel. Mono makes the clones that main reaches (and every one is in the C), so this is the
-- reachability of spawn; the effect managers' clones, which main does not name, are included
spawnReachable :: MProgram -> Bool
spawnReachable program =
  any (maybe False callsSpawn . mdBody) (mpClones program)
  where
    callsSpawn e =
      case mNode e of
        MKernel k _ | k == spawnKernel -> True
        _ -> any callsSpawn (children e)
