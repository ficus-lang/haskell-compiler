{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
-- | UTF8 (docs/notes/UTF8.md): the overlay module Utf8 (overlay/Utf8.fmn: `encode`, `decode`) and its three kernel functions on
-- runtime/fmn_utf8.h (JavaScript: runtime/fmn_utf8.js, the row of Firmiana.JsOverlay).
--
-- `decode` is written in Firmiana on two of them, so the runtime builds no `Result`: `scan` checks the bytes and counts their UTF-16
-- units, `fromScanned` makes the string from bytes that `scan` has accepted. Every kernel borrows its arguments (signature `b` of
-- Firmiana.Mono.Kernel.kernelSig; `s` for the scalar).
module Firmiana.Mono.Utf8
  ( utf8Kernels
  , utf8KernelId
  , utf8KernelPrefix
  , utf8ArgClasses
  , utf8CText
  , utf8RuntimeUsed
  , utf8Runtime
  , utf8JsRuntime
  , utf8ModuleId
  , utf8Marker
  , utf8FileName
  , utf8Source
  )
  where


import qualified Data.List as List

import Firmiana.Mono.Class (Class(..))
import Firmiana.Mono.Embed (embedFiles)


-- | name, arity and ownership signature of each kernel
utf8Kernels :: [(String, Int, String)]
utf8Kernels =
  [ ("encode", 1, "b"), ("scan", 1, "b"), ("fromScanned", 2, "sb") ]


utf8KernelPrefix :: String
utf8KernelPrefix = "elm/core:Utf8."


utf8KernelId :: String -> String
utf8KernelId n = utf8KernelPrefix ++ n


-- | the classes of the arguments of a kernel (Nothing: not one of them)
utf8ArgClasses :: String -> Maybe [Class]
utf8ArgClasses op =
  case op of
    "encode" -> Just [CRef]
    "scan" -> Just [CRef]
    "fromScanned" -> Just [CI64, CRef]
    _ -> Nothing


-- | the C expression of a call, given its argument atoms
utf8CText :: String -> [String] -> String
utf8CText op vs =
  case (op, vs) of
    ("encode", [s]) -> "fmn_utf_encode(" ++ s ++ ")"
    ("scan", [v]) -> "fmn_utf_scan(" ++ v ++ ")"
    ("fromScanned", [units, v]) -> "fmn_utf_string(" ++ units ++ ", " ++ v ++ ")"
    _ -> error ("Firmiana.Mono.Utf8: no kernel Utf8." ++ op ++ " of " ++ show (length vs) ++ " arguments")


-- | does the C text of a program call one of them? (Firmiana.Mono.CGen.Program then emits the Vector runtime and utf8Runtime)
utf8RuntimeUsed :: String -> Bool
utf8RuntimeUsed body =
  "fmn_utf_" `List.isInfixOf` body


utf8Runtime :: String
utf8Runtime =
  $(embedFiles [ "runtime/fmn_utf8.h" ])


utf8JsRuntime :: String
utf8JsRuntime =
  $(embedFiles [ "runtime/fmn_utf8.js" ])


-- | the id prefix of the definitions of the module (Firmiana.Mono.Spec.Resolve redirects them to the kernels)
utf8ModuleId :: String
utf8ModuleId = "author/project:Utf8."


-- | the definition that only the overlay's module has: without it `Utf8` is a module of the project's own
utf8Marker :: String
utf8Marker = "fmnUtf8Builtin"


-- | the module's file, written into elm-stuff/firmiana-overlay (and firmiana-overlay-js) (terminal Make)
utf8FileName :: FilePath
utf8FileName = "Utf8.fmn"


utf8Source :: String
utf8Source =
  $(embedFiles [ "overlay/Utf8.fmn" ])
