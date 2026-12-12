{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Ficus.Mono.Cell
  ( cellRedirect
  , cellKernels, cellKernelId
  , cellCall
  , cellRuntime, cellUsed
  )
  where


-- Ficus T5-rules4: the mutable cell of the self-hosted compiler (ficus-tools/t5/kernel/Kernel/IORef.fic), what `IORef` becomes.
--
-- It is no part of the language: there is no overlay module and nothing public. The cell is the one of the module `Lazy`
-- (runtime/fic_lazy.h); the only thing that Ficus cannot say is to replace its value, which the kernel `overwrite : Lazy a -> a -> Bool`
-- does (runtime/fic_cell.h). It is recognised by the module `Kernel.IORef` of the project, when that has the marker constructor
-- `FicCell` and `Lazy` is the overlay's. The C of every other program is unchanged. C only: on JavaScript the body in Kernel.IORef is a
-- crash.
--
-- Ownership (Ficus.Mono.Kernel.kernelSig): the cell is borrowed, the new value stored ("bo"); the old value loses the cell's count.


import qualified Data.List as List
import qualified Data.Map as Map

import Ficus.Mono.Embed (embedFiles)
import Ficus.Mono.Lazy (lazyOn)


cellModule :: String
cellModule = "author/project:Kernel.IORef."


-- | the kernel that a call of the module's function stands for
cellRedirect :: (u -> [String]) -> Map.Map String u -> String -> Maybe String
cellRedirect ctors unions cid =
  case List.stripPrefix cellModule cid of
    Just n | n `elem` [ k | (k, _, _) <- cellKernels ], lazyOn ctors unions
           , Just u <- Map.lookup (cellModule ++ "IORef") unions, ctors u == ["FicCell"] -> Just (cellKernelId n)
    _ -> Nothing


cellKernelId :: String -> String
cellKernelId n = "elm/core:Lazy." ++ n


-- | name, arity, ownership signature
cellKernels :: [(String, Int, String)]
cellKernels =
  [ ("overwrite", 2, "bo") ]


-- | the call: the cell, the value as a closure word, and whether that is a reference
cellCall :: String -> String -> Bool -> String
cellCall cell value isRef =
  "fic_cell_overwrite(" ++ cell ++ ", " ++ value ++ ", " ++ (if isRef then "1" else "0") ++ ")"


cellRuntime :: String
cellRuntime =
  $(embedFiles [ "runtime/fic_cell.h" ])


-- | does the generated body call a kernel of the cell?
cellUsed :: String -> Bool
cellUsed body = "fic_cell_" `List.isInfixOf` body
