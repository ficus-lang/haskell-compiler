{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Firmiana.Mono.WasmHost
  ( hostKernels
  , isHostKernel
  , hostRuntime
  , hostUsed
  )
  where


-- W2b (docs/WASM-DESIGN.md section 1, "Asynchronous bindings"): the binding that the host answers (runtime/fmn_host_task.h; the WASM
-- side is runtime/fmn_wasm_host.h). Its first kernel is reached only from the test-only project module `FirmianaWasmHostTest`
-- (firmiana-tests/wasmports/host/src): its function `hostTask : String -> String -> Task String String` is the kernel by its id, as the
-- functions of overlay/FmnOverlayTime.elm are (Firmiana.Mono.Effects). GUI-R3a: the public way to the same binding is `Firmiana.Host.call`
-- (Firmiana.Mono.HostApi).


import qualified Data.List as List

import Firmiana.Mono.Embed (embedFiles)
import Firmiana.Mono.HostApi (hostCallKernelId)


hostTaskKernelId :: String
hostTaskKernelId = "author/project:FirmianaWasmHostTest.hostTask"


-- | id, arity, ownership signature (Firmiana.Mono.Kernel.kernelSig): the binding stores both Strings
hostKernels :: [(String, Int, String)]
hostKernels =
  [ (hostTaskKernelId, 2, "oo"), (hostCallKernelId, 2, "oo") ]


-- | a call of the kernel is `fmn_host_task(kind, request)` (Firmiana.Mono.CGen.Expr)
isHostKernel :: String -> Bool
isHostKernel n =
  n == hostTaskKernelId || n == hostCallKernelId


hostRuntime :: String
hostRuntime =
  $(embedFiles [ "runtime/fmn_host_task.h" ])


-- | does the generated body make a host binding?
hostUsed :: String -> Bool
hostUsed body = "fmn_host_task(" `List.isInfixOf` body
