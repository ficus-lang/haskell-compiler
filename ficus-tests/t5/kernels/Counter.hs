module Counter where

-- How often a value is computed (KernelLazy.hs). Counter.fic is written by hand, over Counter.c.

import Data.IORef
import System.IO.Unsafe (unsafePerformIO)


count :: IORef Int
count = unsafePerformIO (newIORef 0)
{-# NOINLINE count #-}


-- | The argument; the call is counted.
tick :: Int -> Int
tick n = unsafePerformIO (modifyIORef' count (+ 1) >> return n)
{-# NOINLINE tick #-}


-- | The calls so far. The argument has no meaning, but no two reads are the same.
ticks :: Int -> IO Int
ticks _ = readIORef count
{-# NOINLINE ticks #-}
