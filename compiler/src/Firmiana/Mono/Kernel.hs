{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE PatternGuards #-}
module Firmiana.Mono.Kernel
  ( kernelArity
  , forcedExact
  , directKernelIds
  , kernelSig
  , kernelResultBorrowed
  , takeKernel, unsafeGetKernel, unsafeSetKernel, applyOwnKernel
  , vectorKernels, vectorKernelId, takeFor, isTakeKernel, setOfTake, updateKernels
  )
  where


import qualified Data.Map.Strict as Map

import qualified AST.Extern as Extern
import qualified Firmiana.Mono.BrowserTable as BrowserTable
import qualified Firmiana.Mono.ExternTask as ExternTask
import Firmiana.Mono.Class (AppClass(..), Key(..), KeyPart(..))
import Firmiana.Mono.Derived (hashKernelId)
import Firmiana.Mono.Effects (effectKernels, leafHome, portOf)
import Firmiana.Mono.Concurrent (concKernelId, concKernels)
import Firmiana.Mono.Lazy (lazyKernelId, lazyKernels)
import Firmiana.Mono.Cell (cellKernelId, cellKernels)
import Firmiana.Mono.WasmHost (hostKernels)
import Firmiana.Mono.WebHttp (httpKernels)
import Firmiana.Mono.WebFile (fileKernels)
import Firmiana.Mono.VDom (lazyArguments, vdomKernels, vdomSig)
import qualified Firmiana.Mono.Sized as Sized
import Firmiana.Mono.WebMisc (webKernels)
import Firmiana.Mono.BrowserFx (browserFxKernels)
import Firmiana.Mono.VecView (viewKernels)
import Firmiana.Mono.Utf8 (utf8Kernels, utf8KernelId)


-- Firmiana, stage (iii) slice 1: the kernel table (decision A2).
--
-- A callee in this table has no specialized Elm body: the specializer keeps the call as `MKernel id key`
-- and `Generate.C` maps it to a runtime function or an inline C operator by id and key. Every other callee
-- is an ordinary definition and is cloned from its Elm body. The table is a fixed list in the compiler,
-- not a recorder flag: the recorder cannot know which functions the runtime implements, the table is
-- needed anyway to lower the call, and an unknown `Elm.Kernel` reference in a body is reported by name.
-- It grows slice by slice (the 16 target programs give the first version).


-- | arity of a kernel function by callee id
kernelArity :: String -> Maybe Int
kernelArity cid =
  case Sized.sizedKernelArity cid of
    Just n -> Just n
    Nothing | Just _ <- leafHome cid -> Just 1          -- E1 step 2: the leaf constructor of an effect manager (Firmiana.Mono.Effects)
    Nothing | Just _ <- portOf cid -> Just 1            -- E2 step 7: a port (the leaf of its manager)
    Nothing | Just (n, _) <- Extern.parseCalleeId cid -> Just n     -- FFI-a1: a pure extern (AST.Extern)
    Nothing | Just (n, _) <- ExternTask.parseCalleeId cid -> Just n     -- FFI-e1: an extern task (Firmiana.Mono.ExternTask)
    Nothing -> kernelArityTable cid


kernelArityTable :: String -> Maybe Int
kernelArityTable cid = Map.lookup cid arityTable


-- CS-9: the tables are values of the module, made once, and maps. Of two rows for one kernel the first counts
arityTable :: Map.Map String Int
arityTable =
  Map.fromListWith (\_ first -> first) $
    [ ("elm/core:Basics.add", 2), ("elm/core:Basics.sub", 2), ("elm/core:Basics.mul", 2), ("elm/core:Basics.mulRound53", 2)
    , ("elm/core:Basics.fdiv", 2), ("elm/core:Basics.idiv", 2), ("elm/core:Basics.pow", 2)
    , ("elm/core:Basics.negate", 1), ("elm/core:Basics.modBy", 2), ("elm/core:Basics.remainderBy", 2)
    , ("elm/core:Basics.gt", 2), ("elm/core:Basics.ge", 2), ("elm/core:Basics.lt", 2), ("elm/core:Basics.le", 2)
    , ("elm/core:Basics.eq", 2), ("elm/core:Basics.neq", 2)
    , ("elm/core:Basics.and", 2), ("elm/core:Basics.or", 2), ("elm/core:Basics.not", 1)
    , ("elm/core:Basics.compare", 2)
    , (hashKernelId, 1)                  -- A4b: the structural hash at the key's exact type (Firmiana.Mono.Derived)
    , ("elm/core:Basics.toFloat", 1), ("elm/core:Basics.round", 1), ("elm/core:Basics.floor", 1), ("elm/core:Basics.ceiling", 1)
    , ("elm/core:Basics.truncate", 1), ("elm/core:Basics.sqrt", 1), ("elm/core:Basics.log", 1), ("elm/core:Basics.logBase", 2), ("elm/core:Basics.xor", 2)
    , ("elm/core:Basics.sin", 1), ("elm/core:Basics.cos", 1), ("elm/core:Basics.tan", 1), ("elm/core:Basics.asin", 1)
    , ("elm/core:Basics.acos", 1), ("elm/core:Basics.atan", 1), ("elm/core:Basics.atan2", 2)
    , ("elm/core:Basics.isNaN", 1), ("elm/core:Basics.isInfinite", 1), ("elm/core:Basics.e", 0), ("elm/core:Basics.pi", 0)
    , ("elm/core:Bitwise.and", 2), ("elm/core:Bitwise.or", 2), ("elm/core:Bitwise.xor", 2), ("elm/core:Bitwise.complement", 1)
    , ("elm/core:Bitwise.shiftLeftBy", 2), ("elm/core:Bitwise.shiftRightBy", 2), ("elm/core:Bitwise.shiftRightZfBy", 2)
    , ("elm/core:Bitwise64.and", 2), ("elm/core:Bitwise64.or", 2), ("elm/core:Bitwise64.xor", 2), ("elm/core:Bitwise64.complement", 1)
    , ("elm/core:Bitwise64.shiftLeftBy", 2), ("elm/core:Bitwise64.shiftRightBy", 2), ("elm/core:Bitwise64.shiftRightZfBy", 2)
    , ("elm/core:Basics.append", 2), ("elm/core:List.cons", 2), ("elm/core:List.reverse", 1)      -- RT-PERF2 4: runtime/fmn_list.h
    , ("elm/core:Elm.JsArray.empty", 0), ("elm/core:Elm.JsArray.singleton", 1), ("elm/core:Elm.JsArray.length", 1)
    , ("elm/core:Elm.JsArray.initialize", 3), ("elm/core:Elm.JsArray.initializeFromList", 2)
    , ("elm/core:Elm.JsArray.unsafeGet", 2), ("elm/core:Elm.JsArray.unsafeSet", 3), ("elm/core:Elm.JsArray.push", 2)
    , ("elm/core:Elm.JsArray.unsafeTake", 2)       -- not in elm/core: the Rc pass makes it from an unsafeGet (S6, `takeKernel`)
    , ("elm/core:Elm.JsArray.foldl", 3), ("elm/core:Elm.JsArray.foldr", 3), ("elm/core:Elm.JsArray.map", 2)
    , ("elm/core:Elm.JsArray.indexedMap", 3), ("elm/core:Elm.JsArray.slice", 3), ("elm/core:Elm.JsArray.appendN", 3)
    , ("elm/core:String.length", 1), ("elm/core:String.slice", 3), ("elm/core:String.cons", 2), ("elm/core:String.join", 2)
    , ("elm/core:String.words", 1), ("elm/core:String.toUpper", 1), ("elm/core:String.toLower", 1), ("elm/core:String.map", 2)
    , ("elm/core:String.foldl", 3), ("elm/core:String.foldr", 3), ("elm/core:Char.toCode", 1)
    , ("elm/core:Char.toUpper", 1), ("elm/core:Char.toLower", 1), ("elm/core:String.fromList", 1)
    , ("elm/core:String.append", 2), ("elm/core:String.contains", 2), ("elm/core:String.startsWith", 2), ("elm/core:String.endsWith", 2)
    , ("elm/core:String.indexes", 2), ("elm/core:String.indices", 2), ("elm/core:String.split", 2), ("elm/core:String.lines", 1), ("elm/core:String.reverse", 1)
    , ("elm/core:String.trim", 1), ("elm/core:String.trimLeft", 1), ("elm/core:String.trimRight", 1), ("elm/core:String.uncons", 1)
    , ("elm/core:String.filter", 2), ("elm/core:String.any", 2), ("elm/core:String.all", 2), ("elm/core:String.toInt", 1), ("elm/core:String.toFloat", 1)
    , ("elm/core:Char.fromCode", 1), ("elm/core:Char.toLocaleUpper", 1), ("elm/core:Char.toLocaleLower", 1)
    , ("elm/parser:Parser.Advanced.isSubString", 5), ("elm/parser:Parser.Advanced.findSubString", 5), ("elm/parser:Parser.Advanced.isSubChar", 3)
    , ("elm/parser:Parser.Advanced.isAsciiCode", 3), ("elm/parser:Parser.Advanced.chompBase10", 2)
    , ("elm/parser:Parser.Advanced.consumeBase", 3), ("elm/parser:Parser.Advanced.consumeBase16", 2)
    , ("elm/core:Debug.todo", 1)
    , ("elm/core:String.fromInt", 1), ("elm/core:String.fromFloat", 1)
    , ("elm/core:Debug.log", 2), ("elm/core:Debug.toString", 1)
    , ("firmiana:Debug.hush", 1)      -- ONCE-c (Firmiana.Mono.Once): not in elm/core
    , ("elm/core:Platform.worker", 1)
    , ("elm/core:Platform.Cmd.none", 0), ("elm/core:Platform.Sub.none", 0)
    ]
    ++ jsonKernels ++ bytesKernels ++ regexKernels ++ [ (vectorKernelId n, k) | (n, k, _) <- vectorKernels ++ viewKernels ]     -- H22-8: the views
    ++ [ (utf8KernelId n, k) | (n, k, _) <- utf8Kernels ]      -- UTF8: the module Utf8 (Firmiana.Mono.Utf8)
    ++ [ (n, k) | (n, k, _) <- effectKernels ]      -- E1: the scheduler and platform kernels (Firmiana.Mono.Effects)
    ++ [ (concKernelId n, k) | (n, k, _) <- concKernels ]      -- T1a: Concurrent (Firmiana.Mono.Concurrent)
    ++ [ (lazyKernelId n, k) | (n, k, _) <- lazyKernels ]      -- LAZY-1a: Lazy (Firmiana.Mono.Lazy)
    ++ [ (cellKernelId n, k) | (n, k, _) <- cellKernels ]      -- T5-rules4: the self-hosted compiler's cell (Firmiana.Mono.Cell)
    ++ [ (n, k) | (n, k, _) <- webKernels ]      -- WEB-misc: elm/url, Bytes.getHostEndianness (Firmiana.Mono.WebMisc)
    ++ [ (n, k) | (n, k, _) <- hostKernels ]      -- W2b: the host binding of the test-only module (Firmiana.Mono.WasmHost)
    ++ [ (n, k) | (n, k, _) <- httpKernels ]      -- WEB-http: Http.fmnSend of the core package elm/http (Firmiana.Mono.WebHttp)
    ++ [ (n, k) | (n, k, _) <- fileKernels ]      -- WEB-file: the kernels of the core package elm/file (Firmiana.Mono.WebFile)
    ++ [ (n, k) | (n, k, _) <- browserFxKernels ]      -- DOM-d: elm/browser's effect modules and navigation (Firmiana.Mono.BrowserFx)
    ++ [ (n, k) | (n, k, _) <- vdomKernels ]      -- DOM-a: elm/virtual-dom (Firmiana.Mono.VDom, runtime/fmn_vdom.h)


-- elm/json (runtime/fmn_json.h). The functions of Json.Encode and Json.Decode that are kernel functions in Elm are kernels here by the
-- id of their Elm wrapper; `Json.Encode.list`, `array`, `set`, `object`, `dict` and `Json.Decode.array`, `keyValuePairs`, `map3` to
-- `map8` are written in Elm (overlay/FmnOverlayJson.elm) on top of the five kernels declared there.
jsonKernels :: [(String, Int)]
jsonKernels =
  [ ("elm/json:Json.Encode.encode", 2), ("elm/json:Json.Encode.string", 1), ("elm/json:Json.Encode.int", 1), ("elm/json:Json.Encode.float", 1)
      , ("elm/json:Json.Encode.bool", 1), ("elm/json:Json.Encode.null", 0) ]
  ++ [ ("author/project:FmnOverlayJson.arrayFrom", 1), ("author/project:FmnOverlayJson.objectFrom", 2), ("author/project:FmnOverlayJson.objectKeys", 0)
      , ("author/project:FmnOverlayJson.objectValues", 1), ("author/project:FmnOverlayJson.arrayAsList", 1) ]
  ++ [ ("elm/json:Json.Decode.string", 0), ("elm/json:Json.Decode.bool", 0), ("elm/json:Json.Decode.int", 0), ("elm/json:Json.Decode.float", 0)
      , ("elm/json:Json.Decode.value", 0), ("elm/json:Json.Decode.null", 1), ("elm/json:Json.Decode.list", 1), ("elm/json:Json.Decode.field", 2)
      , ("elm/json:Json.Decode.index", 2), ("elm/json:Json.Decode.oneOf", 1), ("elm/json:Json.Decode.map", 2), ("elm/json:Json.Decode.map2", 3)
      , ("elm/json:Json.Decode.decodeString", 2), ("elm/json:Json.Decode.decodeValue", 2), ("elm/json:Json.Decode.succeed", 1)
      , ("elm/json:Json.Decode.fail", 1), ("elm/json:Json.Decode.andThen", 2) ]


-- elm/bytes (runtime/fmn_bytes.h). `Bytes.Decode` is written in Elm (overlay/FmnOverlayBytes.elm) on top of the readers declared
-- there: a failed read gives the offset -1 and a placeholder value (`failure`), so no exception is needed.
bytesKernels :: [(String, Int)]
bytesKernels =
  [ ("elm/bytes:Bytes.width", 1), ("elm/bytes:Bytes.Encode.encode", 1), ("elm/bytes:Bytes.Encode.getStringWidth", 1) ]
  ++ [ ("author/project:FmnOverlayBytes.wrap", 1), ("author/project:FmnOverlayBytes.unwrap", 1), ("author/project:FmnOverlayBytes.failure", 1)
      , ("author/project:FmnOverlayBytes.readI8", 2), ("author/project:FmnOverlayBytes.readU8", 2), ("author/project:FmnOverlayBytes.readI16", 3)
      , ("author/project:FmnOverlayBytes.readU16", 3), ("author/project:FmnOverlayBytes.readI32", 3), ("author/project:FmnOverlayBytes.readU32", 3)
      , ("author/project:FmnOverlayBytes.readF32", 3), ("author/project:FmnOverlayBytes.readF64", 3), ("author/project:FmnOverlayBytes.readBytes", 3)
      , ("author/project:FmnOverlayBytes.readString", 3) ]


-- elm/regex (runtime/fmn_regex.h). The functions of the package are written in Elm (overlay/FmnOverlayRegex.elm) on the nine kernels
-- declared there: the compiled program (a `Regex`), one search (`exec`, giving a vector of offsets) and text by byte offsets.
regexKernels :: [(String, Int)]
regexKernels =
  [ ("author/project:FmnOverlayRegex.compile", 2), ("author/project:FmnOverlayRegex.valid", 1), ("author/project:FmnOverlayRegex.groups", 1)
  , ("author/project:FmnOverlayRegex.exec", 4), ("author/project:FmnOverlayRegex.found", 1), ("author/project:FmnOverlayRegex.cap", 2)
  , ("author/project:FmnOverlayRegex.slice", 3), ("author/project:FmnOverlayRegex.size", 1), ("author/project:FmnOverlayRegex.advance", 2) ]


-- The flat Vector (V1, docs/STAGE4-V1.md; runtime/fmn_vector.h; the Elm side is overlay/Vector.elm): name, arity and ownership
-- signature of each intrinsic. Every one has a single type variable, the element type, and is keyed by the EXACT element type
-- (`forcedExact`; the `Element` mark of Firmiana.Mono.Marks carries that to every function that touches the elements), because the
-- elements are stored flat in the layout of that type.
--   FIX3: `unsafeSet` and `unsafeSwap` are `set` and `swap` for an index that is in range by construction (the overlay's `update` and
--   `filter` test it): no range test on the fast path. `repeat n x` is a fill loop (the empty vector for n <= 0; x is consumed).
--   set, swap, push consume the vector (in place when unique) and the element they store; append consumes its first vector and
--   borrows the second; slice consumes its vector (in place when it is unique, V4 step 4: docs/STAGE4-FIX1.md); unsafeGet returns a borrowed element (`kernelResultBorrowed`); unsafeTake is made by the Rc pass from an
--   unsafeGet (`takeFor`): the element is moved out of a unique vector, the result is owned, the vector is only borrowed.
vectorKernels :: [(String, Int, String)]
vectorKernels =
  [ ("empty", 0, ""), ("withCapacity", 1, "s"), ("length", 1, "b"), ("unsafeGet", 2, "sb"), ("unsafeTake", 2, "sb")
  , ("set", 3, "soo"), ("swap", 3, "sso"), ("push", 2, "oo"), ("slice", 3, "sso"), ("append", 2, "ob")
  , ("unsafeSet", 3, "soo"), ("unsafeSwap", 3, "sso"), ("repeat", 2, "so")
  , ("fromList", 1, "b"), ("toList", 1, "b")
  , ("sort", 1, "o"), ("sortPerm", 1, "b"), ("sortIdx", 2, "bo"), ("sortWith", 2, "bo") ]       -- H21: Powersort (runtime/fmn_sort.h); sort and sortIdx consume (in place when unique)


vectorKernelId :: String -> String
vectorKernelId n = "elm/core:Vector." ++ n


-- | variables of kernel functions keyed by their exact type even though the scheme does not say so
-- (the Printed roots of Firmiana.Mono.Marks: a printer is generated per type; the element type of a Vector intrinsic)
forcedExact :: String -> Int -> Bool
forcedExact cid ix =
  (cid, ix) `elem` [("elm/core:Debug.log", 0), ("elm/core:Debug.toString", 0)]
  -- R2c-small 5: the constant of a decoder is compared by the `==` of its exact type
  || (cid, ix) `elem` [("elm/json:Json.Decode.succeed", 0), ("elm/json:Json.Decode.null", 0)]
  -- DOM-b, FLAGS-DOC: the flags of Browser.element, document and application, decoded by the port decoder of their exact type
  || (cid, ix) `elem` BrowserTable.flagsVariables
  -- COMPAT-FIX2: the arguments of Html.Lazy, compared field by field when they are records (Firmiana.Mono.CGen.LazyShape)
  || (cid, ix) `elem` lazyArguments
  || (ix == 0 && cid `elem` [ vectorKernelId n | (n, _, _) <- vectorKernels ])


-- | the table ids that `Elm.Kernel.<module>.<name>` written directly in a package body may stand for (the wrappers of elm/core
-- are named `elm/core:<module>.<name>`; the kernels of other packages are called from the module that declares the wrapper)
directKernelIds :: String -> String -> [String]
directKernelIds m n =
  case m of
    "Parser" -> [ "elm/parser:Parser.Advanced." ++ n ]
    "Bytes" -> [ "elm/bytes:Bytes." ++ n, "elm/bytes:Bytes.Encode." ++ n ]
    "Url" -> [ "elm/url:Url." ++ n ]      -- WEB-misc
    _ -> [ "elm/core:" ++ m ++ "." ++ n ]



-- | the ownership signature of a kernel (STAGE4-PLAN section 8): one letter per argument, `s` an argument that is never a
-- reference (no count), `b` a reference argument the kernel only borrows (the caller keeps its count and drops it after the
-- call), `o` a reference argument the kernel consumes (stores it, returns it or drops it, on every path). Where an argument can be
-- of a scalar class at one key and of a reference class at another (the `a` of `foldl`) the letter says what it is when it is a
-- reference. The result is always owned, except for the kernels in `kernelResultBorrowed`. The defaults are: every
-- reference argument borrowed, so a kernel that is not listed is `bbb..`.
-- The table is checked against the arities of `kernelArity` when the Rc pass starts (a missing entry is an error of the compiler).
kernelSig :: String -> Key -> Maybe String
kernelSig cid key =
  case (cid, key) of
    _ | Just sg <- Sized.sizedKernelSig cid -> Just sg
    _ | Just sg <- vdomSig cid -> Just sg          -- DOM-a (Firmiana.Mono.VDom)
    _ | Just _ <- leafHome cid -> Just "o"
    _ | Just (isOut, _) <- portOf cid -> Just (if isOut then "b" else "o")     -- E2: the value is encoded at once; the tagger is stored
    _ | Just (n, _) <- Extern.parseCalleeId cid -> Just (replicate n 'b')     -- FFI-a1 (FFI-D3): every argument of an extern is borrowed
    _ | Just (n, _) <- ExternTask.parseCalleeId cid -> Just (replicate n 'b')     -- FFI-e1: the helper counts the Strings it keeps
    ("elm/core:Basics.append", Key [ByApp AStr]) -> Just "bb"
    ("elm/core:Basics.append", _) -> Just "bo"           -- xs is copied (its elements are dup'd), ys becomes the tail of the result
    _ -> Map.lookup cid sigTable


sigTable :: Map.Map String String
sigTable =
  Map.fromListWith (\_ first -> first) $
      [ ("elm/core:List.cons", "oo")
      , ("elm/core:List.reverse", "o")           -- RT-PERF2 4: the list is consumed (its cells are reused while they have one owner)
      -- Elm.JsArray: the array of unsafeSet and push is consumed (updated in place when unique, S6; copied until then); the
      -- element of singleton, unsafeSet and push is stored; unsafeGet returns a borrowed element (the pass adds the count)
      , ("elm/core:Elm.JsArray.empty", ""), ("elm/core:Elm.JsArray.singleton", "o"), ("elm/core:Elm.JsArray.length", "b")
      , ("elm/core:Elm.JsArray.initialize", "ssb"), ("elm/core:Elm.JsArray.initializeFromList", "sb")
      , ("elm/core:Elm.JsArray.unsafeGet", "sb"), ("elm/core:Elm.JsArray.unsafeSet", "soo"), ("elm/core:Elm.JsArray.push", "oo")
      -- unsafeTake (S6): the element is MOVED out of a unique array (the result is owned), the array is only borrowed
      , ("elm/core:Elm.JsArray.unsafeTake", "sb")
      , ("elm/core:Elm.JsArray.foldl", "bob"), ("elm/core:Elm.JsArray.foldr", "bob"), ("elm/core:Elm.JsArray.map", "bb")
      , ("elm/core:Elm.JsArray.indexedMap", "bsb"), ("elm/core:Elm.JsArray.slice", "ssb"), ("elm/core:Elm.JsArray.appendN", "sbb")
      -- String and Char: every string is borrowed, the results are new strings (or counted copies)
      , ("elm/core:String.length", "b"), ("elm/core:String.slice", "ssb"), ("elm/core:String.cons", "sb"), ("elm/core:String.join", "bb")
      , ("elm/core:String.words", "b"), ("elm/core:String.toUpper", "b"), ("elm/core:String.toLower", "b"), ("elm/core:String.map", "bb")
      , ("elm/core:String.foldl", "bob"), ("elm/core:String.foldr", "bob"), ("elm/core:String.fromList", "b")
      , ("firmiana:String.appendL", "ob"), ("firmiana:String.appendR", "bo"), ("firmiana:String.appendLR", "oo"), ("firmiana:String.joinR", "bo")     -- STR-4 (Firmiana.Mono.StrAppend)
      , ("elm/core:String.append", "bb"), ("elm/core:String.contains", "bb"), ("elm/core:String.startsWith", "bb")
      , ("elm/core:String.endsWith", "bb"), ("elm/core:String.indexes", "bb"), ("elm/core:String.indices", "bb")
      , ("elm/core:String.split", "bb"), ("elm/core:String.lines", "b"), ("elm/core:String.reverse", "b"), ("elm/core:String.trim", "b")
      , ("elm/core:String.trimLeft", "b"), ("elm/core:String.trimRight", "b"), ("elm/core:String.uncons", "b")
      , ("elm/core:String.filter", "bb"), ("elm/core:String.any", "bb"), ("elm/core:String.all", "bb"), ("elm/core:String.toInt", "b")
      , ("elm/core:String.toFloat", "b"), ("elm/core:String.fromInt", "s"), ("elm/core:String.fromFloat", "s")
      , ("elm/core:Char.toCode", "s"), ("elm/core:Char.toUpper", "s"), ("elm/core:Char.toLower", "s"), ("elm/core:Char.fromCode", "s")
      , ("elm/core:Char.toLocaleUpper", "s"), ("elm/core:Char.toLocaleLower", "s")
      -- elm/parser: the source string is borrowed; the string cache of the kernels keeps its own count
      , ("elm/parser:Parser.Advanced.isSubString", "bsssb"), ("elm/parser:Parser.Advanced.findSubString", "bsssb")
      , ("elm/parser:Parser.Advanced.isSubChar", "bsb"), ("elm/parser:Parser.Advanced.isAsciiCode", "ssb")
      , ("elm/parser:Parser.Advanced.chompBase10", "sb"), ("elm/parser:Parser.Advanced.consumeBase", "ssb")
      , ("elm/parser:Parser.Advanced.consumeBase16", "sb")
      -- Debug: the tag is borrowed, the value is returned by log (so owned); toString only reads its argument
      , ("elm/core:Debug.todo", "b"), ("elm/core:Debug.log", "bo"), ("elm/core:Debug.toString", "b"), ("firmiana:Debug.hush", "s")
      , ("elm/core:Platform.worker", "b"), ("elm/core:Platform.Cmd.none", ""), ("elm/core:Platform.Sub.none", "")
      -- Basics: comparisons and equality read two values of the key's type
      , ("elm/core:Basics.eq", "bb"), ("elm/core:Basics.neq", "bb"), ("elm/core:Basics.gt", "bb"), ("elm/core:Basics.ge", "bb")
      , ("elm/core:Basics.lt", "bb"), ("elm/core:Basics.le", "bb"), ("elm/core:Basics.compare", "bb")
      , (hashKernelId, "b")
      ]
      ++ [ (n, replicate k 's') | (n, k) <- scalarKernels ]
      ++ [ (vectorKernelId n, sig) | (n, _, sig) <- vectorKernels ++ viewKernels ]     -- H22-8 (Firmiana.Mono.VecView)
      ++ [ (utf8KernelId n, sig) | (n, _, sig) <- utf8Kernels ]     -- UTF8: all borrowed
      ++ [ (n, sig) | (n, _, sig) <- effectKernels ]
      ++ [ (concKernelId n, sig) | (n, _, sig) <- concKernels ]
      ++ [ (lazyKernelId n, sig) | (n, _, sig) <- lazyKernels ]     -- LAZY-1a: the closure is stored, the cell borrowed
      ++ [ (cellKernelId n, sig) | (n, _, sig) <- cellKernels ]
      ++ [ (n, sig) | (n, _, sig) <- webKernels ]
      ++ [ (n, sig) | (n, _, sig) <- hostKernels ]
      ++ [ (n, sig) | (n, _, sig) <- httpKernels ]
      ++ [ (n, sig) | (n, _, sig) <- fileKernels ]
      ++ [ (n, sig) | (n, _, sig) <- browserFxKernels ]
      -- elm/json: a function that builds a decoder consumes what it stores (decoders, closures, the constant of succeed and null,
      -- the message of fail, the list of oneOf); running a decoder borrows it and the value; Encode.string returns its argument
      ++ [ ("elm/json:Json.Encode.encode", "sb"), ("elm/json:Json.Encode.string", "o"), ("elm/json:Json.Encode.int", "s"), ("elm/json:Json.Encode.float", "s")
      , ("elm/json:Json.Encode.bool", "s"), ("elm/json:Json.Encode.null", "") ]
      ++ [ ("author/project:FmnOverlayJson.arrayFrom", "b"), ("author/project:FmnOverlayJson.objectFrom", "bb"), ("author/project:FmnOverlayJson.objectKeys", "")
      , ("author/project:FmnOverlayJson.objectValues", "o"), ("author/project:FmnOverlayJson.arrayAsList", "o") ]
      ++ [ ("elm/json:Json.Decode.string", ""), ("elm/json:Json.Decode.bool", ""), ("elm/json:Json.Decode.int", ""), ("elm/json:Json.Decode.float", "")
      , ("elm/json:Json.Decode.value", ""), ("elm/json:Json.Decode.null", "o"), ("elm/json:Json.Decode.list", "o"), ("elm/json:Json.Decode.field", "oo")
      , ("elm/json:Json.Decode.index", "so"), ("elm/json:Json.Decode.oneOf", "o"), ("elm/json:Json.Decode.map", "oo"), ("elm/json:Json.Decode.map2", "ooo")
      , ("elm/json:Json.Decode.decodeString", "bb"), ("elm/json:Json.Decode.decodeValue", "bb"), ("elm/json:Json.Decode.succeed", "o")
      , ("elm/json:Json.Decode.fail", "o"), ("elm/json:Json.Decode.andThen", "oo") ]
      -- elm/bytes: bytes, encoders and strings are borrowed; wrap stores its function, unwrap gives a counted copy of it
      ++ [ ("elm/bytes:Bytes.width", "b"), ("elm/bytes:Bytes.Encode.encode", "b"), ("elm/bytes:Bytes.Encode.getStringWidth", "b") ]
      ++ [ ("author/project:FmnOverlayBytes.wrap", "o"), ("author/project:FmnOverlayBytes.unwrap", "b"), ("author/project:FmnOverlayBytes.failure", "s")
      , ("author/project:FmnOverlayBytes.readI8", "bs"), ("author/project:FmnOverlayBytes.readU8", "bs"), ("author/project:FmnOverlayBytes.readI16", "sbs")
      , ("author/project:FmnOverlayBytes.readU16", "sbs"), ("author/project:FmnOverlayBytes.readI32", "sbs")
      , ("author/project:FmnOverlayBytes.readU32", "sbs"), ("author/project:FmnOverlayBytes.readF32", "sbs")
      , ("author/project:FmnOverlayBytes.readF64", "sbs"), ("author/project:FmnOverlayBytes.readBytes", "sbs")
      , ("author/project:FmnOverlayBytes.readString", "sbs") ]
      -- elm/regex: the pattern, the text and the capture vector are borrowed (nothing is kept); the results are new objects
      ++ [ ("author/project:FmnOverlayRegex.compile", "sb"), ("author/project:FmnOverlayRegex.valid", "b"), ("author/project:FmnOverlayRegex.groups", "b")
      , ("author/project:FmnOverlayRegex.exec", "bbss"), ("author/project:FmnOverlayRegex.found", "b"), ("author/project:FmnOverlayRegex.cap", "bs")
      , ("author/project:FmnOverlayRegex.slice", "bss"), ("author/project:FmnOverlayRegex.size", "b"), ("author/project:FmnOverlayRegex.advance", "bs") ]


-- the kernels whose arguments are never references
scalarKernels :: [(String, Int)]
scalarKernels =
  [ ("elm/core:Basics." ++ n, k)
  | (n, k) <- [ ("add", 2), ("sub", 2), ("mul", 2), ("mulRound53", 2), ("fdiv", 2), ("idiv", 2), ("pow", 2), ("negate", 1)
              , ("modBy", 2), ("remainderBy", 2), ("and", 2), ("or", 2), ("not", 1), ("toFloat", 1), ("round", 1), ("floor", 1)
              , ("ceiling", 1), ("truncate", 1), ("sqrt", 1), ("log", 1), ("logBase", 2), ("xor", 2), ("sin", 1), ("cos", 1)
              , ("tan", 1), ("asin", 1), ("acos", 1), ("atan", 1), ("atan2", 2), ("isNaN", 1), ("isInfinite", 1), ("e", 0), ("pi", 0) ] ]
  ++ [ ("elm/core:Bitwise." ++ n, k) | (n, k) <- bitwise ]
  ++ [ ("elm/core:Bitwise64." ++ n, k) | (n, k) <- bitwise ]
  where
    bitwise = [ ("and", 2), ("or", 2), ("xor", 2), ("complement", 1), ("shiftLeftBy", 2), ("shiftRightBy", 2), ("shiftRightZfBy", 2) ]


-- | kernels that return a reference they do not own (a counted element of an array): the caller adds the count
kernelResultBorrowed :: String -> Bool
kernelResultBorrowed cid = cid == "elm/core:Elm.JsArray.unsafeGet" || cid == vectorKernelId "unsafeGet"


-- | S6: `unsafeTake i a` replaces `unsafeGet i a` where the Rc pass sees that the only later use of the array `a` is
-- `unsafeSet i _ a` (the same index): when `a` is unique the element is moved out and the slot holds a placeholder that the set
-- overwrites, so the element (a subtree of an Array) is unique too and can itself be updated in place. Firmiana.Mono.RcCheck verifies
-- the condition on the result of the pass.
takeKernel :: String
takeKernel = "elm/core:Elm.JsArray.unsafeTake"


unsafeGetKernel, unsafeSetKernel :: String
unsafeGetKernel = "elm/core:Elm.JsArray.unsafeGet"
unsafeSetKernel = "elm/core:Elm.JsArray.unsafeSet"


-- | the families of (read, take, update at an index): `Elm.JsArray` and `Vector` (V1). The take of a family replaces its read where
-- the only later use of the array is its update at the same index.
takeFamilies :: [(String, String, String)]
takeFamilies =
  [ (unsafeGetKernel, takeKernel, unsafeSetKernel)
  , (vectorKernelId "unsafeGet", vectorKernelId "unsafeTake", vectorKernelId "unsafeSet") ]


-- | for a read: its take and the update that must follow
takeFor :: String -> Maybe (String, String)
takeFor name = case [ (t, u) | (g, t, u) <- takeFamilies, g == name ] of { r : _ -> Just r; [] -> Nothing }


isTakeKernel :: String -> Bool
isTakeKernel name = any (\(_, t, _) -> t == name) takeFamilies


-- | the update that puts back what this take took out
setOfTake :: String -> Maybe String
setOfTake name = case [ u | (_, t, u) <- takeFamilies, t == name ] of { u : _ -> Just u; [] -> Nothing }


-- | the kernels that update their array in place when it is unique, with the index of the array argument (the update rule of
-- Firmiana.Mono.Borrow: a parameter that reaches one of them is owned)
updateKernels :: [(String, Int)]
updateKernels =
  [ ("elm/core:Elm.JsArray.unsafeSet", 2), ("elm/core:Elm.JsArray.push", 1)
  , (vectorKernelId "set", 2), (vectorKernelId "swap", 2), (vectorKernelId "unsafeSet", 2), (vectorKernelId "unsafeSwap", 2), (vectorKernelId "push", 1), (vectorKernelId "append", 0)
  , (vectorKernelId "sort", 0), (vectorKernelId "sortIdx", 1), (vectorKernelId "sortWith", 1) ]


-- | S6, unique PAP stealing: `MCall (MKernel applyOwnKernel _) (f : args)` is a call of the function value `f` that CONSUMES `f`
-- (`fmn_ap<n>_own`): the Rc pass makes it when the call is the last use of an owned function value. Every argument is owned. It is
-- not in the kernel table (the specializer never sees it; any number of arguments).
applyOwnKernel :: String
applyOwnKernel = "firmiana:applyOwn"
