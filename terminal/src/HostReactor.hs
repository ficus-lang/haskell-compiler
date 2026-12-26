{-# LANGUAGE TemplateHaskell #-}
module HostReactor
  ( unitText
  , compile
  )
  where

-- R4a (gui-host docs/GUI-D-DESIGN.md section 1; runtime/fmn_host.h): a browser program as a native reactor of the GUI host. The unit
-- is the WASM reactor's unit as it is (WasmReactor.glueText, for the program's C as WasmYield patched it), between
-- runtime/fmn_host_pre.h with fmn_host.h (macro renames, the API) and runtime/fmn_host_rx.c (the imports as the host's hooks, the
-- exports fmn_rx_*), so the generated C and the reactor's text stay one text for the WASM and the native host builds.
-- R4b (gui-host docs/PAYLOAD.md, "Native link"): `compile` builds that unit with the native C compiler and links it with the host's
-- libfmngui.a. fmn_host.h is the one installed beside the library (-I), so the unit and the library agree on the interface;
-- firmiana-tests/hostrx assembles the same unit by #include.

import qualified Data.ByteString.Char8 as BS
import qualified System.Directory as Dir
import qualified System.FilePath as FP

import Firmiana.Mono.Embed (embedFiles)

import qualified Native
import qualified NativeHarden
import qualified NativePopcnt
import qualified WasmReactor
import qualified WasmYield
import qualified WasmYieldO9


-- | the native reactor unit for the program's C file `cFile` (written beside it), `loop` as for WasmReactor.glueText
unitText :: FilePath -> Bool -> String
unitText cFile loop =
  $(embedFiles [ "runtime/fmn_host_pre.h" ]) ++ "\n#include \"fmn_host.h\"\n"
  ++ WasmReactor.glueText cFile loop
  ++ "\n" ++ $(embedFiles [ "runtime/fmn_host_ids.c" ])      -- GUI-U1: the checks of ids the program never issued
  ++ "\n" ++ $(embedFiles [ "runtime/fmn_win_zone.h", "runtime/fmn_host_rx.c" ])     -- WIN-C: the first is empty but on Windows


-- | compile the program of `cFile` as the native reactor and link the executable `app` (a GUI host) with the library of `dir`
-- (share/firmiana/gui-native): the objects, then link.txt's words, then `linkFlags` (the FFI's libraries). `objects` are the FFI's
-- shims. No library is named here: link.txt holds them. Left = the report
compile :: Maybe String -> Bool -> NativeHarden.Harden -> FilePath -> FilePath -> FilePath -> [FilePath] -> [String] -> IO (Either String ())
compile ccFlag debug harden dir cFile app objects linkFlags =
  do  let unit = FP.replaceExtension cFile "rx.c"
          object = FP.replaceExtension cFile "rx.o"
      loop <- WasmReactor.hasLoop cFile
      writeFile unit (unitText cFile loop)
      -- WASM-yield: as Wasm.compile for a reactor (the host calls fmn_rx_continue)
      program <- BS.readFile cFile
      case WasmYield.patchProgram (BS.unpack program) >>= WasmYieldO9.patchConc of
        Left problem -> return (Left problem)
        Right patched ->
          do  BS.writeFile cFile (BS.pack patched)
              linkLine <- BS.unpack . BS.takeWhile (/= '\n') <$> BS.readFile (dir FP.</> "link.txt")
              Dir.createDirectoryIfMissing True (FP.takeDirectory app)
              (ccProg, ccMore, _) <- Native.resolve ccFlag
              popcnt <- NativePopcnt.flags ccProg ccMore (cFile ++ ".popcnt.c")      -- RT-PERF1
              compiled <- Native.runCc ccFlag app compileTitle compileWhy
                            (Native.ccFlags debug ++ popcnt ++ NativeHarden._compile harden ++ ["-I" ++ dir, "-c", unit, "-o", object])
              case compiled of
                Left problem -> return (Left problem)
                Right () ->
                  Native.runCc ccFlag app linkTitle linkWhy
                    (["-o", app, object] ++ objects ++ linkWords dir linkLine ++ linkFlags ++ NativeHarden._link harden)   -- GUI-R4h
  where
    compileTitle = "@@ NATIVE GUI COMPILE FAILED"
    compileWhy =
      "The C compiler failed on the program's C with fmn_host.h of\n\n    " ++ dir ++ "\n\n"
      ++ "If that directory is not from the same release as this fmn, install the matching one; else this is probably a\n"
      ++ "bug in Firmiana."
      ++ (if FP.takeFileName dir == "gui-native-win64"     -- WIN-A
          then " A native Windows app cannot yet have incoming ports from the host or declare an `extern`:\n"
               ++ "--target=win64-wasm runs your program as WebAssembly in the generic Windows host instead."
          else "")
    linkTitle = "@@ NATIVE GUI LINK FAILED"
    linkWhy =
      "The program could not be linked with the GUI host's library, as link.txt of\n\n    " ++ dir ++ "\n\n"
      ++ "says."
      ++ (if FP.takeFileName dir == "gui-native-win64" then ""     -- WIN-A: link.txt names only Windows and toolchain libraries
          else " The link needs the GLib development files (Fedora: glib2-devel; Debian and Ubuntu: libglib2.0-dev).")


-- | link.txt's line split at spaces, then `{dir}` replaced in each word (so a directory with spaces stays one argument)
linkWords :: FilePath -> String -> [String]
linkWords dir =
  map place . filter (not . null) . split
  where
    split text =
      case break (\c -> c == ' ' || c == '\r') text of
        (word, []) -> [word]
        (word, _ : rest) -> word : split rest
    place [] = []
    place text@(c : rest)
      | take 5 text == "{dir}" = dir ++ place (drop 5 text)
      | otherwise = c : place rest
