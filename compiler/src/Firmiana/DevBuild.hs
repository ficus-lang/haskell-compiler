{-# OPTIONS_GHC -Wall #-}
module Firmiana.DevBuild
  ( set
  , get
  , production
  )
  where


-- DEV-1 (docs/notes/DEV-BUILD.md): the one setting of a development build, `fmn make --output=PROG` without --optimize or
-- `--output=x.c --dev` (terminal/src/DevMode.hs decides). It is written once by Make.run, before the specialized program goes through the
-- passes, and only read afterwards.
--
-- A development build leaves out the passes that cost much compile time and change neither how time, copies or stack grow with the input
-- nor the output. Each asks `production ()` where its own switch FIRMIANA_NO_... is read:
--
--   Known, KnownAlt (K4), ListFuse, KnownIter (iterator fusion), RecAbi, LiftConst, Cte with CGen.StaticData, Hoist, RangeGuard,
--   StrideGuard, VecLoop, QueryBound (two switches), Unroll, LeafInline, CGen.MapInline, CGen.VecOps, Rc.TokenCall, ReuseTree, ReuseYield, Keep,
--   Rc.LateArms, BorrowCalls, BorrowPath, CGen.ColdStore, CGen.RecCopy, CGen.PatLoad (two switches), and NativePopcnt (terminal)
--
-- Every other pass stays on: without borrow inference, ReadOrder, LeafSplit, TAKE, STEAL, the update rule or the closure twins a vector
-- held in a value is copied at every step, and without the closure passes a loop through `Maybe.andThen` uses stack at every step. The
-- gate firmiana-tests/devbuild tests this.


import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import System.IO.Unsafe (unsafePerformIO)


{-# NOINLINE devRef #-}
devRef :: IORef Bool
devRef =
  unsafePerformIO (newIORef False)


set :: Bool -> IO ()
set =
  writeIORef devRef


get :: IO Bool
get =
  readIORef devRef


-- | not a development build. A function of (), as Firmiana.Flags.firmianaChecks: Firmiana computes a top level value at the start, before the
-- command line is read; so everything that asks it is a function of () too
{-# NOINLINE production #-}
production :: () -> Bool
production () =
  not (unsafePerformIO (readIORef devRef))
