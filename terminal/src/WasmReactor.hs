{-# LANGUAGE TemplateHaskell #-}
module WasmReactor
  ( isReactorOutput
  , wasmPathFor
  , glueText
  , hasLoop
  , shimText
  )
  where

-- W2 (docs/WASM-DESIGN.md sections 1 and 2): `ficus make --output=NAME.mjs` builds a WASM reactor: NAME.wasm (no `main`; the host
-- drives it through the exports of runtime/fic_wasm_reactor.c) and NAME.mjs, the JavaScript shim that presents Elm's `app.ports`
-- (runtime/fic_wasm_shim.js). The program's C is the one every target gets; the reactor unit includes it by name.

import qualified Data.ByteString.Char8 as BS
import qualified Data.List as List
import qualified System.FilePath as FP

import Ficus.Mono.Embed (embedFiles)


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


shimJs :: String
shimJs =
  $(embedFiles [ "runtime/fic_wasm_shim.js" ]) ++ $(embedFiles [ "runtime/fic_wasm_dom.js" ])     -- DOM-b: the DOM side of browser programs
  ++ $(embedFiles [ "runtime/fic_wasm_http.js" ])     -- WEB-http: elm/http's requests (XMLHttpRequest, else fetch)
  ++ $(embedFiles [ "runtime/fic_wasm_file.js" ])     -- WEB-file: elm/file (a part of its own: WEB-size2 includes it by use)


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


-- | the shim for the module `wasmFile` (by file name, beside it) of the program whose main module is `moduleName`
shimText :: FilePath -> String -> String
shimText wasmFile moduleName =
  replace "__FIC_MODULE__" moduleName (replace "__FIC_WASM_FILE__" (FP.takeFileName wasmFile) shimJs)


replace :: String -> String -> String -> String
replace old new = go
  where
    go [] = []
    go s@(c:rest)
      | old `List.isPrefixOf` s = new ++ go (drop (length old) s)
      | otherwise = c : go rest
