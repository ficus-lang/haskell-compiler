{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Firmiana.Mono.HostApi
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


-- Firmiana GUI-R3a (gui-host docs/GUI-E-DESIGN.md, sections 1 and 2): the services of the GUI host as Tasks, the overlay module
-- `Firmiana.Host` (overlay/Firmiana/Host.fmn), for `.fmn` modules only. A module of that name in the project or in a package wins.
--
-- * C and WASM: `Firmiana.Host.call` is the host binding of W2b (Firmiana.Mono.WasmHost, runtime/fmn_host_task.h). `hostRedirect` makes it
--   the kernel `elm/core:Firmiana.Host.call` when the module has the type `Marker` with exactly the constructor `FmnHostBuiltin`.
-- * A program that no host runs (a native executable, a WASM command): `patchSched` makes the binding fail with `no-host: SERVICE`
--   instead of stopping the program. Only a program that makes a host binding gets the patched scheduler.
-- * JavaScript: runtime/fmn_host_call.js (Firmiana.JsOverlay, row `Firmiana.Host`).


import qualified Data.List as List
import qualified Data.Map as Map

import Data.List.Utils (breakOn)
import Firmiana.Mono.Embed (embedFiles)


hostModuleName :: String
hostModuleName = "Firmiana.Host"


-- | below the overlay directory
hostFileName :: FilePath
hostFileName = "Firmiana/Host.fmn"


hostSource :: String
hostSource =
  $(embedFiles [ "overlay/Firmiana/Host.fmn" ])


hostMarker :: String
hostMarker = "FmnHostBuiltin"


hostCallKernelId :: String
hostCallKernelId = "elm/core:Firmiana.Host.call"


-- | the kernel that a call of the overlay's function stands for; `ctors` gives the constructor names of a union
hostRedirect :: (u -> [String]) -> Map.Map String u -> String -> Maybe String
hostRedirect ctors unions cid =
  if cid == "author/project:Firmiana.Host.call" && fmap ctors (Map.lookup "author/project:Firmiana.Host.Marker" unions) == Just [hostMarker]
    then Just hostCallKernelId
    else Nothing


hostJsRuntime :: String
hostJsRuntime =
  $(embedFiles [ "runtime/fmn_host_call.js" ])


-- | runtime/fmn_sched.h whose host binding (kind 64) fails when no host takes it (runtime/fmn_host_task.h, fmn_host_absent)
patchSched :: String -> Either String String
patchSched text =
  do  t1 <- replaceOnce
              "static void fmn_sched_bind_async(fmn_proc *p, fmn_task_bind *b) {\n"
              "static void fmn_host_absent(fmn_proc *p, fmn_task_bind *b);       /* GUI-R3a: no host (fmn_host_task.h) */\nstatic void fmn_sched_bind_async(fmn_proc *p, fmn_task_bind *b) {\n"
              text
      replaceOnce
        "  case 64u: case 67u:"
        "  case 64u: fmn_host_absent(p, b); break;\n  case 67u:"
        t1
  where
    replaceOnce old new t =
      case breakOn old t of
        Just (a, b) | not (old `List.isInfixOf` b) -> Right (a ++ new ++ b)
        _ -> Left ("internal: HostApi: the scheduler text has not exactly one `" ++ takeWhile (/= '\n') old ++ "`")
