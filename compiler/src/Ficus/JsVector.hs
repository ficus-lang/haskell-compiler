{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
-- | Ficus JS-c1 (docs/JS-VECTOR-DESIGN.md): the `Vector` row of the JavaScript overlay table (Ficus.JsOverlay). Every kernel function of
-- overlay/Vector.elm, and the Elm-written loops whose callbacks may touch the vector they walk, go to the kind `any` kernels of
-- runtime/fic_vector.js (version array handles). The rest (`sortBy`, `permute`, the member sorts) keep their Elm bodies on these kernels.
-- The marker is the type's constructor `FicVectorBuiltin`, so a module `Vector` of the project is never redirected.
module Ficus.JsVector
  ( vectorRow
  )
  where


import qualified Ficus.Mono.Overlay as Overlay
import Ficus.Mono.Embed (embedFiles)


-- | (module, file, source, marker, runtime id, runtime text, globals emitted first, kernels: definition name and JavaScript expression)
vectorRow :: (String, FilePath, String, String, String, String, [(String, String, String)], [(String, String)])
vectorRow =
  ( "Vector"
  , Overlay.vectorFileName
  , Overlay.vectorSource
  , Overlay.vectorMarker
  , "fic_vector.js"
  , vectorJsKernel
    -- Maybe (get), Order (sortWith), the Utils kernel (Basics.compare: _Utils_cmp, _Utils_eqHelp, _Utils_Tuple2), the List kernel
  , [ ("elm/core", "Maybe", "Just"), ("elm/core", "Maybe", "Nothing"), ("elm/core", "Basics", "GT")
    , ("elm/core", "Basics", "compare"), ("elm/core", "List", "cons") ]
  , [ (k, "_FicVec_any_" ++ k) | k <- kernels ]
  )


kernels :: [String]
kernels =
  [ "empty", "withCapacity", "length", "isEmpty", "singleton", "unsafeGet", "get", "set", "unsafeSet", "update", "swap", "unsafeSwap"
  , "push", "append", "slice", "fromList", "toList", "toIndexedList", "repeat", "initialize", "map", "indexedMap", "foldl", "foldr"
  , "filter", "sort", "sortWith", "sortPerm", "sortIdx" ]


vectorJsKernel :: String
vectorJsKernel =
  $(embedFiles [ "runtime/fic_vector.js" ])
