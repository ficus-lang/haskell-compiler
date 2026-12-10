{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE OverloadedStrings #-}
module Ficus.JsDomPatch
  ( patchDom
  )
  where


-- Ficus (COMPAT-3): changes to elm/virtual-dom's kernel (Elm/Kernel/VirtualDom.js, versions 1.0.0 to 1.0.6), made when the
-- program is linked and only for a program that needs them: every other program's JavaScript stays Elm's byte for byte. A kernel
-- whose text is not the expected one stays Elm's too (all the edits of a change, or none).
--
-- Setter guards (#2032 #2060 #2144 #2245), for a program that reaches a property or attribute (VirtualDom.property, attribute,
-- attributeNS, Html.Attributes, Svg.Attributes): a property that the DOM refuses (className of an SVG element, type of a
-- textarea: getters only) is set as its attribute instead (class, for, else its own name), and an attribute name that the DOM
-- refuses ("", "a b") is skipped. Elm throws there, and the program stops; where Elm does not throw nothing changes.
-- The same guards are in the WebAssembly DOM layer (runtime/fic_wasm_dom.js, applyFacts).


import qualified Data.ByteString as BS
import qualified Data.Map as Map
import qualified Data.Set as Set

import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Elm.Kernel as K
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified Ficus.Reach as Reach



-- PATCH


patchDom :: Map.Map Opt.Global Opt.Node -> [ModuleName.Canonical] -> Map.Map Opt.Global Opt.Node
patchDom graph mains
  | not guards = graph
  | otherwise = Map.mapWithKey patchNode graph
  where
    reach = Set.toList (Reach.reachable graph [ Opt.Global home N.main | home <- mains ])
    guards = any setsFacts reach

    patchNode global node =
      case node of
        Opt.Kernel chunks deps | isVirtualDom global ->
          case guardChunks chunks of
            Just patched -> Opt.Kernel patched deps
            Nothing -> node
        _ -> node


-- a global that hands a property or an attribute to the kernel
setsFacts :: Opt.Global -> Bool
setsFacts (Opt.Global (ModuleName.Canonical p h) n) =
  case (Pkg.toChars p, Module.toChars h) of
    ("elm/virtual-dom", "VirtualDom") -> N.toChars n `elem` ["property", "attribute", "attributeNS"]
    ("elm/html", "Html.Attributes") -> True
    ("elm/svg", "Svg.Attributes") -> True
    _ -> False


isVirtualDom :: Opt.Global -> Bool
isVirtualDom (Opt.Global (ModuleName.Canonical p h) _) =
  p == Pkg.kernel && Module.toChars h `elem` ["VirtualDom", "Elm.Kernel.VirtualDom"]



-- CHUNKS


edits :: [(BS.ByteString, BS.ByteString)] -> [K.Chunk] -> Maybe [K.Chunk]
edits pairs chunks =
  foldl (\acc (old, new) -> acc >>= replaceOnce old new) (Just chunks) pairs


-- the one JS chunk that holds `old` (once in the whole kernel) gets `new` in its place
replaceOnce :: BS.ByteString -> BS.ByteString -> [K.Chunk] -> Maybe [K.Chunk]
replaceOnce old new chunks =
  if sum (map count chunks) /= 1 then Nothing else Just (map edit chunks)
  where
    count chunk =
      case chunk of
        K.JS js -> occurrences js
        _ -> 0

    occurrences :: BS.ByteString -> Int
    occurrences js =
      case BS.breakSubstring old js of
        (_, back) | BS.null back -> 0
                  | otherwise -> 1 + occurrences (BS.drop (BS.length old) back)

    edit chunk =
      case chunk of
        K.JS js | occurrences js == 1 ->
          let (front, back) = BS.breakSubstring old js in K.JS (front <> new <> BS.drop (BS.length old) back)
        _ -> chunk



-- SETTER GUARDS


guardChunks :: [K.Chunk] -> Maybe [K.Chunk]
guardChunks chunks =
  do  edited <- edits guardEdits chunks
      Just (edited ++ [K.JS guardFunctions])


guardEdits :: [(BS.ByteString, BS.ByteString)]
guardEdits =
  [ -- _VirtualDom_applyFacts: a property
    ( "&& (domNode[key] = value);"
    , "&& _VirtualDom_ficProp(domNode, key, value);"
    )
  , -- _VirtualDom_applyAttrs
    ( "? domNode.setAttribute(key, value)"
    , "? _VirtualDom_ficAttr(domNode, key, value)"
    )
  , -- _VirtualDom_applyAttrsNS
    ( "? domNode.setAttributeNS(namespace, key, value)"
    , "? _VirtualDom_ficAttrNS(domNode, namespace, key, value)"
    )
  ]


guardFunctions :: BS.ByteString
guardFunctions =
  "\n\n\n// Ficus (COMPAT-3): a property the DOM refuses is set as its attribute, an attribute name it refuses is skipped\n\
  \\n\
  \function _VirtualDom_ficProp(domNode, key, value)\n\
  \{\n\
  \\ttry { domNode[key] = value; }\n\
  \\tcatch (e)\n\
  \\t{\n\
  \\t\tvar name = key === 'className' ? 'class' : key === 'htmlFor' ? 'for' : key;\n\
  \\t\ttry { value === null || value === undefined ? domNode.removeAttribute(name) : domNode.setAttribute(name, value); } catch (e2) {}\n\
  \\t}\n\
  \}\n\
  \\n\
  \function _VirtualDom_ficAttr(domNode, key, value)\n\
  \{\n\
  \\ttry { domNode.setAttribute(key, value); } catch (e) {}\n\
  \}\n\
  \\n\
  \function _VirtualDom_ficAttrNS(domNode, namespace, key, value)\n\
  \{\n\
  \\ttry { domNode.setAttributeNS(namespace, key, value); } catch (e) {}\n\
  \}\n"
