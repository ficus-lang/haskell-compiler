{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Firmiana.Mono.WebHttp
  ( httpKernels
  , httpSendKernelId
  , httpRuntime
  , httpUsed
  , nativeRefusal
  )
  where


-- WEB-http (docs/WEB-KERNELS-AUDIT.md section 2): elm/http on the WASM target.
--
-- In a build to C, elm/http 2.x is the core package core-packages/elm/http/Http.fmn (Firmiana.CorePackages): Elm's Http module with
-- Expect, Resolver, Body and Part as Elm types (Elm's are kernel objects), the Response and its headers' Dict built in Elm as
-- elm/http's kernel builds them, and one kernel, `Http.fmnSend : (String -> Task Never ()) -> Bytes -> Task x Bytes`, whose Elm body
-- is never used (as FirmianaWasmHostTest.hostTask, Firmiana.Mono.WasmHost). Its C is runtime/fmn_http.h: a binding that the WASM reactor
-- parks in W2b's token table and the shim answers with an XMLHttpRequest (runtime/fmn_wasm_http.h, runtime/fmn_wasm_http.js).
-- A JavaScript build keeps Elm's package and kernel. Native C has no host for it: `nativeRefusal` stops the build (NATIVE-http, a
-- later slice, would use libcurl).


import qualified Data.List as List

import Firmiana.Mono.Embed (embedFiles)


httpSendKernelId :: String
httpSendKernelId = "elm/http:Http.fmnSend"


-- | id, arity, ownership signature (Firmiana.Mono.Kernel.kernelSig): the binding stores both the progress function and the request
httpKernels :: [(String, Int, String)]
httpKernels =
  [ (httpSendKernelId, 2, "oo") ]


httpRuntime :: String
httpRuntime =
  $(embedFiles [ "runtime/fmn_http.h" ])


-- | does the generated body make an Http request?
httpUsed :: String -> Bool
httpUsed body = "fmn_http_send(" `List.isInfixOf` body


-- | the refusal of a build that is not for WASM (an executable for this machine, or C output without --target=wasm) of a program
-- that makes Http requests
nativeRefusal :: String -> Maybe String
nativeRefusal text
  | httpUsed text =
      Just $ "@@ HTTP WITHOUT A BROWSER\n"
        ++ "This program makes HTTP requests with elm/http, which works in a browser page (WASM, or JavaScript output).\n"
        ++ "Native executables and C output have no HTTP client yet. Build the page instead:\n"
        ++ "\n"
        ++ "    fmn make src/Main.fmn --output=index.html --target=wasm\n"
        ++ "\n"
        ++ "or JavaScript with --output=main.js."
  | otherwise = Nothing
