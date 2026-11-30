{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Ficus.Mono.WasmHost
  ( hostKernels
  , hostTaskKernelId
  , hostRuntime
  , hostUsed
  )
  where


-- W2b (docs/WASM-DESIGN.md section 1, "Asynchronous bindings"): the binding that the host answers (runtime/fic_host_task.h; the WASM
-- side is runtime/fic_wasm_host.h). The one kernel is reached only from the test-only project module `FicusWasmHostTest`
-- (ficus-tests/wasmports/host/src): its function `hostTask : String -> String -> Task String String` is the kernel by its id, as the
-- functions of overlay/FicOverlayTime.elm are (Ficus.Mono.Effects). No overlay and no public module has it; WEB-http, DOM and FFI-e2
-- will reach the same binding through their own kernels.


import qualified Data.List as List

import Ficus.Mono.Embed (embedFiles)


hostTaskKernelId :: String
hostTaskKernelId = "author/project:FicusWasmHostTest.hostTask"


-- | id, arity, ownership signature (Ficus.Mono.Kernel.kernelSig): the binding stores both Strings
hostKernels :: [(String, Int, String)]
hostKernels =
  [ (hostTaskKernelId, 2, "oo") ]


hostRuntime :: String
hostRuntime =
  $(embedFiles [ "runtime/fic_host_task.h" ])


-- | does the generated body make a host binding?
hostUsed :: String -> Bool
hostUsed body = "fic_host_task(" `List.isInfixOf` body
