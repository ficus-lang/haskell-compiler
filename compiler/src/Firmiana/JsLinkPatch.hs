{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE OverloadedStrings #-}
module Firmiana.JsLinkPatch
  ( selfLinks
  )
  where


-- Firmiana (COMPAT-2, #2149): in a `Browser.application`, Elm's kernel hands a clicked link to `onUrlRequest` only when the anchor has
-- no `target`, so `target "_self"`, which means the same as no target, reloaded the page. The kernel's test now lets "_self" (any
-- case, as HTML) through too; the WebAssembly shim (runtime/fmn_wasm_shim.js, divertHrefToApp) has the same test. Only a program
-- that reaches `Browser.application`, the one user of the handler, gets the changed kernel: every other file is byte for byte Elm's.


import qualified Data.ByteString as BS
import qualified Data.Map as Map
import qualified Data.Set as Set

import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Elm.Kernel as K
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified Firmiana.Reach as Reach


selfLinks :: Map.Map Opt.Global Opt.Node -> [ModuleName.Canonical] -> Map.Map Opt.Global Opt.Node
selfLinks graph mains
  | any isApplication (Set.toList (Reach.reachable graph [ Opt.Global home N.main | home <- mains ])) = Map.map patchNode graph
  | otherwise = graph
  where
    isApplication (Opt.Global (ModuleName.Canonical p h) n) =
      N.toChars n == "application" && Module.toChars h == "Browser" && Pkg.toChars p == "elm/browser"


patchNode :: Opt.Node -> Opt.Node
patchNode node =
  case node of
    Opt.Kernel chunks deps -> Opt.Kernel (map patchChunk chunks) deps
    _ -> node


patchChunk :: K.Chunk -> K.Chunk
patchChunk chunk =
  case chunk of
    K.JS javascript ->
      case BS.breakSubstring before javascript of
        (front, back) | not (BS.null back) -> K.JS (front <> after <> BS.drop (BS.length before) back)
        _ -> chunk
    _ -> chunk
  where
    -- elm/browser 1.0.0 to 1.0.2, Elm/Kernel/Browser.js, divertHrefToApp
    before = "event.button < 1 && !domNode.target && "
    after = "event.button < 1 && (!domNode.target || /^_self$/i.test(domNode.target)) && "
