{-# LANGUAGE OverloadedStrings #-}
module WebHtml
  ( Default(..)
  , defaultOutput
  , defaultWasm
  , reactorFor
  , writePage
  , noSdkNotice
  , cliExeName
  )
  where


-- WEB-html (docs/WASM-DESIGN.md section 9, "Output kinds"): HTML pages over the WASM reactor of W2, and the output of `make` without
-- --output.
--
-- * `--output=NAME.html --target=wasm`: NAME.html, NAME.mjs (the shim) and NAME.wasm, separate files for serving (a page loads the
--   shim as a module, the shim fetches NAME.wasm beside it).
-- * no --output, one main: a `Cli.program` gives a native executable (NAME.wasm with --target=wasm), NAME the main module's file
--   name in lower case; a page (Browser programs, Html, a plain worker) gives index.html: WASM when the wasi-sdk is found, with the
--   .wasm (base64) and the shim inside the page, so that it opens from file:// as Elm's does (browsers refuse to fetch a .wasm
--   from file://); else Elm's JavaScript page with a one-line notice. --debug, an Elm module (.elm) and --target=native keep
--   Elm's JavaScript page (rev 273: --debug with HTML output is JS with Elm's Debugger).
-- The page is Elm's (Generate.Html.sandwich): the same head, `<pre id="elm">`, the same display of an initialization error, and the
-- program as the global `app` (Elm's `var app`: its ports), set once init's promise resolves.

import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.Char as Char
import Data.Bits ((.&.), shiftL, shiftR, (.|.))
import qualified System.Directory as Dir
import qualified System.FilePath as FP

import qualified WasmReactor


-- | WEB-html: does `make` without --output give a WASM page when it can (False: Elm's JavaScript page, as before WEB-html)?
-- Switched on in the last commit of WEB-html (DOM-d merged, its gates passed; the WEB-html gate step covers it).
defaultWasm :: Bool
defaultWasm = True


-- | what `make` without --output builds
data Default
  = DefaultJs (Maybe String)   -- Elm's choice (index.html, or elm.js for several mains); Just: the notice to print first
  | DefaultPage                -- index.html with the WASM inside
  | DefaultExe FilePath        -- a Cli.program: the executable NAME (NAME.wasm with --target=wasm)


-- | the default for the entry files `paths`; `debug`: --debug; `target`: Just True for --target=wasm, Just False for
-- --target=native; `sdk`: the wasi-sdk is usable
defaultOutput :: [FilePath] -> Bool -> Maybe Bool -> IO Bool -> IO Default
defaultOutput paths debug target sdk =
  case paths of
    [path] ->
      do  cli <- importsCli path
          if cli
            then return (DefaultExe (cliExeName path ++ (if target == Just True then ".wasm" else "")))
            else page
    _ -> return (DefaultJs Nothing)
  where
    elmOnly = all ((== ".elm") . FP.takeExtension) paths
    page
      | target == Just True = return DefaultPage
      | debug || elmOnly || target == Just False || not defaultWasm = return (DefaultJs Nothing)
      | otherwise = do { ok <- sdk; return (if ok then DefaultPage else DefaultJs (Just noSdkNotice)) }


noSdkNotice :: String
noSdkNotice =
  "Notice: no wasi-sdk found (set WASI_SDK_PATH), so index.html is JavaScript; it would be WebAssembly with one."


-- | the executable of a Cli.program built without --output: src/Main.fic gives `main`
cliExeName :: FilePath -> FilePath
cliExeName path =
  map Char.toLower (FP.takeBaseName path)


-- | a Cli.program's main module imports Cli (a page may not: Cli is refused in browser programs, so the import decides before the
-- build which compiler path it takes). A line that starts with `import Cli` followed by a space or its end.
importsCli :: FilePath -> IO Bool
importsCli path =
  do  exists <- Dir.doesFileExist path
      if not exists then return False else
        do  text <- BS.readFile path
            return (any isCliImport (BC.lines text))
  where
    isCliImport line =
      case BC.stripPrefix "import Cli" (BC.filter (/= '\r') line) of
        Just rest -> BS.null rest || BC.head rest == ' '
        Nothing -> False


-- | the reactor (NAME.mjs, with NAME.wasm beside it) of the page `html`: beside it for the separate form; for the embedded form in
-- `stuffDir` (elm-stuff/ficus-web of the project)
reactorFor :: FilePath -> Bool -> FilePath -> FilePath
reactorFor html embedded stuffDir =
  if embedded
    then stuffDir FP.</> (FP.takeBaseName html FP.<.> "mjs")
    else FP.replaceExtension html "mjs"


-- | write the page `html` of the main module `moduleName`, whose reactor `mjs` (and its .wasm) is built: embedded = the shim and
-- the .wasm inside the page
writePage :: FilePath -> String -> FilePath -> Bool -> IO ()
writePage html moduleName mjs embedded =
  do  Dir.createDirectoryIfMissing True (FP.takeDirectory html)
      body <-
        if embedded then
          do  shim <- BS.readFile mjs
              wasm <- BS.readFile (WasmReactor.wasmPathFor mjs)
              return $
                B.byteString shim
                <> "\nconst ficWasmText = \"" <> base64 wasm <> "\";\n"
                <> "try {\n"
                <> "  const ficWasmChars = atob(ficWasmText), ficWasmBytes = new Uint8Array(ficWasmChars.length);\n"
                <> "  for (let i = 0; i < ficWasmChars.length; i++) ficWasmBytes[i] = ficWasmChars.charCodeAt(i);\n"
                <> "  globalThis.app = await init({ node: document.getElementById(\"elm\"), wasm: ficWasmBytes });\n"
                <> "}\n"
          else
            return $
              "import { init } from \"./" <> B.stringUtf8 (FP.takeFileName mjs) <> "\";\n"
              <> "try {\n"
              <> "  globalThis.app = await init({ node: document.getElementById(\"elm\") });\n"
              <> "}\n"
      B.writeFile html (sandwich moduleName body)


-- | Elm's page (Generate.Html.sandwich) around a module script
sandwich :: String -> B.Builder -> B.Builder
sandwich moduleName script =
  let name = B.stringUtf8 moduleName in
  "<!DOCTYPE HTML>\n<html>\n<head>\n  <meta charset=\"UTF-8\">\n  <title>" <> name <> "</title>\n"
  <> "  <style>body { padding: 0; margin: 0; }</style>\n</head>\n\n<body>\n\n<pre id=\"elm\"></pre>\n\n"
  <> "<script type=\"module\">\n" <> script
  <> "catch (e)\n{\n"
  <> "  // display initialization errors (e.g. bad flags, infinite recursion)\n"
  <> "  var header = document.createElement(\"h1\");\n"
  <> "  header.style.fontFamily = \"monospace\";\n"
  <> "  header.innerText = \"Initialization Error\";\n"
  <> "  var pre = document.getElementById(\"elm\");\n"
  <> "  document.body.insertBefore(header, pre);\n"
  <> "  pre.innerText = e;\n"
  <> "  throw e;\n"
  <> "}\n</script>\n\n</body>\n</html>"


base64 :: BS.ByteString -> B.Builder
base64 bytes
  | BS.length bytes >= 3 =
      let (chunk, rest) = BS.splitAt 3 bytes
          n = (w 0 chunk `shiftL` 16) .|. (w 1 chunk `shiftL` 8) .|. w 2 chunk
      in digit (n `shiftR` 18) <> digit (n `shiftR` 12) <> digit (n `shiftR` 6) <> digit n <> base64 rest
  | BS.length bytes == 2 =
      let n = (w 0 bytes `shiftL` 16) .|. (w 1 bytes `shiftL` 8)
      in digit (n `shiftR` 18) <> digit (n `shiftR` 12) <> digit (n `shiftR` 6) <> "="
  | BS.length bytes == 1 =
      let n = w 0 bytes `shiftL` 16
      in digit (n `shiftR` 18) <> digit (n `shiftR` 12) <> "=="
  | otherwise = mempty
  where
    w :: Int -> BS.ByteString -> Int
    w i s = fromIntegral (BS.index s i)
    digit :: Int -> B.Builder
    digit k = B.word8 (BS.index alphabet (k .&. 63))
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
