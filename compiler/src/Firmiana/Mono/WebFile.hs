{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE TemplateHaskell #-}
module Firmiana.Mono.WebFile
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
-- In a build to C, elm/file is the core package core-packages/elm/file (Firmiana.CorePackages): Elm's three modules with the kernel calls
-- replaced by the kernels below, whose Elm bodies are never used (as Http.fmnSend, Firmiana.Mono.WebHttp). A File is a reference
-- (Spec.Types classOfName): an object of runtime/fmn_file.h that names the browser's File by a handle of the shim
-- (runtime/fmn_wasm_file.js) and keeps its metadata. The reads and the selection park in W2b's token table, the reactor's side is
-- runtime/fmn_wasm_file.h; Http.fileBody and filePart send the handle (Http.fmnFileToken). A JavaScript build keeps Elm's package.
-- Native C has no browser: `nativeRefusal` stops the build and points to FileSystem (decided rev 404).


import qualified Data.List as List
import qualified Firmiana.TextScan as TextScan

import Firmiana.Mono.Embed (embedFiles)


-- | the type of elm/file's File: a reference (runtime/fmn_file.h)
fileTypeId :: String
fileTypeId = "elm/file:File.File"


-- | (id, arity, ownership signature, C function) of the kernels
fileTable :: [(String, Int, String, String)]
fileTable =
  [ ("elm/file:File.fmnName", 1, "b", "fmn_file_name")
  , ("elm/file:File.fmnMime", 1, "b", "fmn_file_mime")
  , ("elm/file:File.fmnSize", 1, "b", "fmn_file_size")
  , ("elm/file:File.fmnModified", 1, "b", "fmn_file_modified")
  , ("elm/file:File.fmnIsFile", 1, "b", "fmn_file_is")
  , ("elm/file:File.fmnOfValue", 1, "b", "fmn_file_of")
  , ("elm/file:File.fmnRead", 2, "so", "fmn_file_read")          -- the binding stores the File
  , ("elm/file:File.fmnReadBytes", 2, "so", "fmn_file_read")
  , ("elm/file:File.Select.fmnSelect", 2, "so", "fmn_file_select")
  , ("elm/file:File.Download.fmnDownload", 2, "oo", "fmn_file_download")
  , ("elm/http:Http.fmnFileToken", 1, "b", "fmn_file_token")     -- the core package elm/http (fileBody, filePart)
  ]


-- | id, arity, ownership signature (Firmiana.Mono.Kernel)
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
  $(embedFiles [ "runtime/fmn_file.h" ])


-- | the runtime a body needs: runtime/fmn_file.h when it can make File values (a kernel of elm/file other than Http.fmnFileToken),
-- else, for an Http program whose body encoder only names fileBody's and filePart's token (no File value can exist: one comes only
-- from File.decoder or File.Select), a stub of fmn_file_token, so neither fmn_file.h nor its shim part (runtime/fmn_wasm_file.js,
-- WasmReactor.kernelShims: keyed on fmn_file.h's "#define FMN_FILE_H ") is in the program (WEB-size2)
fileRuntimeFor :: String -> String
fileRuntimeFor body
  | fileValues body = fileRuntime ++ "\n"
  | "fmn_file_token" `List.isInfixOf` body =
      "static FMN_UNUSED int64_t fmn_file_token(fmn_ref f) { (void)f; return 0; }     /* WEB-file: no File value in this program */\n"
  | otherwise = ""


-- | can the body make File values (does it call a kernel of elm/file other than fmn_file_token)?
fileValues :: String -> Bool
fileValues body =
  any (not . ("token" `List.isPrefixOf`)) (drop 1 (TextScan.splitOn "fmn_file_" body))     -- T5-E1: a scan on the String kernels


-- | does the generated body use elm/file?
fileUsed :: String -> Bool
fileUsed body = "fmn_file_" `List.isInfixOf` body


-- | the refusal of a build that is not for WASM (an executable for this machine, or C output without --target=wasm) of a program
-- that uses elm/file
nativeRefusal :: String -> Maybe String
nativeRefusal text
  | fileUsed text =
      Just $ "@@ FILES WITHOUT A BROWSER\n"
        ++ "This program uses elm/file (File, File.Select, File.Download), which works in a browser page (WASM, or JavaScript output).\n"
        ++ "Native executables and C output have no browser to select or download files. Build the page instead:\n"
        ++ "\n"
        ++ "    fmn make src/Main.fmn --output=index.html --target=wasm\n"
        ++ "\n"
        ++ "or JavaScript with --output=main.js. A native program reads and writes files with the FileSystem module."
  | otherwise = Nothing
