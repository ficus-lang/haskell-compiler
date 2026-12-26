{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
-- | Firmiana JS-c1 (docs/JS-VECTOR-DESIGN.md): the `Vector` row of the JavaScript overlay table (Firmiana.JsOverlay). Every kernel function of
-- overlay/Vector.elm, and the Elm-written loops whose callbacks may touch the vector they walk, go to the kind `any` kernels of
-- runtime/fmn_vector.js (version array handles). The rest (`sortBy`, `permute`, the member sorts) keep their Elm bodies on these kernels.
-- The marker is the type's constructor `FmnVectorBuiltin`, so a module `Vector` of the project is never redirected.
--
-- JS-c2 (sections 1 and 4): the typed element kinds. runtime/fmn_vector_kind.js is a template instantiated once per kind (separate source
-- text, so separate V8 feedback); an instance is a CHUNK that Generate.JavaScript emits once, after fmn_vector.js, when the first kernel
-- of that kind is reached (unreached kinds are not emitted). The kernels of a kind are the definitions `fmnVec_<kind>_<name>` appended
-- to the JavaScript copy of the overlay (the C overlay is unchanged), which Firmiana.JsVecElab writes where the element type is known.
module Firmiana.JsVector
  ( vectorRow
  , wordsRow
  , Chunk
  , kindKernels
  , kindName
  , sizedKind
  , kinds
  , kindChunk
  )
  where


import qualified Firmiana.Mono.Overlay as Overlay
import qualified Firmiana.Mono.Sized as Sized
import qualified Firmiana.Mono.VecView as VecView
import qualified Firmiana.TextScan as TextScan
import Firmiana.Mono.Embed (embedFiles)


-- | a runtime text emitted once before a kernel that needs it: id, text, globals emitted before it
type Chunk = (String, String, [(String, String, String)])


-- | (module, file, source, marker, runtime id, runtime text, globals emitted first, kernels: definition name, the chunks it needs and
-- JavaScript expression)
vectorRow :: (String, FilePath, String, String, String, String, [(String, String, String)], [(String, [Chunk], String)])
vectorRow =
  ( "Vector"
  , Overlay.vectorFileName
  , Overlay.vectorSource ++ kindDefinitions
  , Overlay.vectorMarker
  , "fmn_vector.js"
  , vectorJsKernel
    -- Maybe (get), Order (sortWith), the Utils kernel (Basics.compare: _Utils_cmp, _Utils_eqHelp, _Utils_Tuple2), the List kernel
  , [ ("elm/core", "Maybe", "Just"), ("elm/core", "Maybe", "Nothing"), ("elm/core", "Basics", "GT")
    , ("elm/core", "Basics", "compare"), ("elm/core", "List", "cons") ]
  , [ (k, kernelChunks k, "_FmnVec_any_" ++ k) | k <- kernels ]
    ++ [ (kindName kd k, [chunk kd], "_FmnVec_" ++ kd ++ "_" ++ k) | (kd, _) <- kinds, k <- kindKernels ]
  )


kernels :: [String]
kernels =
  [ "empty", "withCapacity", "length", "isEmpty", "singleton", "unsafeGet", "get", "set", "unsafeSet", "update", "swap", "unsafeSwap"
  , "push", "append", "slice", "fromList", "toList", "toIndexedList", "repeat", "initialize", "map", "indexedMap", "foldl", "foldr"
  , "filter", "sort", "sortWith", "sortPerm", "sortIdx" ]


-- | (H22-8) the row of the module Vector.Words (Firmiana.Mono.VecView): its kernels are of kind any, on runtime/fmn_vector_view.js; it shares
-- the runtime file of the Vector row (emitted once), and its marker is a value added to the JavaScript copy only
wordsRow :: (String, FilePath, String, String, [(String, [Chunk], String)])
wordsRow =
  ( "Vector.Words"
  , VecView.wordsFileName
  , VecView.wordsSource ++ "\n\n-- Firmiana H22-8: the marker of the overlay module (Firmiana.JsOverlay)\n" ++ wordsMarker ++ " : ()\n" ++ wordsMarker ++ " =\n    ()\n"
  , wordsMarker
  , [ (k, kernelChunks k, "_FmnVec_any_" ++ k) | k <- [ "toWord64s", "fromWord64s", "countBits" ] ]
  )
  where
    wordsMarker = "fmnVectorWordsBuiltin"


-- | the kind chunks a kernel of kind any needs (the kind of the vector it makes)
kernelChunks :: String -> [Chunk]
kernelChunks k =
  case k of
    "sortPerm" -> [chunk "f64"]
    "toWord64s" -> [viewChunk, chunk "u64"]      -- H22-8: the view kernels, emitted only with them
    "fromWord64s" -> [viewChunk, chunk "u8"]
    "countBits" -> [viewChunk]
    _ -> []


-- | (H22-8) the kernels of runtime/fmn_vector_view.js
viewChunk :: Chunk
viewChunk =
  ( "fmn_vector_view.js", $(embedFiles [ "runtime/fmn_vector_view.js" ]), [] )


vectorJsKernel :: String
vectorJsKernel =
  $(embedFiles [ "runtime/fmn_vector.js" ])



-- KINDS (JS-c2)


-- | the typed kinds and their buffers (section 1; `Bool` and `Char` stay `any`, Q4)
kinds :: [(String, String)]
kinds =
  [ ("f64", "Float64Array"), ("f32", "Float32Array"), ("i8", "Int8Array"), ("i16", "Int16Array"), ("i32", "Int32Array")
  , ("u8", "Uint8Array"), ("u16", "Uint16Array"), ("u32", "Uint32Array"), ("u64", "BigUint64Array") ]


sizedKind :: Sized.Sized -> String
sizedKind s =
  case s of
    Sized.I8 -> "i8"; Sized.I16 -> "i16"; Sized.I32 -> "i32"
    Sized.U8 -> "u8"; Sized.U16 -> "u16"; Sized.U32 -> "u32"; Sized.U64 -> "u64"
    Sized.F32 -> "f32"


-- | the kernels that have a copy per kind (`length` and `isEmpty` read only the handle; `sortPerm` gives f64 whatever it sorts)
kindKernels :: [String]
kindKernels =
  filter (`notElem` ["length", "isEmpty", "sortPerm", "toWord64s", "fromWord64s", "countBits"]) kernels


-- | the definition of the overlay's JavaScript copy that stands for a kernel of a kind
kindName :: String -> String -> String
kindName kd k =
  "fmnVec_" ++ kd ++ "_" ++ k


kindDefinitions :: String
kindDefinitions =
  "\n\n-- Firmiana JS-c2: the kernels of each typed element kind (Firmiana.JsVector, Firmiana.JsVecElab); JavaScript copy only\n"
  ++ concat [ "\n\n" ++ kindName kd k ++ " =\n    " ++ k ++ "\n" | (kd, _) <- kinds, k <- kindKernels ]


-- | (JS-c3) the chunk of a kind, for the port kernels of Firmiana.JsPorts
kindChunk :: String -> Chunk
kindChunk =
  chunk


-- | the instance of the template for a kind; Float32 elements print as C prints them (fmn_sized.js, reached through Float32.toString)
chunk :: String -> Chunk
chunk kd =
  ( "fmn_vector_" ++ kd ++ ".js"
  , instantiate (maybe (error ("Firmiana.JsVector: no kind " ++ kd)) id (lookup kd kinds))
  , if kd == "f32" then [ ("author/project", "Float32", "toString") ] else []
  )
  where
    -- T5-E1: one replacement after the other, on the String kernels (kd, tname and showOf hold no `$`, and no marker is a prefix
    -- of another, so this is the left to right substitution)
    instantiate tname =
      TextScan.replaceAll "$SHOW" showOf (TextScan.replaceAll "$T" tname (TextScan.replaceAll "$K" kd vectorKindTemplate))
    showOf =
      case kd of
        "f32" -> "function(ansi, x) { return _Debug_numberColor(ansi, _FmnSized_f32ToString(x)); }"
        "u64" -> "function(ansi, x) { return _Debug_numberColor(ansi, x + ''); }"
        _ -> "null"


vectorKindTemplate :: String
vectorKindTemplate =
  $(embedFiles [ "runtime/fmn_vector_kind.js" ])
