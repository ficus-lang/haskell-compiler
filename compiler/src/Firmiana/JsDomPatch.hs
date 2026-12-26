{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE OverloadedStrings #-}
module Firmiana.JsDomPatch
  ( patchDom
  , recoverJs
  , recoverWasm
  )
  where


-- Firmiana (COMPAT-3): changes to elm/virtual-dom's kernel (Elm/Kernel/VirtualDom.js, versions 1.0.0 to 1.0.6), made when the
-- program is linked and only for a program that needs them: every other program's JavaScript stays Elm's byte for byte. A kernel
-- whose text is not the expected one stays Elm's too (all the edits of a change, or none).
--
-- Setter guards (#2032 #2060 #2144 #2245), for a program that reaches a property or attribute (VirtualDom.property, attribute,
-- attributeNS, Html.Attributes, Svg.Attributes): a property that the DOM refuses (className of an SVG element, type of a
-- textarea: getters only) is set as its attribute instead (class, for, else its own name), and an attribute name that the DOM
-- refuses ("", "a b") is skipped. Elm throws there, and the program stops; where Elm does not throw nothing changes.
-- The same guards are in the WebAssembly DOM layer (runtime/fmn_wasm_dom.js, applyFacts).
--
-- Outside changes, for a browser program (Browser.sandbox, element, document, application): browser extensions change the DOM
-- that Elm patches (a translator puts <font> elements in the place of text nodes, a password manager adds its own elements to a
-- form, others remove, move or wrap elements), and Elm, which finds a patch's node by child positions, throws or patches the
-- wrong node. Here every node that the kernel renders or virtualizes is marked as the program's own (a WeakSet), and before the
-- patches are placed (_VirtualDom_addDomNodesHelp) each node on their way must have the children its old virtual node rendered:
-- own nodes, each of its virtual node's kind (text, or an element of its tag), as many as there are (the program's root may have
-- foreign ones after them: extensions add theirs to document.body). Else that node's children are rendered again from the old
-- virtual node (foreign ones go) and the patches are placed there. Elm's patching is unchanged: only a node that fails the test
-- is touched. The WebAssembly DOM layer has the same rule (runtime/fmn_wasm_dom_mend.js), with its own record of the children.
-- The kernel's field and enum numbers that the new code needs are learned from its text (anchors).
--
-- The recovery has a switch, `fmn make --dom-recover=on|off` (FIRMIANA_DOM_RECOVER=1 or 0): off by default for JavaScript, on
-- for WebAssembly. Measured in Chrome (firmiana-tests/compat3/bench, a 1,000-row table updated 1,000 times and a keyed list of
-- 1,000 reordered 1,000 times, against ficus 47a468e6): +27% and +34% on JavaScript, +9% on WebAssembly. The setter guards
-- have no switch (no measurable cost).
--
-- Two bugs of Elm's patching (KEYED-1, docs/notes/KEYED-1.md), repaired without a switch:
--   A, for a program that reaches a keyed node (VirtualDom.keyedNode, keyedNodeNS; so Html.Keyed, Svg.Keyed): with duplicate keys
--      _VirtualDom_diffKeyedKids compares with the key of an earlier pass at the last new child, and an old child stays on the page
--      (1.0.0 and 1.0.1: a wrong page with unique keys too, which 1.0.2 repaired in part).
--   B, for a program that reaches a lazy node (VirtualDom.lazy to lazy8; so Html.Lazy, Svg.Lazy): a thunk's patch has no DOM node,
--      so when the lazy node becomes another element the new one is lost, if its keyed entry moves in that update or if it is the
--      program's root.
-- Elm's debugger uses both kinds of node itself: it does not count, so a program has the same repairs with and without --debug.
-- The WebAssembly DOM layer draws both cases right too (runtime/fmn_vdom_diff.h, locate in runtime/fmn_wasm_dom.js).


import qualified Data.ByteString as BS
import qualified Data.Map as Map
import qualified Data.Maybe as Maybe
import qualified Data.Set as Set
import System.Environment (lookupEnv)
import System.IO.Unsafe (unsafePerformIO)

import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.Name as N
import qualified Elm.Kernel as K
import qualified Elm.ModuleName as ModuleName
import qualified Elm.Package as Pkg
import qualified Firmiana.Reach as Reach



-- PATCH


