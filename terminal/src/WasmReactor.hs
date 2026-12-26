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

-- W2 (docs/WASM-DESIGN.md sections 1 and 2): `fmn make --output=NAME.mjs` builds a WASM reactor: NAME.wasm (no `main`; the host
-- drives it through the exports of runtime/fmn_wasm_reactor.c) and NAME.mjs, the JavaScript shim that presents Elm's `app.ports`
-- (runtime/fmn_wasm_shim.js). The program's C is the one every target gets; the reactor unit includes it by name.

import qualified Data.ByteString.Char8 as BS
import qualified Data.List as List
import qualified System.FilePath as FP

import Firmiana.Mono.Embed (embedFiles)
import qualified Firmiana.JsDomPatch as JsDomPatch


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
  $(embedFiles [ "runtime/fmn_wasm_reactor.c", "runtime/fmn_wasm_vec.c" ]) ++ "\n" ++ $(embedFiles [ "runtime/fmn_wasm_host.h" ])
  ++ "\n" ++ $(embedFiles [ "runtime/fmn_wasm_entry.h" ])     -- R2 #5: the DOM exports' prologue
  ++ "\n" ++ $(embedFiles [ "runtime/fmn_wasm_yield.h" ])     -- WASM-yield: the drain's budget, fmn_wasm_continue
  ++ "\n" ++ $(embedFiles [ "runtime/fmn_wasm_http.h" ])     -- WEB-http: the answers to elm/http's requests
  ++ "\n" ++ $(embedFiles [ "runtime/fmn_wasm_file.h" ])     -- WEB-file: elm/file's handles, reads, selections, downloads


-- GUI-R5 (gui-host docs/GUI-D-DESIGN.md section 3): the page side (the shim), then the transport that reaches the program, then the
-- DOM side of browser programs (DOM-b). NAME.mjs and the WASM pages take the WASM transport (the instance and its memory).
shimJs :: String
shimJs =
  $(embedFiles [ "runtime/fmn_wasm_shim.js" ]) ++ $(embedFiles [ "runtime/fmn_transport_wasm.js" ])
  ++ $(embedFiles [ "runtime/fmn_wasm_dom_mend.js" ]) ++ $(embedFiles [ "runtime/fmn_wasm_dom.js" ])     -- COMPAT-3: mend before fmnDom


-- | GUI-R5: the shim of the GUI host's native page (B5): the IPC transport (window.firmianaChannel to the native program,
-- runtime/fmn_host.h) in place of the WASM one
ipcShimJs :: String
ipcShimJs =
  $(embedFiles [ "runtime/fmn_wasm_shim.js" ]) ++ $(embedFiles [ "runtime/fmn_transport_ipc.js" ])
  ++ $(embedFiles [ "runtime/fmn_wasm_dom_mend.js" ]) ++ $(embedFiles [ "runtime/fmn_wasm_dom.js" ])     -- COMPAT-3: mend before fmnDom


-- | WEB-size2: the parts of the shim that only a program with their kernel carries, appended in this order. A part is named by the
-- start of a line that the kernel's runtime header puts into the program's C (a header is emitted only by a program that calls the
-- kernel); no string literal of a program can make such a line, since the C escapes its line breaks.
kernelShims :: [(String, String)]
kernelShims =
  [ ( "#define FMN_BIND_HTTP ", $(embedFiles [ "runtime/fmn_wasm_http.js" ]) )     -- WEB-http: elm/http's requests (XMLHttpRequest, else fetch)
  , ( "#define FMN_FILE_H ", $(embedFiles [ "runtime/fmn_wasm_file.js" ]) )     -- WEB-file: elm/file (Http's fileBody, filePart: theirs)
  ]


-- | WEB-size2: the embedded page's decompression of its .wasm (not part of NAME.mjs)
unpackJs :: String
unpackJs =
  $(embedFiles [ "runtime/fmn_wasm_unpack.js" ])


-- | the reactor unit for the program's C file `cFile` (the unit is written beside it, so the include is by file name); `loop`: the
-- program's fmn_main runs the event loop (W2b: then the reactor can reach the native teardown after it, export fmn_wasm_stop)
glueText :: FilePath -> Bool -> String
glueText cFile loop =
  "#define FMN_WASM_PROGRAM \"" ++ concatMap esc (FP.takeFileName cFile) ++ "\"\n"
  ++ "#define FMN_WASM_LOOP " ++ (if loop then "1" else "0") ++ "\n" ++ reactorC
  where
    esc c = if c == '"' || c == '\\' then ['\\', c] else [c]


-- | does the program's C run the event loop (the call `fmn_sched_run();` of fmn_main)?
hasLoop :: FilePath -> IO Bool
hasLoop cFile =
  BS.isInfixOf (BS.pack "  fmn_sched_run();") <$> BS.readFile cFile


-- | the shim for the module `wasmFile` (by file name, beside it) of the program whose C is `program` and whose main module is
-- `moduleName`
shimText :: Maybe Bool -> BS.ByteString -> FilePath -> String -> String
shimText domRecover program wasmFile moduleName =
  replace "__FMN_MODULE__" moduleName (replace "__FMN_WASM_FILE__" (FP.takeFileName wasmFile) (domSwitch domRecover shimJs))
  ++ concat [ part | (line, part) <- kernelShims, BS.isInfixOf (BS.pack ('\n' : line)) program ]


-- | GUI-R5: the native page's module text for the program whose C is `program` (its kernel parts as shimText's) and whose main
-- module is `moduleName`
nativeShimText :: Maybe Bool -> BS.ByteString -> String -> String
nativeShimText domRecover program moduleName =
  replace "__FMN_MODULE__" moduleName (domSwitch domRecover ipcShimJs)
  ++ concat [ part | (line, part) <- kernelShims, BS.isInfixOf (BS.pack ('\n' : line)) program ]


-- COMPAT-3: --dom-recover=off (runtime/fmn_wasm_dom_mend.js)
domSwitch :: Maybe Bool -> String -> String
domSwitch domRecover text =
  if JsDomPatch.recoverWasm domRecover then text else replace "const FMN_DOM_RECOVER = true;" "const FMN_DOM_RECOVER = false;" text


replace :: String -> String -> String -> String
replace old new = go
  where
    go [] = []
    go s@(c:rest)
      | old `List.isPrefixOf` s = new ++ go (drop (length old) s)
      | otherwise = c : go rest
