{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE QuasiQuotes #-}
module Firmiana.Reach
  ( reachable
  )
  where


-- Firmiana (COMPAT-2): the globals that a program reaches from given roots, over the dependency sets of the optimized graph (the walk
-- of Generate.JavaScript.addGlobal, without the order: Firmiana.Mono.ManagerOrder is the walk with it).


import qualified Data.Map as Map
import qualified Data.Set as Set

import qualified AST.Optimized as Opt
import qualified AST.Prim.Name as N
import qualified Elm.ModuleName as ModuleName


reachable :: Map.Map Opt.Global Opt.Node -> [Opt.Global] -> Set.Set Opt.Global
reachable graph = go Set.empty
  where
    go seen [] = seen
    go seen (global : rest)
      | Set.member global seen = go seen rest
      | otherwise = go (Set.insert global seen) (maybe [] (deps global) (Map.lookup global graph) ++ rest)

    deps (Opt.Global home _) node =
      case node of
        Opt.Define _ ds -> Set.toList ds
        Opt.DefineTailFunc _ _ ds -> Set.toList ds
        Opt.Ctor _ _ -> []
        Opt.Enum _ -> []
        Opt.Box -> [ Opt.Global ModuleName.basics N.identity ]
        Opt.Link linked -> [ linked ]
        Opt.Cycle _ _ _ ds -> Set.toList ds
        Opt.Manager effectsType ->
          map (Opt.Global home) $
            [ [N.ascii|init|], [N.ascii|onEffects|], [N.ascii|onSelfMsg|] ] ++
            case effectsType of
              Opt.Cmd -> [ [N.ascii|cmdMap|] ]
              Opt.Sub -> [ [N.ascii|subMap|] ]
              Opt.Fx -> [ [N.ascii|cmdMap|], [N.ascii|subMap|] ]
        Opt.Kernel _ ds -> Set.toList ds
        Opt.PortIncoming _ ds -> Set.toList ds
        Opt.PortOutgoing _ ds -> Set.toList ds