patchDom :: Maybe Bool -> Map.Map Opt.Global Opt.Node -> [ModuleName.Canonical] -> Map.Map Opt.Global Opt.Node
patchDom switch graph mains
  | not (guards || recover || keyed || lazy) = graph
  | otherwise = Map.mapWithKey patchNode graph
  where
    reach = Set.toList (Reach.reachable graph [ Opt.Global home N.main | home <- mains ])
    guards = any setsFacts reach
    recover = recoverJs switch && any isBrowserProgram reach
    own = Set.toList (Reach.reachable (Map.filterWithKey (\global _ -> not (isDebugger global)) graph) [ Opt.Global home N.main | home <- mains ])
    keyed = any (isVirtualDomValue ["keyedNode", "keyedNodeNS"]) own
    lazy = any (isVirtualDomValue ["lazy", "lazy2", "lazy3", "lazy4", "lazy5", "lazy6", "lazy7", "lazy8"]) own

    patchNode global node =
      case node of
        Opt.Kernel chunks deps | isVirtualDom global ->
          let
            step ok change cs = if ok then maybe cs id (change cs) else cs
          in
          Opt.Kernel (step recover recoverChunks (step lazy lazyChunks (step keyed keyedChunks (step guards guardChunks chunks)))) deps
        _ -> node


