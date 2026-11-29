{-# OPTIONS_GHC -Wall #-}
module Nitpick.Extern
  ( reachedExterns
  )
  where


-- Ficus (FFI-a1, docs/FFI-DESIGN.md FFI-D9): the externs a JavaScript build reaches from its mains. The JavaScript backend has
-- no C FFI, so a build that reaches one is refused (Reporting.Exit.GenerateCFfi); an extern that no main reaches is allowed, so one
-- package can serve both backends.


import qualified Data.Map as Map
import qualified Data.Set as Set

import qualified AST.Extern as Extern
import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Elm.ModuleName as ModuleName


-- | `Module.name (C symbol sym)` of every extern reached from the given roots, in the order of the module names
reachedExterns :: Opt.GlobalGraph -> [Opt.Global] -> [String]
reachedExterns (Opt.GlobalGraph nodes _) roots =
  [ display g sym | g <- Set.toList (go Set.empty roots), Just (Opt.Define expr _) <- [Map.lookup g nodes], Just sym <- [optSymbol expr] ]
  where
    go seen gs =
      case gs of
        [] -> seen
        g : rest
          | Set.member g seen -> go seen rest
          | otherwise -> go (Set.insert g seen) (deps g ++ rest)
    deps g =
      case Map.lookup g nodes of
        Just (Opt.Define _ ds) -> Set.toList ds
        Just (Opt.DefineTailFunc _ _ ds) -> Set.toList ds
        Just (Opt.Cycle _ _ _ ds) -> Set.toList ds
        Just (Opt.Kernel _ ds) -> Set.toList ds
        Just (Opt.PortIncoming _ ds) -> Set.toList ds
        Just (Opt.PortOutgoing _ ds) -> Set.toList ds
        Just (Opt.Link l) -> [l]
        _ -> []
    display (Opt.Global (ModuleName.Canonical _ home) name) sym =
      Module.toChars home ++ "." ++ N.toChars name ++ " (C symbol " ++ sym ++ ")"


optSymbol :: Opt.Expr -> Maybe String
optSymbol expr =
  case expr of
    Opt.VarKernel home n -> Extern.symbolOf home n
    _ -> Nothing
