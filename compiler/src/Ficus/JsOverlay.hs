{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
-- | Ficus JS-a (docs/JS-FEATURES-DESIGN.md sections 3 and 4): the overlay modules of a build to JavaScript and their JavaScript
-- kernels, one row per module. Make.writeJsOverlays writes every module into `elm-stuff/ficus-overlay-js/` (a source directory, not a
-- root: a program that imports none of them is generated exactly as before). Generate.JavaScript redirects a definition of the table
-- to its kernel when the module's marker constructor is in the graph (the overlay's, not a project module of the same name, which wins
-- by the module rule of Build.crawlModule) and emits the module's runtime file once, after the globals it needs. This generalises the
-- T1a-2 redirect of `Concurrent` (`concKernelOf`).
module Ficus.JsOverlay
  ( JsOverlay(..)
  , Target(..)
  , jsOverlays
  , overlayOf
  , sizedJsKernel
  )
  where


import qualified Data.Map as Map

import qualified Ficus.Mono.Concurrent as Conc
import qualified Ficus.Mono.Overlay as Overlay
import Ficus.Mono.Embed (embedFiles)


-- | where a redirected definition goes
data Target
  = Runtime String                  -- ^ a JavaScript expression of the module's runtime file
  | Alias String String String      -- ^ another global (package, module, value), emitted first


data JsOverlay =
  JsOverlay
    { joModule :: String                       -- ^ module name (in the package `author/project`)
    , joFile :: FilePath                       -- ^ file name in elm-stuff/ficus-overlay-js
    , joSource :: String
    , joMarker :: Maybe String                 -- ^ the constructor that tells the overlay's type (no redirects without one)
    , joRuntimeId :: String                    -- ^ the runtime file's name; emitted once even when several modules share it
    , joRuntime :: String                      -- ^ its text
    , joBefore :: [(String, String, String)]   -- ^ globals emitted before the runtime file (it refers to their kernels)
    , joKernels :: [(String, Target)]          -- ^ definition name (a member as `Type$$member`) and its target
    }


jsOverlays :: [JsOverlay]
jsOverlays =
  concurrent : map sizedInt sizedInts ++ [ float32, float64 ]


byModule :: Map.Map String JsOverlay
byModule =
  Map.fromList [ (joModule o, o) | o <- jsOverlays ]


-- | the row of an overlay module (package `author/project`, the package of the source directories of an application)
overlayOf :: String -> String -> Maybe JsOverlay
overlayOf pkg m =
  if pkg == "author/project" then Map.lookup m byModule else Nothing



-- CONCURRENT (T1a-2)


concurrent :: JsOverlay
concurrent =
  JsOverlay
    { joModule = "Concurrent"
    , joFile = Conc.concFileName
    , joSource = Conc.concSource
    , joMarker = Just "FicConcPidBuiltin"
    , joRuntimeId = "fic_conc.js"
    , joRuntime = Conc.concJsKernel
    , joBefore = [ ("elm/core", "Task", "succeed"), ("elm/core", "Platform", "sendToSelf") ]
    , joKernels = [ (k, Runtime ("_FicConc_" ++ k)) | k <- Conc.concJsKernelNames ]
    }



-- SIZED (Int8 .. Word32, Float32; Int64 and Word64 are slice JS-b)


sizedJsKernel :: String
sizedJsKernel =
  $(embedFiles [ "runtime/fic_sized.js" ])


sizedInts :: [String]
sizedInts =
  [ "Int8", "Int16", "Int32", "Word8", "Word16", "Word32" ]


source :: String -> String
source m =
  maybe (error ("Ficus.JsOverlay: no overlay " ++ m)) id (lookup (m ++ ".elm") Overlay.sizedSources)


sized :: String -> [String] -> [String] -> JsOverlay
sized m top members =
  JsOverlay
    { joModule = m
    , joFile = m ++ ".elm"
    , joSource = source m
    , joMarker = Just ("Fic" ++ m ++ "Builtin")
    , joRuntimeId = "fic_sized.js"
    , joRuntime = sizedJsKernel
    , joBefore = []
    , joKernels =
        [ (k, Runtime ("_FicSized_" ++ m ++ "." ++ k)) | k <- top ]
        ++ [ (m ++ "$$" ++ k, Runtime ("_FicSized_" ++ m ++ "." ++ k)) | k <- members ]
        -- `compare` gives an Order: Basics.compare (`_Utils_compare`) orders numbers as C does (a NaN is GT)
        ++ [ (m ++ "$$compare", Alias "elm/core" "Basics" "compare") ]
    }


-- `zero` (the literal 0) and the Elm-written `minValue`, `maxValue`, `fromString` keep their bodies
sizedInt :: String -> JsOverlay
sizedInt m =
  sized m
    [ "fromInt", "toInt", "toString", "and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy", "popCount" ]
    [ "add", "sub", "mul", "pow", "neg", "abs", "fromInt", "idiv", "mod", "rem" ]


float32 :: JsOverlay
float32 =
  sized "Float32"
    [ "fromInt", "fromFloat", "toFloat", "toString" ]
    [ "add", "sub", "mul", "pow", "neg", "abs", "fromInt", "div", "fromFloat" ]


-- | `Float64` is `Float` written in Elm: no kernels
float64 :: JsOverlay
float64 =
  JsOverlay
    { joModule = "Float64"
    , joFile = "Float64.elm"
    , joSource = source "Float64"
    , joMarker = Nothing
    , joRuntimeId = ""
    , joRuntime = ""
    , joBefore = []
    , joKernels = []
    }