-- FIRMIANA_DOM_RECOVER, for a build whose switch is Nothing (no --dom-recover, the dev server)
{-# NOINLINE domRecover #-}
domRecover :: Maybe String
domRecover = unsafePerformIO (lookupEnv "FIRMIANA_DOM_RECOVER")


-- | the switch: --dom-recover as given to make, else FIRMIANA_DOM_RECOVER, else the default of the target
recoverJs :: Maybe Bool -> Bool
recoverJs switch = Maybe.fromMaybe (domRecover == Just "1") switch


recoverWasm :: Maybe Bool -> Bool
recoverWasm switch = Maybe.fromMaybe (domRecover /= Just "0") switch


-- the programs that patch the DOM (elm/browser's Browser.sandbox, element, document, application)
isBrowserProgram :: Opt.Global -> Bool
isBrowserProgram (Opt.Global (ModuleName.Canonical p h) n) =
  Pkg.toChars p == "elm/browser" && Module.toChars h == "Browser"
    && N.toChars n `elem` ["sandbox", "element", "document", "application"]


-- a global that hands a property or an attribute to the kernel
setsFacts :: Opt.Global -> Bool
setsFacts (Opt.Global (ModuleName.Canonical p h) n) =
  case (Pkg.toChars p, Module.toChars h) of
    ("elm/virtual-dom", "VirtualDom") -> N.toChars n `elem` ["property", "attribute", "attributeNS"]
    ("elm/html", "Html.Attributes") -> True
    ("elm/svg", "Svg.Attributes") -> True
    _ -> False


-- one of these values of elm/virtual-dom's module VirtualDom
isVirtualDomValue :: [String] -> Opt.Global -> Bool
isVirtualDomValue names (Opt.Global (ModuleName.Canonical p h) n) =
  Pkg.toChars p == "elm/virtual-dom" && Module.toChars h == "VirtualDom" && N.toChars n `elem` names


-- elm/browser's debugger: its kernel, the only way from a program to the Debugger modules (Generate.JavaScript.isDebugger)
isDebugger :: Opt.Global -> Bool
isDebugger (Opt.Global (ModuleName.Canonical _ h) _) =
  Module.toString h == Module.kernelToString Module.kernel_debugger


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


-- `new` goes before `old`, which one JS chunk holds once (in the whole kernel)
insertBefore :: BS.ByteString -> [K.Chunk] -> [K.Chunk] -> Maybe [K.Chunk]
insertBefore old new chunks =
  do  _ <- replaceOnce old old chunks
      Just (concatMap insert chunks)
  where
    insert chunk =
      case chunk of
        K.JS js | BS.isInfixOf old js ->
          let (front, back) = BS.breakSubstring old js in K.JS front : new ++ [K.JS back]
        _ -> [chunk]



-- KEYED AND LAZY NODES (KEYED-1)


-- A: the branch "remove x, insert y" needs a next new child, else yNextKey is an earlier pass's
-- in 1.0.0 and 1.0.1 newMatch and oldMatch are an earlier pass's too (with unique keys as well): they get the text of 1.0.2
keyedChunks :: [K.Chunk] -> Maybe [K.Chunk]
keyedChunks chunks =
  do  edited <- edits [ ("if (xNext && xNextKey === yNextKey)", "if (xNext && yNext && xNextKey === yNextKey)") ] chunks
      case replaceOnce oldText oldText edited of
        Nothing -> Just edited
        Just _ -> edits [ ("\t\t// check if keys match", "\t\tvar newMatch = undefined;\n\t\tvar oldMatch = undefined;\n\n\t\t// check if keys match") ] edited
  where
    oldText = "var newMatch = xKey === yNextKey;"


-- B, in _VirtualDom_addDomNodesHelp: a thunk's patch gets its DOM node as the others do, so _VirtualDom_applyPatchesHelp returns
-- the node that takes its place
lazyChunks :: [K.Chunk] -> Maybe [K.Chunk]
lazyChunks chunks =
  do  table <- learn [ ("domNode", "\t\t\tpatch.", " = domNode;\n\t\t\tpatch.") ] chunks
      new <- instantiate table "patch.__domNode = domNode;\n\t\t\t"
      insertBefore "_VirtualDom_addDomNodes(domNode, vNode." new chunks



-- SETTER GUARDS


guardChunks :: [K.Chunk] -> Maybe [K.Chunk]
guardChunks chunks =
  do  edited <- edits guardEdits chunks
      Just (edited ++ [K.JS guardFunctions])


guardEdits :: [(BS.ByteString, BS.ByteString)]
guardEdits =
  [ -- _VirtualDom_applyFacts: a property
    ( "&& (domNode[key] = value);"
    , "&& _VirtualDom_fmnProp(domNode, key, value);"
    )
  , -- _VirtualDom_applyAttrs
    ( "? domNode.setAttribute(key, value)"
    , "? _VirtualDom_fmnAttr(domNode, key, value)"
    )
  , -- _VirtualDom_applyAttrsNS
    ( "? domNode.setAttributeNS(namespace, key, value)"
    , "? _VirtualDom_fmnAttrNS(domNode, namespace, key, value)"
    )
  ]


guardFunctions :: BS.ByteString
guardFunctions =
  "\n\n\n// Firmiana (COMPAT-3): a property the DOM refuses is set as its attribute, an attribute name it refuses is skipped\n\
  \\n\
  \function _VirtualDom_fmnProp(domNode, key, value)\n\
  \{\n\
  \\ttry { domNode[key] = value; }\n\
  \\tcatch (e)\n\
  \\t{\n\
  \\t\tvar name = key === 'className' ? 'class' : key === 'htmlFor' ? 'for' : key;\n\
  \\t\ttry { value === null || value === undefined ? domNode.removeAttribute(name) : domNode.setAttribute(name, value); } catch (e2) {}\n\
  \\t}\n\
  \}\n\
  \\n\
  \function _VirtualDom_fmnAttr(domNode, key, value)\n\
  \{\n\
  \\ttry { domNode.setAttribute(key, value); } catch (e) {}\n\
  \}\n\
  \\n\
  \function _VirtualDom_fmnAttrNS(domNode, namespace, key, value)\n\
  \{\n\
  \\ttry { domNode.setAttributeNS(namespace, key, value); } catch (e) {}\n\
  \}\n"
-- RECOVERY (outside DOM changes)


-- the kernel's fields and enums that the recovery code names, learned from the text around them in _VirtualDom_render and
-- _VirtualDom_addDomNodesHelp (a kernel numbers them by first use): (name, text before, text after); every match must agree
anchors :: [(BS.ByteString, BS.ByteString, BS.ByteString)]
anchors =
  [ ("2_THUNK", "\tif (tag === ", ")\n\t{\n\t\treturn _VirtualDom_render(vNode.")
  , ("2_TEXT", "\tif (tag === ", ")\n\t{\n\t\treturn _VirtualDom_doc.createTextNode(vNode.")
  , ("2_CUSTOM", "\tif (tag === ", ")\n\t{\n\t\tvar domNode = vNode.")
  , ("2_TAGGER", "while (subNode.$ === ", ")")
  , ("2_NODE", "_VirtualDom_render(tag === ", " ? kids[i]")
  , ("node", "var subNode = vNode.", ";")
  , ("tag", "_VirtualDom_doc.createElement(vNode.", ")")
  , ("kids", "for (var kids = vNode.", ", i = 0;")
  ]


learn :: [(BS.ByteString, BS.ByteString, BS.ByteString)] -> [K.Chunk] -> Maybe (Map.Map BS.ByteString K.Chunk)
learn places chunks =
  Map.fromList <$> mapM one places
  where
    windows = zip3 chunks (drop 1 chunks) (drop 2 chunks)
    one (name, before, after) =
      case [ hole | (K.JS a, hole, K.JS b) <- windows, BS.isSuffixOf before a, BS.isPrefixOf after b, isHole hole ] of
        hole : rest | all (same hole) rest -> Just (name, hole)
        _ -> Nothing
    isHole c = case c of { K.JsField _ -> True; K.JsEnum _ -> True; _ -> False }
    same x y = case (x, y) of { (K.JsField a, K.JsField b) -> a == b; (K.JsEnum a, K.JsEnum b) -> a == b; _ -> False }


-- kernel text with __name placeholders -> chunks (Nothing: a name the table lacks)
instantiate :: Map.Map BS.ByteString K.Chunk -> BS.ByteString -> Maybe [K.Chunk]
instantiate table = go
  where
    go text =
      case BS.breakSubstring "__" text of
        (front, back) | BS.null back -> Just [K.JS front]
                      | otherwise ->
                          let (name, rest) = BS.span isNameByte (BS.drop 2 back) in
                          do  hole <- Map.lookup name table
                              more <- go rest
                              Just (K.JS front : hole : more)
    isNameByte w = (w >= 0x30 && w <= 0x39) || (w >= 0x41 && w <= 0x5A) || (w >= 0x61 && w <= 0x7A) || w == 0x5F


recoverChunks :: [K.Chunk] -> Maybe [K.Chunk]
recoverChunks chunks =
  do  table <- learn anchors chunks
      edited <- edits recoverEdits chunks
      functions <- instantiate table recoverFunctions
      Just (edited ++ functions)


recoverEdits :: [(BS.ByteString, BS.ByteString)]
recoverEdits =
  [ -- every rendered node is the program's own
    ( "function _VirtualDom_render(vNode, eventNode)"
    , "function _VirtualDom_render(vNode, eventNode)\n{\n\tvar domNode = _VirtualDom_fmnRender(vNode, eventNode);\n\t_VirtualDom_fmnOwn.add(domNode);\n\treturn domNode;\n}\n\nfunction _VirtualDom_fmnRender(vNode, eventNode)"
    )
  , -- so is every virtualized one (the program's node at the start, document.body)
    ( "function _VirtualDom_virtualize(node)"
    , "function _VirtualDom_virtualize(node)\n{\n\t_VirtualDom_fmnOwn.add(node);\n\treturn _VirtualDom_fmnVirtualize(node);\n}\n\nfunction _VirtualDom_fmnVirtualize(node)"
    )
  , -- _VirtualDom_addDomNodesHelp: the children of a node on the patches' way, before their positions are used
    ( "var childNodes = domNode.childNodes;"
    , "_VirtualDom_fmnKids(domNode, vNode, eventNode);\n\tvar childNodes = domNode.childNodes;"
    )
  , -- _VirtualDom_applyPatches: the root
    ( "_VirtualDom_addDomNodes(rootDomNode, oldVirtualNode, patches, eventNode);"
    , "_VirtualDom_fmnTop = rootDomNode;\n\t_VirtualDom_addDomNodes(rootDomNode, oldVirtualNode, patches, eventNode);"
    )
  ]


recoverFunctions :: BS.ByteString
recoverFunctions =
  "\n\n\n// Firmiana (COMPAT-3): DOM changes made outside the program (browser extensions) are undone where the patches go\n\
  \\n\
  \var _VirtualDom_fmnOwn = new WeakSet();\n\
  \var _VirtualDom_fmnTop;\n\
  \\n\
  \function _VirtualDom_fmnSame(domNode, vNode)\n\
  \{\n\
  \\tif (!domNode || !_VirtualDom_fmnOwn.has(domNode))\n\
  \\t{\n\
  \\t\treturn false;\n\
  \\t}\n\
  \\twhile (vNode && (vNode.$ === __2_TAGGER || vNode.$ === __2_THUNK))\n\
  \\t{\n\
  \\t\tvNode = vNode.__node;\n\
  \\t}\n\
  \\treturn !vNode || (vNode.$ === __2_TEXT\n\
  \\t\t? domNode.nodeType !== 1\n\
  \\t\t: domNode.nodeType === 1 && (vNode.$ === __2_CUSTOM || domNode.nodeName.toLowerCase() === vNode.__tag.toLowerCase()));\n\
  \}\n\
  \\n\
  \function _VirtualDom_fmnKids(domNode, vNode, eventNode)\n\
  \{\n\
  \\tvar vKids = vNode.__kids;\n\
  \\tvar keyed = vNode.$ !== __2_NODE;\n\
  \\tvar childNodes = domNode.childNodes;\n\
  \\tvar top = domNode === _VirtualDom_fmnTop;\n\
  \\tvar same = top ? childNodes.length >= vKids.length : childNodes.length === vKids.length;\n\
  \\tfor (var j = 0; same && j < vKids.length; j++)\n\
  \\t{\n\
  \\t\tsame = _VirtualDom_fmnSame(childNodes[j], keyed ? vKids[j].b : vKids[j]);\n\
  \\t}\n\
  \\tif (same)\n\
  \\t{\n\
  \\t\treturn;\n\
  \\t}\n\
  \\tfor (var j = childNodes.length; j--; )\n\
  \\t{\n\
  \\t\tif (!top || j < vKids.length || _VirtualDom_fmnOwn.has(childNodes[j]))\n\
  \\t\t{\n\
  \\t\t\tdomNode.removeChild(childNodes[j]);\n\
  \\t\t}\n\
  \\t}\n\
  \\tvar end = domNode.firstChild;\n\
  \\tfor (var j = 0; j < vKids.length; j++)\n\
  \\t{\n\
  \\t\tdomNode.insertBefore(_VirtualDom_render(keyed ? vKids[j].b : vKids[j], eventNode), end);\n\
  \\t}\n\
  \}\n"
