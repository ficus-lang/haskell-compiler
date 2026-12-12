module BenchSize where

-- T5_BENCH="case size" in the environment: one larger case alone, for kernels.py --bench. BenchSize.fic is written by hand.

import qualified System.Environment as Env
import System.IO.Unsafe (unsafePerformIO)


-- | 0: the case, 0 if there is none; 1: its size
setting :: Int -> Int
setting i =
  maybe 0 (\s -> read (words s !! i)) (unsafePerformIO (Env.lookupEnv "T5_BENCH"))
{-# NOINLINE setting #-}
