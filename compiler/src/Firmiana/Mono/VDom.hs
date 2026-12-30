{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.VDom
  ( vdomKernels
  , vdomSig
  , vdomTypeNames
  , vdomCName
  , vdomCodes
  , lazyArguments
  , staticViewId
  , onEventId
  , isStaticViewType
  , unfoldStaticView
  , staticViewOf
  )
  where


-- Firmiana DOM-a (docs/DOM-DESIGN.md): elm/virtual-dom, elm/html and elm/svg on the C path (runtime/fmn_vdom.h).
--
-- Kernels. elm/html and elm/svg call `Elm.Kernel.VirtualDom.node`, `attribute`, ... directly, so the kernel functions of
-- VirtualDom.js are kernels here by their default id (`elm/core:VirtualDom.<name>`, Firmiana.Mono.Kernel.directKernelIds); their
-- msg is a phantom, so no key is needed. The functions whose arguments are polymorphic values (`map`, `mapAttribute`, `on`,
-- `lazy` .. `lazy8`) are kernels by the id of their Elm wrapper instead (`elm/virtual-dom:VirtualDom.<name>`, like the map of
-- Json.Decode), so their key gives the classes of those values: `lazy` stores its arguments as words with a class code each,
-- `map` and `mapAttribute` keep the codes of the function's argument and result for the events of DOM-c. The scheme variables
-- of a key are in alphabetical order (`a` .. `h`, then `msg`).
--
-- Static views. `main : Html msg` (Elm's static program) becomes `staticView main$view`: right after the specializer has drained
-- the program, main's body moves into a value clone of its own and main's body is the call of this kernel on that global, the
-- shape of `Platform.worker init`. The C generator prints the HTML of the global (`fmn_vdom_print_html`) and exits.


import qualified Data.Map.Strict as Map

import Firmiana.Mono.Class (Class(..), Key(..))
import Firmiana.Mono.Ir


-- | (callee id, arity, ownership signature)
vdomKernels :: [(String, Int, String)]
vdomKernels =
  [ (core "text", 1, "b"), (core "node", 3, "bbb"), (core "nodeNS", 4, "bbbb"), (core "keyedNode", 3, "bbb"), (core "keyedNodeNS", 4, "bbbb")
  , (core "style", 2, "bb"), (core "property", 2, "bb"), (core "attribute", 2, "bb"), (core "attributeNS", 3, "bbb")
  , (core "noScript", 1, "b"), (core "noOnOrFormAction", 1, "b"), (core "noInnerHtmlOrFormAction", 1, "b")
  , (core "noJavaScriptUri", 1, "b"), (core "noJavaScriptOrHtmlUri", 1, "b"), (core "noJavaScriptOrHtmlJson", 1, "b")
  , (wrap "on", 2, "bb"), (wrap "map", 2, "bb"), (wrap "mapAttribute", 2, "bb")
  , (staticViewId, 1, "b"), ("firmiana:Browser.view", 1, "b"), ("firmiana:Browser.urlChange", 1, "b"), ("firmiana:Browser.urlRequest", 1, "b")      -- DOM-b, DOM-d: Firmiana.Mono.BrowserProgram
  , (onEventId, 7, "bbbbbbb")                                    -- DOM-c: the overlay's VirtualDom.on
  ]
  ++ [ (wrap (lazyName n), n + 1, 'b' : replicate n 'o') | n <- [1 .. 8] ]     -- the function borrowed, the arguments stored
  where
    core n = "elm/core:VirtualDom." ++ n
    wrap n = "elm/virtual-dom:VirtualDom." ++ n


-- | the variables of the types of lazy .. lazy8 that are the arguments' (`lazy : (a -> Node msg) -> a -> Node msg`)
lazyArguments :: [(String, Int)]
lazyArguments = [ ("elm/virtual-dom:VirtualDom." ++ lazyName n, i) | n <- [1 .. 8], i <- [0 .. n - 1] ]


lazyName :: Int -> String
lazyName n = if n == 1 then "lazy" else "lazy" ++ show n


vdomSig :: String -> Maybe String
vdomSig cid = Map.lookup cid vdomSigs


vdomSigs :: Map.Map String String
vdomSigs = Map.fromListWith (\_ first -> first) [ (i, s) | (i, _, s) <- vdomKernels ]


-- | the types declared with one constructor without fields that are built-in objects (reference classes, not enumerations)
vdomTypeNames :: [String]
vdomTypeNames = ["elm/virtual-dom:VirtualDom.Node", "elm/virtual-dom:VirtualDom.Attribute"]


staticViewId :: String
staticViewId = "firmiana:VirtualDom.staticView"


-- | DOM-c: in a project with elm/browser, VirtualDom.on is redirected to the overlay's `on` (overlay/FmnOverlayBrowser.elm), which
-- calls this kernel with the Handler and the Elm functions that read its decoded value (Tuple.first, Tuple.second, the Custom
-- record's fields), so the C runtime never needs the layouts of those values; the key's one variable is msg
-- (runtime/fmn_vdom.h fmn_vdom_on_ev)
onEventId :: String
onEventId = "author/project:FmnOverlayBrowser.onEvent"


-- | the C function of a kernel whose arguments are passed as they are (Nothing: map, mapAttribute, lazy; see vdomCodes)
vdomCName :: String -> Maybe String
vdomCName cid =
  lookup cid
    [ ("elm/core:VirtualDom.text", "fmn_vdom_text"), ("elm/core:VirtualDom.node", "fmn_vdom_node"), ("elm/core:VirtualDom.nodeNS", "fmn_vdom_node_ns")
    , ("elm/core:VirtualDom.keyedNode", "fmn_vdom_keyed"), ("elm/core:VirtualDom.keyedNodeNS", "fmn_vdom_keyed_ns")
    , ("elm/core:VirtualDom.style", "fmn_vdom_style"), ("elm/core:VirtualDom.property", "fmn_vdom_property")
    , ("elm/core:VirtualDom.attribute", "fmn_vdom_attribute"), ("elm/core:VirtualDom.attributeNS", "fmn_vdom_attribute_ns")
    , ("elm/core:VirtualDom.noScript", "fmn_vdom_no_script"), ("elm/core:VirtualDom.noOnOrFormAction", "fmn_vdom_no_on_or_form_action")
    , ("elm/core:VirtualDom.noInnerHtmlOrFormAction", "fmn_vdom_no_inner_html_or_form_action")
    , ("elm/core:VirtualDom.noJavaScriptUri", "fmn_vdom_no_js_uri"), ("elm/core:VirtualDom.noJavaScriptOrHtmlUri", "fmn_vdom_no_js_or_html_uri")
    , ("elm/core:VirtualDom.noJavaScriptOrHtmlJson", "fmn_vdom_no_js_or_html_json")
    , ("elm/virtual-dom:VirtualDom.on", "fmn_vdom_on")
    ]


-- | map and mapAttribute: the C function and the class codes of the key's two variables; lazyN: Left n (the codes of the first n)
vdomCodes :: String -> Maybe (Either Int String)
vdomCodes cid =
  case cid of
    "elm/virtual-dom:VirtualDom.map" -> Just (Right "fmn_vdom_map")
    "elm/virtual-dom:VirtualDom.mapAttribute" -> Just (Right "fmn_vdom_map_attribute")
    _ -> lookup cid [ ("elm/virtual-dom:VirtualDom." ++ lazyName n, Left n) | n <- [1 .. 8] ]


-- | is this (dealiased) type of main `VirtualDom.Node msg`: the module and type name of its constructor
isStaticViewType :: String -> String -> Bool
isStaticViewType home name = home == "elm/virtual-dom:VirtualDom" && name == "Node"


-- | main's body `e` becomes `staticView v` with a new value clone `v` (id given) whose body is `e`
unfoldStaticView :: CloneId -> CloneId -> Map.Map CloneId MDef -> Map.Map CloneId MDef
unfoldStaticView root v done =
  case Map.lookup root done of
    Just rd | Just body <- mdBody rd, mdKind rd /= Function ->
      let view = rd { mdClone = v, mdName = mdName rd ++ "View", mdLifted = Nothing }
          rd' = rd { mdBody = Just (MExpr (mRep body) (MCall (MExpr CRef (MKernel staticViewId (Key []))) [MExpr CRef (MGlobal v)])) }
      in Map.insert v view (Map.insert root rd' (Map.map (relift v) done))
    _ -> done
  where
    -- a lambda lifted out of main now belongs to the view's clone
    relift nv d = if mdLifted d == Just root then d { mdLifted = Just nv } else d


-- | the view's clone when main is a static view
staticViewOf :: Map.Map CloneId MDef -> CloneId -> Maybe MDef
staticViewOf byId root =
  case Map.lookup root byId >>= mdBody of
    Just (MExpr _ (MCall (MExpr _ (MKernel cid _)) [MExpr _ (MGlobal v)])) | cid == staticViewId -> Map.lookup v byId
    _ -> Nothing

