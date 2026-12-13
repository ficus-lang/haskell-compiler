{-# LANGUAGE TemplateHaskell #-}
module WasmReactor
  ( isReactorOutput
  , wasmPathFor
  , glueText
  , hasLoop
  , shimText
  , nativeShimText
  , unpackJs
  )
  where

-- W2 (docs/WASM-DESIGN.md sections 1 and 2): `ficus make --output=NAME.mjs` builds a WASM reactor: NAME.wasm (no `main`; the host
-- drives it through the exports of runtime/fic_wasm_reactor.c) and NAME.mjs, the JavaScript shim that presents Elm's `app.ports`
-- (runtime/fic_wasm_shim.js). The program's C is the one every target gets; the reactor unit includes it by name.

import qualified Data.ByteString.Char8 as BS
import qualified Data.List as List
import qualified System.FilePath as FP

import Ficus.Mono.Embed (embedFiles)
import qualified Ficus.JsDomPatch as JsDomPatch


-- | an output NAME.mjs is a reactor (and implies --target=wasm)
isReactorOutput :: FilePath -> Bool
isReactorOutput out =
  FP.takeExtension out == ".mjs"


-- | the module beside the shim: NAME.wasm
wasmPathFor :: FilePath -> FilePath
wasmPathFor out =
  FP.replaceExtension out "wasm"


reactorC :: String
reactorC =
  $(embedFiles [ "runtime/fic_wasm_reactor.c", "runtime/fic_wasm_vec.c" ]) ++ "\n" ++ $(embedFiles [ "runtime/fic_wasm_host.h" ])
  ++ "\n" ++ $(embedFiles [ "runtime/fic_wasm_entry.h" ])     -- R2 #5: the DOM exports' prologue
  ++ "\n" ++ $(embedFiles [ "runtime/fic_wasm_yield.h" ])     -- WASM-yield: the drain's budget, fic_wasm_continue
  ++ "\n" ++ $(embedFiles [ "runtime/fic_wasm_http.h" ])     -- WEB-http: the answers to elm/http's requests
  ++ "\n" ++ $(embedFiles [ "runtime/fic_wasm_file.h" ])     -- WEB-file: elm/file's handles, reads, selections, downloads


-- GUI-R5 (gui-host docs/GUI-D-DESIGN.md section 3): the page side (the shim), then the transport that reaches the program, then the
-- DOM side of browser programs (DOM-b). NAME.mjs and the WASM pages take the WASM transport (the instance and its memory).
shimJs :: String
shimJs =
  $(embedFiles [ "runtime/fic_wasm_shim.js" ]) ++ $(embedFiles [ "runtime/fic_transport_wasm.js" ])
  ++ $(embedFiles [ "runtime/fic_wasm_dom_mend.js" ]) ++ $(embedFiles [ "runtime/fic_wasm_dom.js" ])     -- COMPAT-3: mend before ficDom


-- | GUI-R5: the shim of the GUI host's native page (B5): the IPC transport (window.ficusChannel to the native program,
-- runtime/fic_host.h) in place of the WASM one
ipcShimJs :: String
ipcShimJs =
  $(embedFiles [ "runtime/fic_wasm_shim.js" ]) ++ $(embedFiles [ "runtime/fic_transport_ipc.js" ])
  ++ $(embedFiles [ "runtime/fic_wasm_dom_mend.js" ]) ++ $(embedFiles [ "runtime/fic_wasm_dom.js" ])     -- COMPAT-3: mend before ficDom


-- | WEB-size2: the parts of the shim that only a program with their kernel carries, appended in this order. A part is named by the
-- start of a line that the kernel's runtime header puts into the program's C (a header is emitted only by a program that calls the
-- kernel); no string literal of a program can make such a line, since the C escapes its line breaks.
kernelShims :: [(String, String)]
kernelShims =
  [ ( "#define FIC_BIND_HTTP ", $(embedFiles [ "runtime/fic_wasm_http.js" ]) )     -- WEB-http: elm/http's requests (XMLHttpRequest, else fetch)
  , ( "#define FIC_FILE_H ", $(embedFiles [ "runtime/fic_wasm_file.js" ]) )     -- WEB-file: elm/file (Http's fileBody, filePart: theirs)
  ]


-- | WEB-size2: the embedded page's decompression of its .wasm (not part of NAME.mjs)
unpackJs :: String
unpackJs =
  $(embedFiles [ "runtime/fic_wasm_unpack.js" ])


-- | the reactor unit for the program's C file `cFile` (the unit is written beside it, so the include is by file name); `loop`: the
-- program's fic_main runs the event loop (W2b: then the reactor can reach the native teardown after it, export fic_wasm_stop)
glueText :: FilePath -> Bool -> String
glueText cFile loop =
  "#define FIC_WASM_PROGRAM \"" ++ concatMap esc (FP.takeFileName cFile) ++ "\"\n"
  ++ "#define FIC_WASM_LOOP " ++ (if loop then "1" else "0") ++ "\n" ++ reactorC
  where
    esc c = if c == '"' || c == '\\' then ['\\', c] else [c]


-- | does the program's C run the event loop (the call `fic_sched_run();` of fic_main)?
hasLoop :: FilePath -> IO Bool
hasLoop cFile =
  BS.isInfixOf (BS.pack "  fic_sched_run();") <$> BS.readFile cFile


-- | the shim for the module `wasmFile` (by file name, beside it) of the program whose C is `program` and whose main module is
-- `moduleName`
shimText :: Maybe Bool -> BS.ByteString -> FilePath -> String -> String
shimText domRecover program wasmFile moduleName =
  replace "__FIC_MODULE__" moduleName (replace "__FIC_WASM_FILE__" (FP.takeFileName wasmFile) (domSwitch domRecover shimJs))
  ++ concat [ part | (line, part) <- kernelShims, BS.isInfixOf (BS.pack ('\n' : line)) program ]


-- | GUI-R5: the native page's module text for the program whose C is `program` (its kernel parts as shimText's) and whose main
-- module is `moduleName`
nativeShimText :: Maybe Bool -> BS.ByteString -> String -> String
nativeShimText domRecover program moduleName =
  replace "__FIC_MODULE__" moduleName (domSwitch domRecover ipcShimJs)
  ++ concat [ part | (line, part) <- kernelShims, BS.isInfixOf (BS.pack ('\n' : line)) program ]


-- COMPAT-3: --dom-recover=off (runtime/fic_wasm_dom_mend.js)
domSwitch :: Maybe Bool -> String -> String
domSwitch domRecover text =
  if JsDomPatch.recoverWasm domRecover then text else replace "const FIC_DOM_RECOVER = true;" "const FIC_DOM_RECOVER = false;" text


replace :: String -> String -> String -> String
replace old new = go
  where
    go [] = []
    go s@(c:rest)
      | old `List.isPrefixOf` s = new ++ go (drop (length old) s)
      | otherwise = c : go rest
