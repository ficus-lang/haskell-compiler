{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Ficus.Mono.WebFile
  ( fileTypeId
  , fileKernels
  , fileCallName
  , fileRuntime
  , fileRuntimeFor
  , fileUsed
  , nativeRefusal
  )
  where


-- WEB-file (docs/WEB-KERNELS-AUDIT.md section 2): elm/file 1.0.5 (File, File.Select, File.Download) on the WASM target.
--
-- In a build to C, elm/file is the core package core-packages/elm/file (Ficus.CorePackages): Elm's three modules with the kernel calls
-- replaced by the kernels below, whose Elm bodies are never used (as Http.ficSend, Ficus.Mono.WebHttp). A File is a reference
-- (Spec.Types classOfName): an object of runtime/fic_file.h that names the browser's File by a handle of the shim
-- (runtime/fic_wasm_file.js) and keeps its metadata. The reads and the selection park in W2b's token table, the reactor's side is
-- runtime/fic_wasm_file.h; Http.fileBody and filePart send the handle (Http.ficFileToken). A JavaScript build keeps Elm's package.
-- Native C has no browser: `nativeRefusal` stops the build and points to FileSystem (decided rev 404).


import qualified Data.List as List

import Ficus.Mono.Embed (embedFiles)


-- | the type of elm/file's File: a reference (runtime/fic_file.h)
fileTypeId :: String
fileTypeId = "elm/file:File.File"


-- | (id, arity, ownership signature, C function) of the kernels
fileTable :: [(String, Int, String, String)]
fileTable =
  [ ("elm/file:File.ficName", 1, "b", "fic_file_name")
  , ("elm/file:File.ficMime", 1, "b", "fic_file_mime")
  , ("elm/file:File.ficSize", 1, "b", "fic_file_size")
  , ("elm/file:File.ficModified", 1, "b", "fic_file_modified")
  , ("elm/file:File.ficIsFile", 1, "b", "fic_file_is")
  , ("elm/file:File.ficOfValue", 1, "b", "fic_file_of")
  , ("elm/file:File.ficRead", 2, "so", "fic_file_read")          -- the binding stores the File
  , ("elm/file:File.ficReadBytes", 2, "so", "fic_file_read")
  , ("elm/file:File.Select.ficSelect", 2, "so", "fic_file_select")
  , ("elm/file:File.Download.ficDownload", 2, "oo", "fic_file_download")
  , ("elm/http:Http.ficFileToken", 1, "b", "fic_file_token")     -- the core package elm/http (fileBody, filePart)
  ]


-- | id, arity, ownership signature (Ficus.Mono.Kernel)
fileKernels :: [(String, Int, String)]
fileKernels =
  [ (n, k, sig) | (n, k, sig, _) <- fileTable ]


-- | the C function of a kernel
fileCallName :: String -> Maybe String
fileCallName n =
  case [ c | (m, _, _, c) <- fileTable, m == n ] of
    c : _ -> Just c
    [] -> Nothing


fileRuntime :: String
fileRuntime =
  $(embedFiles [ "runtime/fic_file.h" ])


-- | the runtime a body needs: runtime/fic_file.h when it can make File values (a kernel of elm/file other than Http.ficFileToken),
-- else, for an Http program whose body encoder only names fileBody's and filePart's token (no File value can exist: one comes only
-- from File.decoder or File.Select), a stub of fic_file_token, so neither fic_file.h nor its shim part (runtime/fic_wasm_file.js,
-- WasmReactor.kernelShims: keyed on fic_file.h's "#define FIC_FILE_H ") is in the program (WEB-size2)
fileRuntimeFor :: String -> String
fileRuntimeFor body
  | fileValues body = fileRuntime ++ "\n"
  | "fic_file_token" `List.isInfixOf` body =
      "static FIC_UNUSED int64_t fic_file_token(fic_ref f) { (void)f; return 0; }     /* WEB-file: no File value in this program */\n"
  | otherwise = ""


-- | can the body make File values (does it call a kernel of elm/file other than fic_file_token)?
fileValues :: String -> Bool
fileValues body = go body
  where
    go s = case List.stripPrefix "fic_file_" s of
      Just rest -> not ("token" `List.isPrefixOf` rest) || go rest
      Nothing -> case s of
        _ : t -> go t
        [] -> False


-- | does the generated body use elm/file?
fileUsed :: String -> Bool
fileUsed body = "fic_file_" `List.isInfixOf` body


-- | the refusal of a build that is not for WASM (an executable for this machine, or C output without --target=wasm) of a program
-- that uses elm/file
nativeRefusal :: String -> Maybe String
nativeRefusal text
  | fileUsed text =
      Just $ "@@ FILES WITHOUT A BROWSER\n"
        ++ "This program uses elm/file (File, File.Select, File.Download), which works in a browser page (WASM, or JavaScript output).\n"
        ++ "Native executables and C output have no browser to select or download files. Build the page instead:\n"
        ++ "\n"
        ++ "    ficus make src/Main.fic --output=index.html --target=wasm\n"
        ++ "\n"
        ++ "or JavaScript with --output=main.js. A native program reads and writes files with the FileSystem module."
  | otherwise = Nothing
