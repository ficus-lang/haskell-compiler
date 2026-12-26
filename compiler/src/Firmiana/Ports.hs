{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE OverloadedStrings #-}
module Firmiana.Ports
  ( duplicateNames
  , duplicateProblem
  , scopes
  , scopeHelper
  , scopeInit
  )
  where


-- Firmiana (COMPAT-2): which ports belong to which program.
--
-- #1450: Elm's run time keeps all ports in one table by name, so two ports of one name make the JavaScript program throw at start
-- ("There can only be one port named ..."). The C and WebAssembly outputs refuse such a program when it is built.
--
-- #2357: several programs compiled into one JavaScript file share that table, so each program's `app.ports` had the ports of all of
-- them. Now a program has the ports that its own `main` reaches, as when it is compiled alone. A file with one program, or whose
-- programs reach the same ports, is byte for byte Elm's.


import qualified Data.ByteString.Builder as B
import qualified Data.List as List
import qualified Data.Map as Map
import qualified Data.Set as Set

import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Elm.ModuleName as ModuleName
import qualified Firmiana.Mono.ManagerOrder as ManagerOrder
import qualified Firmiana.Reach as Reach


-- | the port names that occur twice or more among the managers and ports of a program
duplicateNames :: [ManagerOrder.Entry] -> [String]
duplicateNames order =
  [ name | (name : _ : _) <- List.group (List.sort (concatMap portName order)) ]
  where
    portName entry =
      case entry of
        ManagerOrder.EPortOut name -> [name]
        ManagerOrder.EPortIn name -> [name]
        ManagerOrder.EManager _ -> []


-- | the ports of the program of the module `home`: (name, the module that declares it)
portsOf :: Map.Map Opt.Global Opt.Node -> [ModuleName.Canonical] -> [(N.Name, ModuleName.Canonical)]
portsOf graph homes =
  [ (name, home)
  | global@(Opt.Global home name) <- Set.toList (Reach.reachable graph [ Opt.Global h N.main | h <- homes ])
  , isPort (Map.lookup global graph)
  ]
  where
    isPort node =
      case node of
        Just (Opt.PortIncoming _ _) -> True
        Just (Opt.PortOutgoing _ _) -> True
        _ -> False


-- | the report for the names of `duplicateNames`, with the modules that declare them
duplicateProblem :: Opt.GlobalGraph -> [ModuleName.Canonical] -> [String] -> String
duplicateProblem (Opt.GlobalGraph graph _) mains names =
  "@@ DUPLICATE PORT NAME\n"
  ++ List.intercalate "\n" (map one names)
  ++ "\n\nThe ports of a program share one name space, whichever module declares them, so each name can be used only once.\n"
  ++ "(Elm's JavaScript stops at start with \"There can only be one port named ...\".) Rename one of them."
  where
    ports = portsOf graph mains
    one name =
      let modules = List.sort [ Module.toChars h | (n, ModuleName.Canonical _ h) <- ports, N.toChars n == name ]
      in "Several ports are named `" ++ name ++ "`: in the modules " ++ List.intercalate " and " modules ++ "."


-- | for each main of a JavaScript file that does not reach every port of the file: the names it does reach
scopes :: Map.Map Opt.Global Opt.Node -> [ModuleName.Canonical] -> Map.Map ModuleName.Canonical [N.Name]
scopes graph mains =
  case mains of
    _ : _ : _ ->
      let each = Map.fromList [ (home, map fst (portsOf graph [home])) | home <- mains ]
          total = Set.size (Set.fromList (concat (Map.elems each)))
      in Map.filter (\names -> Set.size (Set.fromList names) < total) each
    _ -> Map.empty


scopeHelper :: B.Builder
scopeHelper =
  "function _Firmiana_programPorts(names, init) {\n\
  \\treturn function(args) {\n\
  \\t\tvar app = init(args);\n\
  \\t\tif (app && app.ports) {\n\
  \\t\t\tvar ports = {}, found = false;\n\
  \\t\t\tfor (var key in app.ports) {\n\
  \\t\t\t\tif (names.indexOf(key) >= 0) { ports[key] = app.ports[key]; found = true; }\n\
  \\t\t\t}\n\
  \\t\t\tif (found) { app.ports = ports; } else { delete app.ports; }\n\
  \\t\t}\n\
  \\t\treturn app;\n\
  \\t};\n\
  \}\n"


-- | the `init` of a program, limited to its own ports
scopeInit :: [N.Name] -> B.Builder -> B.Builder
scopeInit names initial =
  "_Firmiana_programPorts([" <> mconcat (List.intersperse "," [ "'" <> N.toBuilder n <> "'" | n <- names ]) <> "], " <> initial <> ")"
