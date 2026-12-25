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
import qualified Ficus.Mono.Lazy as Lazy
import qualified Ficus.IterOverlay as IterOverlay
import qualified Ficus.JsPorts as JsPorts
import qualified Ficus.JsVector as JsVector
import qualified Ficus.Mono.Overlay as Overlay
import qualified Ficus.Mono.Io as Io
import qualified Ficus.Mono.FileSystem as FileSystem
import qualified Ficus.Mono.Stdin as Stdin
import qualified Ficus.Mono.HostApi as HostApi
import qualified Ficus.Mono.HostServices as HostServices
import Ficus.Mono.Embed (embedFiles)


-- | where a redirected definition goes
data Target
  = Runtime String                  -- ^ a JavaScript expression of the module's runtime file
  | RuntimeWith [JsVector.Chunk] String  -- ^ (JS-c2) the same, after more runtime texts (each emitted once, after the module's file)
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
  concurrent : lazy : map sizedInt sizedInts ++ [ word64, int64, bitwise64, bits_, bitsInt, float32, float64, vector, vectorWords ] ++ [ cli, console, clock, ioModule, fileSystem, host ]
  ++ [ plain "Step" IterOverlay.stepFileName IterOverlay.stepSource, plain "Iter" IterOverlay.iterFileName IterOverlay.iterSource
     , plain "LList" IterOverlay.llistFileName IterOverlay.llistSource ]
  -- GUI-R3b: the wrappers of Ficus.Host (Ficus.Mono.HostServices); Make writes them only when elm.json lists elm/json
  ++ [ plain m file src | (m, (file, src)) <- zip HostServices.wrapperModuleNames HostServices.wrapperFiles ]
  where
    -- ITER-a: a module of the overlay that is Elm or Ficus code only: no kernels, no runtime file
    plain m file src = JsOverlay m file src Nothing "" "" [] []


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




-- LAZY (LAZY-1b, docs/LAZY-DESIGN.md): a cell is a closure (runtime/fic_lazy.js)


lazy :: JsOverlay
lazy =
  JsOverlay
    { joModule = "Lazy"
    , joFile = Lazy.lazyFileName
    , joSource = Lazy.lazySource
    , joMarker = Just "FicLazyBuiltin"
    , joRuntimeId = "fic_lazy.js"
    , joRuntime = Lazy.lazyJsKernel
    , joBefore = [ ("elm/core", "Basics", "eq") ]     -- the thunk is called with `_Utils_Tuple0`: elm/core's Utils kernel first
    , joKernels = [ (k, Runtime ("_FicLazy_" ++ k)) | (k, _, _) <- Lazy.lazyKernels ]
    }


-- SIZED (Int8 .. Word32, Float32; JS-b: Word64 on BigInt, Int64 and Bitwise64 exact on the 64 bit pattern of an Int)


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
        -- (JS-c3) the port decoder (Ficus.JsPorts, runtime/fic_ports_fic.js)
        ++ [ (k, RuntimeWith cs e) | (k, cs, e) <- JsPorts.sizedKernels m ]
    }


-- `zero` (the literal 0) and the Elm-written `minValue`, `maxValue`, `fromString` keep their bodies
sizedInt :: String -> JsOverlay
sizedInt m =
  sized m
    [ "fromInt", "toInt", "toString", "and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy", "popCount"
    , "countLeadingZeros", "countTrailingZeros" ]
    [ "add", "sub", "mul", "pow", "neg", "abs", "fromInt", "idiv", "mod", "rem", "and", "or", "xor", "shiftLeftBy", "shiftRightBy" ]


