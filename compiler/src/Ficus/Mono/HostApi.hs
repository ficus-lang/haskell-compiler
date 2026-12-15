{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Ficus.Mono.HostApi
  ( hostModuleName
  , hostFileName
  , hostSource
  , hostMarker
  , hostCallKernelId
  , hostRedirect
  , hostJsRuntime
  , patchSched
  )
  where


-- Ficus GUI-R3a (gui-host docs/GUI-E-DESIGN.md, sections 1 and 2): the services of the GUI host as Tasks, the overlay module
-- `Ficus.Host` (overlay/Ficus/Host.fic), for `.fic` modules only. A module of that name in the project or in a package wins.
--
-- * C and WASM: `Ficus.Host.call` is the host binding of W2b (Ficus.Mono.WasmHost, runtime/fic_host_task.h). `hostRedirect` makes it
--   the kernel `elm/core:Ficus.Host.call` when the module has the type `Marker` with exactly the constructor `FicHostBuiltin`.
-- * A program that no host runs (a native executable, a WASM command): `patchSched` makes the binding fail with `no-host: SERVICE`
--   instead of stopping the program. Only a program that makes a host binding gets the patched scheduler.
-- * JavaScript: runtime/fic_host_call.js (Ficus.JsOverlay, row `Ficus.Host`).


import qualified Data.List as List
import qualified Data.Map as Map

import Data.List.Utils (breakOn)
import Ficus.Mono.Embed (embedFiles)


hostModuleName :: String
hostModuleName = "Ficus.Host"


-- | below the overlay directory
hostFileName :: FilePath
hostFileName = "Ficus/Host.fic"


hostSource :: String
hostSource =
  $(embedFiles [ "overlay/Ficus/Host.fic" ])


hostMarker :: String
hostMarker = "FicHostBuiltin"


hostCallKernelId :: String
hostCallKernelId = "elm/core:Ficus.Host.call"


-- | the kernel that a call of the overlay's function stands for; `ctors` gives the constructor names of a union
hostRedirect :: (u -> [String]) -> Map.Map String u -> String -> Maybe String
hostRedirect ctors unions cid =
  if cid == "author/project:Ficus.Host.call" && fmap ctors (Map.lookup "author/project:Ficus.Host.Marker" unions) == Just [hostMarker]
    then Just hostCallKernelId
    else Nothing


hostJsRuntime :: String
hostJsRuntime =
  $(embedFiles [ "runtime/fic_host_call.js" ])


-- | runtime/fic_sched.h whose host binding (kind 64) fails when no host takes it (runtime/fic_host_task.h, fic_host_absent)
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "static void fic_sched_bind_async(fic_proc *p, fic_task_bind *b) {\n"
              "static void fic_host_absent(fic_proc *p, fic_task_bind *b);       /* GUI-R3a: no host (fic_host_task.h) */\nstatic void fic_sched_bind_async(fic_proc *p, fic_task_bind *b) {\n"
              text
      replaceOnce
        "  case 64u: case 67u:"
        "  case 64u: fic_host_absent(p, b); break;\n  case 67u:"
        t1
  where
    replaceOnce old new t =
      case breakOn old t of
        Just (a, b) | not (old `List.isInfixOf` b) -> Right (a ++ new ++ b)
        _ -> Left ("internal: HostApi: the scheduler text has not exactly one `" ++ takeWhile (/= '\n') old ++ "`")
