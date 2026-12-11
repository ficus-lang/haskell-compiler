{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Ficus.Mono.Lazy
  ( lazySource, lazyFileName
  , lazyTypeName, lazyOn
  , lazyRedirect
  , lazyKernels, lazyKernelId
  , lazyRuntime, lazyRuntimeMt, lazyUsed
  , lazyJsKernel
  )
  where


-- Ficus LAZY-1a (docs/LAZY-DESIGN.md): the memoized `Lazy` module.
--
-- The Elm side is overlay/Lazy.elm, written beside the Vector overlay into `elm-stuff/ficus-overlay/` (terminal Make): a module `Lazy` of
-- the project or of a package comes first and wins. The overlay's type is declared with one marker constructor (never built): when the
-- type has exactly that constructor (`lazyOn`), it is a reference (not an enumeration) and `makeLazy` and `lazyValue` are the kernels
-- `elm/core:Lazy.<name>` (`lazyRedirect`). The C side is runtime/fic_lazy.h, emitted after fic_closure.h by a program that calls a kernel
-- (`lazyUsed`); every other program's C is unchanged.
--
-- Ownership (Ficus.Mono.Kernel.kernelSig): makeLazy stores the closure ("o"); lazyValue borrows the cell ("b") and returns an owned
-- value (it is not in kernelResultBorrowed), so the forcing write is never seen by the Rc pass, the reuse of constructor cells (the
-- marker is never matched or built) or Ficus.Mono.RcCheck.


import qualified Data.List as List
import qualified Data.Map as Map

import Ficus.Mono.Embed (embedFiles, embedFilesMt)


lazySource :: String
lazySource =
  $(embedFiles [ "overlay/Lazy.elm" ])


lazyFileName :: FilePath
lazyFileName = "Lazy.elm"


lazyModuleId :: String
lazyModuleId = "author/project:Lazy."


lazyTypeName :: String
lazyTypeName = lazyModuleId ++ "Lazy"


lazyMarker :: String
lazyMarker = "FicLazyBuiltin"


-- | is the overlay's module there (the type with exactly its marker constructor)? `ctors` gives the constructor names of a union
lazyOn :: (u -> [String]) -> Map.Map String u -> Bool
lazyOn ctors unions =
  maybe False (\u -> ctors u == [lazyMarker]) (Map.lookup lazyTypeName unions)


-- | the kernel that a call of the overlay's function stands for
lazyRedirect :: (u -> [String]) -> Map.Map String u -> String -> Maybe String
lazyRedirect ctors unions cid =
  case List.stripPrefix lazyModuleId cid of
    Just n | n `elem` [ k | (k, _, _) <- lazyKernels ], lazyOn ctors unions -> Just (lazyKernelId n)
    _ -> Nothing


lazyKernelId :: String -> String
lazyKernelId n = "elm/core:Lazy." ++ n


-- | name, arity, ownership signature
lazyKernels :: [(String, Int, String)]
lazyKernels =
  [ ("makeLazy", 1, "o"), ("lazyValue", 1, "b") ]


lazyRuntime :: String
lazyRuntime =
  $(embedFiles [ "runtime/fic_lazy.h" ])


-- T1c-1: the MT text (Ficus.Mono.MtMode; the static test of a flagged count)
lazyRuntimeMt :: String
lazyRuntimeMt =
  $(embedFilesMt [ "runtime/fic_lazy.h" ])


-- | does the generated body call a kernel of Lazy?
lazyUsed :: String -> Bool
lazyUsed body = "fic_lazy_" `List.isInfixOf` body


-- | LAZY-1b: the JavaScript kernels (runtime/fic_lazy.js; Ficus.JsOverlay, row `Lazy`)
lazyJsKernel :: String
lazyJsKernel =
  $(embedFiles [ "runtime/fic_lazy.js" ])
