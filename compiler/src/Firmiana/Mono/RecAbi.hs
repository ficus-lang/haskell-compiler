{-# OPTIONS_GHC -Wall #-}
module Firmiana.Mono.RecAbi
  ( recAbiProgram
  , recAbiOn
  )
  where

-- Firmiana PERF-recabi: a record (or tuple) accumulator of a known-function loop outside module `Iter` carried as a C struct.
--
-- A polymorphic loop (`List.foldl`, `Vector.foldlHelp`, `Array.foldl`, `Dict.foldl`, a user's `loop f acc xs`) is keyed by class in its
-- accumulator `b` (Spec.Keys: an unconstrained variable has a boxed class, never a struct), so a record accumulator is a box: each step
-- of a Known clone (the known function is called directly and returns the struct) opens the box, calls, and boxes the result again for
-- the self call (one allocation per element). Firmiana.Mono.IterState's rule (ITER-b) already turns such a parameter, and the result that
-- is that parameter, into the struct class, under conditions that keep the value semantics (every self call passes the same struct
-- class, every use of the parameter is an argument, a match at that class or the result, the clone is only called saturated and is no
-- root). It ran only on clones of module `Iter`; here it runs on the self-recursive Known clones of every other module (the loops; its
-- first step, a struct-returning call passed as an argument without a box, then also applies only inside them, so a program without
-- such a loop compiles as before).
--
-- Runs after IterState, between Inline and Unbox, only with `--rc` (the uncounted build keeps the box). Off with FIRMIANA_NO_RECABI=1.
-- Counters (FIRMIANA_KNOWN_STATS): recabi-args, recabi-params, recabi-results.


import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.DevBuild (production)
import Firmiana.Mono.Ir
import Firmiana.Mono.IterState (stateProgramWith)
import Firmiana.Mono.KnownIter (isIterModule)


recAbiOn :: () -> Bool
recAbiOn () =
  production () && recAbiOnEnv


{-# NOINLINE recAbiOnEnv #-}
recAbiOnEnv :: Bool
recAbiOnEnv = unsafePerformIO (fmap (/= Just "1") (lookupEnv "FIRMIANA_NO_RECABI"))


-- | `base`: the first clone id Known could hand out (as for IterState and Unbox)
recAbiProgram :: Int -> MProgram -> (MProgram, [(String, Int)])
recAbiProgram base prog
  | not (recAbiOn ()) = (prog, [])
  | otherwise = stateProgramWith loop "recabi" base prog
  where
    loop d = not (isIterModule (mdName d)) && maybe False (elem (mdClone d) . exprRefs) (mdBody d)
