{-# LANGUAGE TemplateHaskell #-}
module HostReactor
  ( unitText
  , headerText
  )
  where

-- R4a (gui-host docs/GUI-D-DESIGN.md section 1; runtime/fic_host.h): a browser program as a native reactor of the GUI host. The unit
-- is the WASM reactor's unit as it is (WasmReactor.glueText, for the program's C as WasmYield patched it), between
-- runtime/fic_host_pre.h with fic_host.h (macro renames, the API) and runtime/fic_host_rx.c (the imports as the host's hooks, the
-- exports fic_rx_*), so the generated C and the reactor's text stay one text for the WASM and the native host builds. R4b compiles
-- it with the native C compiler and links it with the host's libficgui.a; ficus-tests/hostrx assembles the same unit by #include.

import Ficus.Mono.Embed (embedFiles)

import qualified WasmReactor


-- | the native reactor unit for the program's C file `cFile` (written beside it), `loop` as for WasmReactor.glueText
unitText :: FilePath -> Bool -> String
unitText cFile loop =
  $(embedFiles [ "runtime/fic_host_pre.h" ]) ++ "\n" ++ headerText ++ "\n"
  ++ WasmReactor.glueText cFile loop
  ++ "\n" ++ $(embedFiles [ "runtime/fic_host_rx.c" ])


-- | runtime/fic_host.h, the host's header (installed beside libficgui.a)
headerText :: String
headerText =
  $(embedFiles [ "runtime/fic_host.h" ])