-- | (JS-b) `Word64` is a BigInt: every function that touches the value is a kernel (also the Elm-written `fromString`, whose
-- literals above 2^53 a Number cannot hold; it builds a Maybe, so Maybe's constructors come first), and the port converters of
-- Optimize.Port (names only this table defines)
word64 :: JsOverlay
word64 =
  let o = sized "Word64"
            [ "fromInt", "toInt", "toString", "fromString", "and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy", "popCount"
            , "countLeadingZeros", "countTrailingZeros", "ficPortEncode", "ficPortDecode" ]
            [ "add", "sub", "mul", "pow", "neg", "abs", "fromInt", "idiv", "mod", "rem", "and", "or", "xor", "shiftLeftBy", "shiftRightBy" ]
  in
  o { joBefore = [ ("elm/core", "Maybe", "Just"), ("elm/core", "Maybe", "Nothing") ] }


-- | (JS-b) `Int64` is `Int` (SIZED decision a), a Number: its bit operations (and `popCount`, Elm-written for C) and those of
-- `Bitwise64` are kernels computed on the 64 bit pattern. The modules have no type to carry a marker, so the JavaScript copy gets
-- an unexposed value as one (the overlay text of C is unchanged).
int64 :: JsOverlay
int64 =
  bits "Int64" (source "Int64")
    [ "and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy", "popCount", "countLeadingZeros", "countTrailingZeros" ]


bitwise64 :: JsOverlay
bitwise64 =
  bits "Bitwise64" Overlay.bitwise64Source [ "and", "or", "xor", "complement", "shiftLeftBy", "shiftRightBy", "shiftRightZfBy" ]


-- | BITOPS: the operators' module is Ficus code only; the functions of `Int` behind them are the `Bitwise64` kernels
bits_, bitsInt :: JsOverlay
bits_ =
  JsOverlay "Bits" "Bits.elm" (bitsText "Bits.elm") Nothing "" "" [] []

bitsInt =
  JsOverlay
    { joModule = "FicOverlayBits"
    , joFile = "FicOverlayBits.elm"
    , joSource = bitsText "FicOverlayBits.elm"
    , joMarker = Just "ficFicOverlayBitsBuiltin"
    , joRuntimeId = "fic_sized.js"
    , joRuntime = sizedJsKernel
    , joBefore = []
    , joKernels =
        [ ("ficInt" ++ name, Runtime ("_FicSized_Bitwise64." ++ k))
        | (name, k) <- [ ("And", "and"), ("Or", "or"), ("Xor", "xor"), ("ShiftLeftBy", "shiftLeftBy"), ("ShiftRightBy", "shiftRightBy") ] ]
    }


bitsText :: String -> String
bitsText file =
  maybe (error ("Ficus.JsOverlay: no overlay " ++ file)) id (lookup file Overlay.bitsSources)


bits :: String -> String -> [String] -> JsOverlay
bits m text kernels =
  let marker = "fic" ++ m ++ "Builtin" in
  JsOverlay
    { joModule = m
    , joFile = m ++ ".elm"
    , joSource = text ++ "\n\n-- Ficus JS-b: the marker of the overlay module (Ficus.JsOverlay)\n" ++ marker ++ " : ()\n" ++ marker ++ " =\n    ()\n"
    , joMarker = Just marker
    , joRuntimeId = "fic_sized.js"
    , joRuntime = sizedJsKernel
    , joBefore = []
    , joKernels = [ (k, Runtime ("_FicSized_" ++ m ++ "." ++ k)) | k <- kernels ]
    }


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


-- VECTOR (JS-c1: Ficus.JsVector, runtime/fic_vector.js)


vector :: JsOverlay
vector =
  let (m, file, text, marker, rid, rt, before, ks) = JsVector.vectorRow in
  JsOverlay
    { joModule = m
    , joFile = file
    , joSource = text
    , joMarker = Just marker
    , joRuntimeId = rid
    , joRuntime = rt
    , joBefore = before
    , joKernels = [ (k, if null cs then Runtime e else RuntimeWith cs e) | (k, cs, e) <- ks ++ JsPorts.vectorKernels ]
    }

-- H22-8: Vector.Words, the views (Ficus.JsVector.wordsRow), on the runtime file of the Vector row
vectorWords :: JsOverlay
vectorWords =
  let (m, file, text, marker, ks) = JsVector.wordsRow
      (_, _, _, _, rid, rt, before, _) = JsVector.vectorRow
  in
  JsOverlay
    { joModule = m
    , joFile = file
    , joSource = text
    , joMarker = Just marker
    , joRuntimeId = rid
    , joRuntime = rt
    , joBefore = before
    , joKernels = [ (k, RuntimeWith cs e) | (k, cs, e) <- ks ]
    }

-- IO-a (docs/IO-DESIGN.md IO-D14): the runtime owned modules Cli and Console (overlay/Cli.fic, overlay/Console.fic); their externs are
-- the twins of runtime/fic_io.js, which needs the scheduler's kernels (reached through Task.succeed)


io :: String -> String -> [String] -> JsOverlay
io m text externs =
  JsOverlay
    { joModule = m
    , joFile = m ++ ".fic"
    , joSource = text
    , joMarker = Just ("fic" ++ m ++ "Builtin")
    , joRuntimeId = "fic_io.js"
    , joRuntime = Io.ioJsRuntime
    , joBefore = [ ("elm/core", "Task", "succeed") ]
    , joKernels = [ (k ++ "Raw", Runtime ("_FicIo_" ++ k)) | k <- externs ]
    }


cli :: JsOverlay
cli =
  io "Cli" Io.cliSource [ "exit", "arguments", "programName", "getEnv", "environment" ]


console :: JsOverlay
console =
  let o = io "Console" Io.consoleSource [ "print", "eprint", "flush", "isTerminal" ]
      -- IO-c: the reads, whose twins are runtime/fic_stdin.js (a chunk: emitted only when a read is reached)
      chunk = ("fic_stdin.js", Stdin.stdinJsRuntime, [ ("elm/core", "Task", "fail") ])
  in o { joKernels = joKernels o ++ [ (k ++ "Raw", RuntimeWith [chunk] ("_FicIn_" ++ k)) | k <- [ "readLine", "readChunk", "readAll", "readAllBytes" ] ] }


-- IO-b (IO-D13): Clock.monotonic
clock :: JsOverlay
clock =
  io "Clock" Io.clockSource [ "monotonic" ]


-- IO-d (IO-D8, IO-D11): Io (the error type, no externs) and FileSystem, whose externs are the twins of runtime/fic_fs.js (failures
-- through _Scheduler_fail, reached by Task.fail). The source written is FileSystem.fileSystemSource for the project
-- (Make.writeJsOverlays); the row's is the full text.
ioModule :: JsOverlay
ioModule =
  (io "Io" FileSystem.ioErrorSource []) { joRuntimeId = "fic_io_error.js", joRuntime = "" }


fileSystem :: JsOverlay
fileSystem =
  (io "FileSystem" FileSystem.fileSystemFull [])
    { joRuntimeId = "fic_fs.js"
    , joRuntime = FileSystem.fsJsRuntime
    , joBefore = [ ("elm/core", "Task", "succeed"), ("elm/core", "Task", "fail") ]
    , joKernels =
        [ (k ++ "Raw", Runtime ("_FicFs_" ++ k))
        | k <- [ "readText", "writeText", "appendText", "readBytes", "writeBytes", "appendBytes", "exists", "metadata"
               , "listDirectory", "createDirectory", "createDirectoryAll", "removeFile", "removeDirectory", "rename" ] ]
    }


-- GUI-R3a: Ficus.Host, whose `call` asks globalThis.ficusHosts
host :: JsOverlay
host =
  JsOverlay
    { joModule = HostApi.hostModuleName
    , joFile = HostApi.hostFileName
    , joSource = HostApi.hostSource
    , joMarker = Just HostApi.hostMarker
    , joRuntimeId = "fic_host_call.js"
    , joRuntime = HostApi.hostJsRuntime
    , joBefore = [ ("elm/core", "Task", "succeed"), ("elm/core", "Task", "fail") ]
    , joKernels = [ ("call", Runtime "_FicHost_call") ]
    }
