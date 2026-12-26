{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.JsElab.Stamp
  ( stampName
  , stamp
  , isRefusal
  , refusalText
  , allowed
  )
  where


-- Firmiana.JsElab: the stamp node of an elaborated module and which calls the JavaScript output allows.


import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import qualified AST.Optimized as Opt
import qualified AST.Prim.Name as N
import qualified Elm.ModuleName as ModuleName
import qualified Firmiana.JsEqCheck as EqCheck
import qualified AST.Prim.Module as Module

import Firmiana.JsElab.Base (fromChars)



-- THE OBJECT GRAPH


stampName :: N.Name
stampName =
  fromChars "$jsElab2"


refusalPrefix :: String
refusalPrefix = "$jsRefuse$"


-- | the stamp, a refusal marker for each constrained call that was not elaborated, and (JS-d3) the facts of the `eq`
-- check (nodes nothing depends on: the JavaScript output never emits them)
stamp :: ModuleName.Canonical -> [String] -> [EqCheck.Fact] -> Opt.LocalGraph -> Opt.LocalGraph
stamp home refusals facts (Opt.LocalGraph main nodes fields) =
  Opt.LocalGraph main (foldr (\n -> Map.insert (Opt.Global home n) (Opt.Define Opt.Unit Set.empty)) nodes names) fields
  where
    names = stampName : map (fromChars . (refusalPrefix ++)) refusals ++ zipWith EqCheck.factName [1 ..] facts


isRefusal :: N.Name -> Bool
isRefusal name =
  refusalPrefix `List.isPrefixOf` N.toChars name


refusalText :: N.Name -> String
refusalText name =
  drop (length refusalPrefix) (N.toChars name)


-- | may the JavaScript output keep this refused node?  Only a constrained definition (a function, not a marker) of a
-- stamped module that only stamped modules refer to: every call of it was elaborated (rule 1).  (JS-d3) The module may
-- be one of a package: its nodes and its stamp are in the graph of the packages.
allowed :: Map.Map Opt.Global Opt.Node -> Map.Map Module.Name Opt.LocalGraph -> Opt.Global -> Bool
allowed foreignNodes locals global@(Opt.Global home@(ModuleName.Canonical _ m) _) =
  Maybe.fromMaybe False $
    do  (nodes, node0) <-
          case Map.lookup m locals of
            Just (Opt.LocalGraph _ ns _) | Map.member global ns -> fmap ((,) ns) (Map.lookup global ns)
            _ -> fmap ((,) foreignNodes) (Map.lookup global foreignNodes)
        -- (JS-d2) a recursive definition (a member that calls itself at its own type) is a link to its cycle
        let node = case node0 of { Opt.Link g -> Map.findWithDefault node0 g nodes; _ -> node0 }
        return (stampedHome home && isDefinition node && all foreignOk (Map.toList foreignNodes) && all localOk (Map.elems locals))
  where
    stampedHome h@(ModuleName.Canonical _ hm) =
      Map.member (Opt.Global h stampName) foreignNodes
        || maybe False (\(Opt.LocalGraph _ ns _) -> Map.member (Opt.Global h stampName) ns) (Map.lookup hm locals)

    isDefinition node =
      case node of
        Opt.Define (Opt.Function _ _) _ -> True
        Opt.DefineTailFunc _ _ _ -> True
        Opt.Cycle _ _ _ _ -> True
        Opt.Define _ _ -> False
        _ -> False

    foreignOk (Opt.Global h _, node) =
      not (refersTo node) || stampedHome h

    localOk (Opt.LocalGraph _ nodes _) =
      stamped nodes || not (any refersTo (Map.elems nodes))

    stamped nodes =
      any (\(Opt.Global _ n) -> n == stampName) (Map.keys nodes)

    refersTo node =
      Set.member global (depsOf node)


depsOf :: Opt.Node -> Set.Set Opt.Global
depsOf node =
  case node of
    Opt.Define _ deps -> deps
    Opt.DefineTailFunc _ _ deps -> deps
    Opt.Cycle _ _ _ deps -> deps
    Opt.PortIncoming _ deps -> deps
    Opt.PortOutgoing _ deps -> deps
    _ -> Set.empty
