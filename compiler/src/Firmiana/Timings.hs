{-# OPTIONS_GHC -Wall -Wno-orphans #-}
{-# LANGUAGE DeriveGeneric, StandaloneDeriving #-}
-- | TIMING-1: FIRMIANA_TIMINGS=1 prints, to standard error at the end of `make`, the wall time and the allocation of the compiler's
-- passes. Without the variable nothing is measured or written, and only `pass`, `settle` and `counts` force anything. The self-hosted compiler has its own
-- module (firmiana-tools/t5/kernel/Compiler/Firmiana/Timings.fmn).
--
--   * `start` sets the mark; `lap name forced` adds the time since the mark to the row `name`, after it has evaluated `forced`
--     (so that lazy work is counted in the pass that made it), and sets the mark again;
--   * `timed` and `timedIO` measure one call (to weak head normal form), for the parts of modules that are compiled in parallel
--     and for the checkers. Their rows are also inside the `lap` rows around them;
--   * `report` prints the rows in the order of their first use.
--
-- A line: `FIRMIANA_TIMINGS: wall_ms=W alloc_mb=A n=N NAME` (allocation: of the measuring thread; `-` where there is no count).
module Firmiana.Timings
  ( start
  , lap
  , pass
  , settle
  , counts
  , timed
  , timedIO
  , report
  , program
  , text
  , clones
  , texts
  )
  where


import Control.DeepSeq (NFData, rnf)
import Control.Exception (evaluate)
import Control.Monad (when)
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef, writeIORef)
import Data.Word (Word64)
import Data.Int (Int64)
import GHC.Clock (getMonotonicTimeNSec)
import GHC.Generics (Generic)
import System.Environment (lookupEnv)
import System.IO (hPutStrLn, stderr)
import System.IO.Unsafe (unsafePerformIO)
import System.Mem (getAllocationCounter)
import Text.Printf (printf)

import Firmiana.Mono.Class
import Firmiana.Mono.Ir


enabled :: Bool
enabled =
  unsafePerformIO (fmap (== Just "1") (lookupEnv "FIRMIANA_TIMINGS"))
{-# NOINLINE enabled #-}


-- time in ns and the thread's allocation counter (it counts down)
type Mark = (Word64, Int64)


-- newest first: (name, ns, bytes, calls)
rows :: IORef [(String, Word64, Int64, Int)]
rows = unsafePerformIO (newIORef [])
{-# NOINLINE rows #-}


-- the mark of `lap`, and the first mark of all
marks :: IORef (Mark, Maybe Word64)
marks = unsafePerformIO (newIORef ((0, 0), Nothing))
{-# NOINLINE marks #-}


now :: IO Mark
now = (,) <$> getMonotonicTimeNSec <*> getAllocationCounter


add :: String -> Mark -> IO ()
add name (t0, a0) =
  do  (t1, a1) <- now
      let merge [] = [ (name, t1 - t0, a0 - a1, 1) ]
          merge (r@(m, t, a, n) : rest)
            | m == name = (m, t + (t1 - t0), a + (a0 - a1), n + 1) : rest
            | otherwise = r : merge rest
      atomicModifyIORef' rows (\rs -> (reverse (merge (reverse rs)), ()))


start :: IO ()
start =
  when enabled $
    do  m@(t, _) <- now
        (_, first) <- readIORef marks
        writeIORef marks (m, Just (maybe t id first))


lap :: String -> () -> IO ()
lap name forced =
  when enabled $
    do  evaluate forced
        (m, _) <- readIORef marks
        add name m
        start


-- | CS-3: `lap` that evaluates `forced` in every build: when a pass of the C pipeline ends its result is whole, and the program it
-- was made from is garbage
pass :: String -> () -> IO ()
pass name forced =
  do  evaluate forced
      lap name forced


-- | CS-3: a small value that comes of a program, evaluated so that it does not keep the program
settle :: a -> IO ()
settle x =
  evaluate x >> return ()


-- | CS-3: the counters of a pass when they will be printed, else nothing: a list not yet evaluated keeps the pass's program
counts :: Bool -> [(String, Int)] -> IO [(String, Int)]
counts wanted list
  | wanted = evaluate (rnf list) >> return list
  | otherwise = return []


timed :: String -> (() -> a) -> a
timed name f
  | not enabled = f ()
  | otherwise = unsafePerformIO (timedIO name (\_ -> return (f ())))
{-# NOINLINE timed #-}


timedIO :: String -> (() -> IO a) -> IO a
timedIO name action
  | not enabled = action ()
  | otherwise =
      do  m <- now
          result <- action () >>= evaluate
          add name m
          return result


report :: IO ()
report =
  when enabled $
    do  rs <- readIORef rows
        (_, first) <- readIORef marks
        (end, _) <- now
        let line name t a n = hPutStrLn stderr (printf "FIRMIANA_TIMINGS: wall_ms=%.1f alloc_mb=%s n=%d %s" (ms t) a (n :: Int) (name :: String))
            ms t = fromIntegral t / 1e6 :: Double
            mb a = printf "%.0f" (fromIntegral a / 1048576 :: Double)
        mapM_ (\(name, t, a, n) -> line name t (mb a :: String) n) (reverse rs)
        mapM_ (\t0 -> line "total" (end - t0) "-" 1) first


-- | evaluate a whole program (every clone and table); `()` in the self-hosted compiler, which is strict
program :: MProgram -> ()
program = rnf


text :: String -> ()
text s = rnf (length s)


-- | CS-7: the same for the results of ThreadSafe.Workers
clones :: [MDef] -> ()
clones = rnf


texts :: [String] -> ()
texts = rnf


deriving instance Generic CloneId
deriving instance Generic MLit
deriving instance Generic MExpr
deriving instance Generic MNode
deriving instance Generic MPat
deriving instance Generic MPatNode
deriving instance Generic DefKind
deriving instance Generic Own
deriving instance Generic MDef
deriving instance Generic UnionShape
deriving instance Generic SlotClosures
deriving instance Generic MProgram
deriving instance Generic UniqueClaim
deriving instance Generic RangeClaim
deriving instance Generic StrideClaim
deriving instance Generic BoundAtom
deriving instance Generic BoundSym
deriving instance Generic BoundVec
deriving instance Generic BoundTest
deriving instance Generic StrideTerm
deriving instance Generic StrideTest
deriving instance Generic Class
deriving instance Generic AppClass
deriving instance Generic MType
deriving instance Generic KeyPart
deriving instance Generic Key

instance NFData CloneId
instance NFData MLit
instance NFData MExpr
instance NFData MNode
instance NFData MPat
instance NFData MPatNode
instance NFData DefKind
instance NFData Own
instance NFData MDef
instance NFData UnionShape
instance NFData SlotClosures
instance NFData MProgram
instance NFData UniqueClaim
instance NFData RangeClaim
instance NFData StrideClaim
instance NFData BoundAtom
instance NFData BoundSym
instance NFData BoundVec
instance NFData BoundTest
instance NFData StrideTerm
instance NFData StrideTest
instance NFData Class
instance NFData AppClass
instance NFData MType
instance NFData KeyPart
instance NFData Key
