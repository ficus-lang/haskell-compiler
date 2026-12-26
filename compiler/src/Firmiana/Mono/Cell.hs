{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Firmiana.Mono.Cell
  ( cellRedirect
  , cellKernels, cellKernelId, isCellKernel
  , cellCall
  , cellRuntime, cellUsed
  )
  where


-- Firmiana T5-rules4, T5-rules5: the mutable cell of the self-hosted compiler (firmiana-tools/t5/kernel/Kernel/IORef.fmn), what `IORef`
-- becomes.
--
-- It is no part of the language. Only with FIRMIANA_SELFHOST=1 in the environment (the t5 tools set it) does the compiler know it; without
-- that, a module `Kernel.IORef` with a constructor `FmnCell` is a module like any other, and the bodies of its functions are used.
-- With it, two functions of the project's module `Kernel.IORef` are kernels, when that module has the marker constructor `FmnCell` and
-- `Lazy` is the overlay's: `current : Lazy a -> a`, the value now, and `overwrite : Lazy a -> a -> Bool`, which replaces it. The cell is
-- the one of the module `Lazy` (runtime/fmn_lazy.h); the write is runtime/fmn_cell.h. C only: the bodies are not for JavaScript.
--
-- Why a read stays on its side of a write:
--   * Kernel.IORef reads and writes only inside the function of a Task's step, at most once each, and what it writes or returns comes
--     from what it read. The scheduler runs a step after the one before it has returned, and no pass moves anything out of a function.
--   * In one function nothing is reordered: the passes put only variables and literals in another place; every other argument is bound
--     by a `let` where it was, in its order (Inline.instantiate), also when it is not used (MSeq). No pass looks for equal
--     expressions, so two reads are never made one, and Hoist moves only tests of the count of a vector.
--   * Rule (T) of Inline and ListFuse skip or postpone an expression that is quiet (Firmiana.Mono.Quiet). The two kernels never are, nor
--     a function that calls them: that is why the read is a kernel of its own and not `lazyValue`.
--   * The C compiler sees a load and a store of the same memory.
-- firmiana-tests/t5/selfhost.py has the cases.
--
-- CS-2: `stop : String -> a` of the project's module `T5.Crash` is the kernel of Debug.todo in the same way: --optimize refuses `Debug` in the
-- modules of a project, and the self-hosted compiler is one.
--
-- Ownership (Firmiana.Mono.Kernel.kernelSig): the cell is borrowed, the new value stored ("bo"), and the old value loses the cell's
-- count; the value read is owned, as that of lazyValue ("b").


import qualified Data.List as List
import qualified Data.Map as Map
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import Firmiana.Mono.Embed (embedFiles)
import Firmiana.Mono.Lazy (lazyOn)


{-# NOINLINE selfHost #-}
selfHost :: Bool
selfHost = unsafePerformIO (fmap (== Just "1") (lookupEnv "FIRMIANA_SELFHOST"))


cellModule :: String
cellModule = "author/project:Kernel.IORef."


-- | the kernel that a call of the module's function stands for
cellRedirect :: (u -> [String]) -> Map.Map String u -> String -> Maybe String
cellRedirect ctors unions cid =
  case List.stripPrefix cellModule cid of
    Nothing | selfHost, cid == "author/project:T5.Crash.stop" -> Just "elm/core:Debug.todo"
    Just n | selfHost, n `elem` [ k | (k, _, _) <- cellKernels ], lazyOn ctors unions
           , Just u <- Map.lookup (cellModule ++ "IORef") unions, ctors u == ["FmnCell"] -> Just (cellKernelId n)
    _ -> Nothing


cellKernelId :: String -> String
cellKernelId n = "elm/core:Lazy." ++ n


-- | name, arity, ownership signature
cellKernels :: [(String, Int, String)]
cellKernels =
  [ ("overwrite", 2, "bo"), ("current", 1, "b") ]


isCellKernel :: String -> Bool
isCellKernel k = k `elem` [ cellKernelId n | (n, _, _) <- cellKernels ]


-- | the call: the cell, the value as a closure word, and whether that is a reference
cellCall :: String -> String -> Bool -> String
cellCall cell value isRef =
  "fmn_cell_overwrite(" ++ cell ++ ", " ++ value ++ ", " ++ (if isRef then "1" else "0") ++ ")"


cellRuntime :: String
cellRuntime =
  $(embedFiles [ "runtime/fmn_cell.h" ])


-- | does the generated body call a kernel of the cell?
cellUsed :: String -> Bool
cellUsed body = "fmn_cell_" `List.isInfixOf` body
