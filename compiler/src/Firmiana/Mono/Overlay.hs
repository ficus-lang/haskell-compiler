{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell, PatternGuards #-}
module Firmiana.Mono.Overlay
  ( overlaySource
  , overlayModuleName
  , supportModuleNames
  , overlayFileName
  , overlayId
  , randomSource, randomFileName, randomOverlayPrefix
  , timeSource, timeFileName
  , bitwise64Source
  , bitwise64FileName
  , bitsSources
  , sizedSources
  , sortSource, sortListSource, sortFileName
  , vectorSource, vectorFileName, vectorModuleId, vectorTypeName, vectorMarker
  , parserSource
  , parserFileName
  , jsonSource, jsonFileName
  , bytesSource, bytesFileName
  , regexSource, regexFileName
  , browserSource, browserFileName
  )
  where


-- Firmiana, stage (iii) slice 4b: the overlay of elm/core (STAGE3-PLAN, "overlay").
--
-- Some polymorphic functions of elm/core have no Elm body (`Elm.Kernel.List.map2`). Instead of writing a C
-- function per element class, they are written once in Elm (`overlay/FmnOverlay.elm`, embedded here) and
-- cloned per class by the specializer like any other definition. The module is written into the project's
-- `elm-stuff/firmiana-overlay/` and compiled as an extra root module of every `.c` and `.mono` build, and the
-- specializer redirects the kernel id to the definition below.


import Data.Char (toUpper)
import qualified Data.List as List

import Firmiana.Mono.Embed (embedFiles)


overlaySource :: String
overlaySource =
  $(embedFiles [ "overlay/FmnOverlay.elm" ])


overlayModuleName :: String
overlayModuleName = "FmnOverlay"


-- | the modules that are not part of the project in the listings (`x.mono`, `x.types`): the overlay of elm/core and the Elm parts of
-- the Json and Bytes kernels, which are compiled into every project that lists the package
supportModuleNames :: [String]
supportModuleNames = [overlayModuleName, "FmnOverlaySort", "FmnOverlayJson", "FmnOverlayBytes", "FmnOverlayRegex", "FmnOverlayTime", "FmnOverlayBrowser"]


overlayFileName :: FilePath
overlayFileName = "FmnOverlay.elm"


-- | the id of the overlay definition that replaces a kernel function (the project's package is the
-- application's dummy package name)
overlayId :: String -> Maybe String
overlayId cid =
  case lookup cid table of
    Just name -> Just ("author/project:" ++ overlayModuleName ++ "." ++ name)
    Nothing ->
      case cid of
        -- DBG-1: no exceptions in C: the thunk is called and its result is `Ok`; a crash ends the run
        "elm-explorations/test:Test.Runner.runThunk" -> Just ("author/project:" ++ overlayModuleName ++ ".testRunThunk")
        "elm/core:List.sort" -> Just ("author/project:FmnOverlaySort.listSort")
        "elm/core:List.sortBy" -> Just ("author/project:FmnOverlaySort.listSortBy")
        "elm/core:List.sortWith" -> Just ("author/project:FmnOverlaySort.listSortWith")
        "elm/parser:Parser.Advanced.multiComment" -> Just "author/project:FmnOverlayParser.multiComment"
        "elm/random:Random.float" -> Just "author/project:FmnOverlayRandom.float"
        -- E2 step 5: elm/time's zone tasks on the C run time's kernels (overlay/FmnOverlayTime.elm)
        "elm/time:Time.here" -> Just "author/project:FmnOverlayTime.here"
        "elm/time:Time.getZoneName" -> Just "author/project:FmnOverlayTime.getZoneName"
        -- WEB-misc: a binding of the C run time (Firmiana.Mono.WebMisc)
        "elm/bytes:Bytes.getHostEndianness" -> Just "author/project:FmnOverlayBytes.getHostEndianness"
        -- DOM-b: the browser programs (overlay/FmnOverlayBrowser.elm, Firmiana.Mono.BrowserProgram)
        "elm/browser:Browser.sandbox" -> Just "author/project:FmnOverlayBrowser.sandbox"
        "elm/browser:Browser.element" -> Just "author/project:FmnOverlayBrowser.element"
        "elm/virtual-dom:VirtualDom.on" -> Just "author/project:FmnOverlayBrowser.on"     -- DOM-c: the events of browser programs
        -- DOM-d: Browser.document, Browser.application, Browser.Navigation (Firmiana.Mono.BrowserFx)
        _ | Just n <- List.stripPrefix "elm/browser:Browser.Dom." cid
          , n `elem` ["focus", "blur", "getViewport", "getViewportOf", "setViewport", "setViewportOf", "getElement"] ->
              Just ("author/project:FmnOverlayBrowser." ++ n)
        "elm/browser:Browser.document" -> Just "author/project:FmnOverlayBrowser.document"
        "elm/browser:Browser.application" -> Just "author/project:FmnOverlayBrowser.application"
        _ | Just n <- List.stripPrefix "elm/browser:Browser.Navigation." cid
          , n `elem` ["pushUrl", "replaceUrl", "back", "forward", "load", "reload", "reloadAndSkipCache"] ->
              Just ("author/project:FmnOverlayBrowser." ++ n)
        _ | Just n <- List.stripPrefix "elm/json:Json.Encode." cid, n `elem` ["list", "array", "set", "object", "dict"] ->
              Just ("author/project:FmnOverlayJson.encode" ++ capital n)
          | Just n <- List.stripPrefix "elm/json:Json.Decode." cid, n `elem` ["array", "keyValuePairs", "map3", "map4", "map5", "map6", "map7", "map8"] ->
              Just ("author/project:FmnOverlayJson." ++ n)
          | Just n <- List.stripPrefix "elm/bytes:Bytes.Decode." cid
          , n `elem` [ "decode", "signedInt8", "signedInt16", "signedInt32", "unsignedInt8", "unsignedInt16", "unsignedInt32", "float32", "float64"
                     , "bytes", "string", "map", "map2", "map3", "map4", "map5", "andThen", "succeed", "fail", "loop" ] ->
              Just ("author/project:FmnOverlayBytes." ++ n)
          | Just n <- List.stripPrefix "elm/regex:Regex." cid
          , n `elem` [ "fromStringWith", "never", "contains", "find", "findAtMost", "replace", "replaceAtMost", "split", "splitAtMost" ] ->
              Just ("author/project:FmnOverlayRegex." ++ n)
        _ -> Nothing
  where
    table =
      [ ("elm/core:List.map2", "listMap2"), ("elm/core:List.map3", "listMap3")
      , ("elm/core:List.map4", "listMap4"), ("elm/core:List.map5", "listMap5")
      , ("elm/core:List.indexedMap", "listIndexedMap")
      ]
    -- the module of the parser overlay is not the same: see below
    capital n = case n of { c : rest -> toUpper c : rest; [] -> [] }


-- the 64 bit Bitwise module (overlay/Bitwise64.elm): written beside FmnOverlay.elm, its functions are kernel functions
bitwise64Source :: String
bitwise64Source =
  $(embedFiles [ "overlay/Bitwise64.elm" ])


bitwise64FileName :: FilePath
bitwise64FileName = "Bitwise64.elm"


-- BITOPS: the operators' module (overlay/Bits.elm) and the functions of `Int` behind them in a build to JavaScript
-- (overlay/FmnOverlayBits.elm), written beside FmnOverlay.elm: a module `Bits` of the project or of a package wins
bitsSources :: [(FilePath, String)]
bitsSources =
  [ ("Bits.elm", $(embedFiles [ "overlay/Bits.elm" ]))
  , ("FmnOverlayBits.elm", $(embedFiles [ "overlay/FmnOverlayBits.elm" ]))
  ]


-- the Vector module (overlay/Vector.elm; V1, docs/STAGE4-V1.md): written beside FmnOverlay.elm like Bitwise64; a project module of the
-- same name comes first in the source directories and wins
vectorSource :: String
vectorSource =
  $(embedFiles [ "overlay/Vector.elm" ])


vectorFileName :: FilePath
vectorFileName = "Vector.elm"


-- | the id prefix of its definitions, the name of its type, and the constructor that tells the overlay's type from a type `Vector` in
-- a module `Vector` of the project
vectorModuleId, vectorTypeName, vectorMarker :: String
vectorModuleId = "author/project:Vector."
vectorTypeName = "author/project:Vector.Vector"
vectorMarker = "FmnVectorBuiltin"


-- the elm/parser overlay (overlay/FmnOverlayParser.elm): compiled only into projects that depend on elm/parser
parserSource :: String
parserSource =
  $(embedFiles [ "overlay/FmnOverlayParser.elm" ])


parserFileName :: FilePath
parserFileName = "FmnOverlayParser.elm"


-- the elm/json overlay (overlay/FmnOverlayJson.elm): compiled only into projects that depend directly on elm/json
jsonSource :: String
jsonSource =
  $(embedFiles [ "overlay/FmnOverlayJson.elm" ])


jsonFileName :: FilePath
jsonFileName = "FmnOverlayJson.elm"


-- the elm/bytes overlay (overlay/FmnOverlayBytes.elm): compiled only into projects that depend directly on elm/bytes
bytesSource :: String
bytesSource =
  $(embedFiles [ "overlay/FmnOverlayBytes.elm" ])


bytesFileName :: FilePath
bytesFileName = "FmnOverlayBytes.elm"


-- the elm/regex overlay (overlay/FmnOverlayRegex.elm): compiled only into projects that depend directly on elm/regex
regexSource :: String
regexSource =
  $(embedFiles [ "overlay/FmnOverlayRegex.elm" ])


regexFileName :: FilePath
regexFileName = "FmnOverlayRegex.elm"


-- the elm/random overlay (overlay/FmnOverlayRandom.elm): compiled only into projects that depend on elm/random
randomSource :: String
randomSource =
  $(embedFiles [ "overlay/FmnOverlayRandom.elm" ])


randomFileName :: FilePath
randomFileName = "FmnOverlayRandom.elm"


-- E2 step 5: the elm/time overlay (overlay/FmnOverlayTime.elm): compiled only into projects that depend on elm/time
timeSource :: String
timeSource =
  $(embedFiles [ "overlay/FmnOverlayTime.elm" ])


timeFileName :: FilePath
timeFileName = "FmnOverlayTime.elm"


-- | the module whose own calls are not redirected (the overlay of `Random.float` calls `Random.float`)
randomOverlayPrefix :: String
randomOverlayPrefix = "author/project:FmnOverlayRandom."


-- | SIZED (docs/SIZED-PLAN.md): the modules of the sized integers and Float32 (overlay/Int8.elm ... , generated by firmiana-tools/gen_sized.py),
-- written beside FmnOverlay.elm like Bitwise64: a module of the same name in the project or in a package comes first and wins
sizedSources :: [(FilePath, String)]
sizedSources =
  [ ("Int8.elm", $(embedFiles [ "overlay/Int8.elm" ]))
  , ("Int16.elm", $(embedFiles [ "overlay/Int16.elm" ]))
  , ("Int32.elm", $(embedFiles [ "overlay/Int32.elm" ]))
  , ("Int64.elm", $(embedFiles [ "overlay/Int64.elm" ]))
  , ("Word8.elm", $(embedFiles [ "overlay/Word8.elm" ]))
  , ("Word16.elm", $(embedFiles [ "overlay/Word16.elm" ]))
  , ("Word32.elm", $(embedFiles [ "overlay/Word32.elm" ]))
  , ("Word64.elm", $(embedFiles [ "overlay/Word64.elm" ]))
  , ("Float32.elm", $(embedFiles [ "overlay/Float32.elm" ]))
  , ("Float64.elm", $(embedFiles [ "overlay/Float64.elm" ]))
  ]


-- the sorts (overlay/FmnOverlaySort.elm on the Vector; overlay/FmnOverlaySortList.elm on lists, for a project with a module `Vector` of its own)
sortSource, sortListSource :: String
sortSource = $(embedFiles [ "overlay/FmnOverlaySort.elm" ])
sortListSource = $(embedFiles [ "overlay/FmnOverlaySortList.elm" ])


sortFileName :: FilePath
sortFileName = "FmnOverlaySort.elm"


-- | DOM-b: Browser.sandbox and Browser.element (Firmiana.Mono.BrowserProgram); written for the projects that depend on elm/browser
browserSource :: String
browserSource =
  $(embedFiles [ "overlay/FmnOverlayBrowser.elm" ])


browserFileName :: FilePath
browserFileName = "FmnOverlayBrowser.elm"
