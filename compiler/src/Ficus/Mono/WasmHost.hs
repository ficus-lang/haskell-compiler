{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Ficus.Mono.WasmHost
  ( hostKernels
  , isHostKernel
  , hostRuntime
  , hostUsed
  )
  where


-- W2b (docs/WASM-DESIGN.md section 1, "Asynchronous bindings"): the binding that the host answers (runtime/fic_host_task.h; the WASM
-- side is runtime/fic_wasm_host.h). Its first kernel is reached only from the test-only project module `FicusWasmHostTest`
-- (ficus-tests/wasmports/host/src): its function `hostTask : String -> String -> Task String String` is the kernel by its id, as the
-- functions of overlay/FicOverlayTime.elm are (Ficus.Mono.Effects). GUI-R3a: the public way to the same binding is `Ficus.Host.call`
-- (Ficus.Mono.HostApi).


import qualified Data.List as List

import Ficus.Mono.Embed (embedFiles)
import Ficus.Mono.HostApi (hostCallKernelId)


hostTaskKernelId :: String
hostTaskKernelId = "author/project:FicusWasmHostTest.hostTask"


-- | id, arity, ownership signature (Ficus.Mono.Kernel.kernelSig): the binding stores both Strings
hostKernels :: [(String, Int, String)]
hostKernels =
  [ (hostTaskKernelId, 2, "oo"), (hostCallKernelId, 2, "oo") ]


-- | a call of the kernel is `fic_host_task(kind, request)` (Ficus.Mono.CGen.Expr)
isHostKernel :: String -> Bool
isHostKernel n =
  n == hostTaskKernelId || n == hostCallKernelId


hostRuntime :: String
hostRuntime =
  $(embedFiles [ "runtime/fic_host_task.h" ])


-- | does the generated body make a host binding?
hostUsed :: String -> Bool
hostUsed body = "fic_host_task(" `List.isInfixOf` body
