{-# LANGUAGE OverloadedStrings #-}
module WebHtml
  ( Default(..)
  , defaultOutput
  , defaultWasm
  , reactorFor
  , writePage
  , writeNativePage
  , isCliMain
  , cliExe
  , severalCliProblem
  , cliPageProblem
  , setRerun
  , takeRerun
  )
  where


-- WEB-html (docs/WASM-DESIGN.md section 9, "Output kinds"): HTML pages over the WASM reactor of W2, and the output of `make` without
-- --output.
--
-- * `--output=NAME.html --target=wasm`: NAME.html, NAME.mjs (the shim) and NAME.wasm, separate files for serving (a page loads the
--   shim as a module, the shim fetches NAME.wasm beside it).
-- * no --output, one main: a `Cli.program` (main's message type is Cli.Msg) gives a native executable NAME in the current directory
--   (NAME.wasm with --target=wasm; NAME.exe on Windows), NAME the entry's file name (src/Main.fic: Main); several entries of which
--   one is a Cli.program are an error that asks for --output, as is a directory named NAME; a page (Browser programs, Html, a plain
--   worker) gives index.html: WASM when the wasi-sdk is found, with the
--   .wasm (gzipped, WEB-size2; base64) and the shim inside the page, so that it opens from file:// as Elm's does (browsers
--   refuse to fetch a .wasm from file://); else Elm's JavaScript page with a one-line notice. --debug, an Elm module (.elm) and
--   --target=native keep Elm's JavaScript page (rev 273: --debug with HTML output is JS with Elm's Debugger).
-- The page is Elm's (Generate.Html.sandwich): the same head, `<pre id="elm">`, the same display of an initialization error, and the
-- program as the global `app` (Elm's `var app`: its ports), set once init's promise resolves.

import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import System.IO.Unsafe (unsafePerformIO)
import qualified System.Info
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Lazy as BL
import qualified Codec.Compression.GZip as GZip
import Data.Bits ((.&.), shiftL, shiftR, (.|.))
import qualified System.Directory as Dir
import qualified System.FilePath as FP

import qualified AST.Canonical as Can
import qualified AST.Optimized as Opt
import qualified AST.Prim.Module as Module
import qualified AST.Prim.TypeName as TypeName
import qualified Elm.ModuleName as ModuleName
import qualified Ficus.Dist as Dist
import qualified WasmReactor


-- | WEB-html: does `make` without --output give a WASM page when it can (False: Elm's JavaScript page, as before WEB-html)?
-- Switched on in the last commit of WEB-html (DOM-d merged, its gates passed; the WEB-html gate step covers it).
defaultWasm :: Bool
defaultWasm = True


-- | what `make` without --output builds before main's type is known (Make: a Cli.program found after the build gives an executable)
data Default
  = DefaultJs (Maybe String)   -- Elm's choice (index.html, or elm.js for several mains); Just: the notice to print first
  | DefaultPage                -- index.html with the WASM inside


-- | the default for the entry files `paths`; `debug`: --debug; `target`: Just True for --target=wasm, Just False for
-- --target=native; `sdk`: the wasi-sdk is usable
defaultOutput :: [FilePath] -> Bool -> Maybe Bool -> IO Bool -> IO Default
defaultOutput paths debug target sdk =
  case paths of
    [_] | target == Just True -> return DefaultPage
        | debug || elmOnly || target == Just False || not defaultWasm -> return (DefaultJs Nothing)
        | otherwise ->
            do  ok <- sdk
                explicit <- Dist.explicitWasiSdk
                return (if ok then DefaultPage else DefaultJs (Just (Dist.noSdkNotice explicit)))
    _ -> return (DefaultJs Nothing)
  where
    elmOnly = all ((== ".elm") . FP.takeExtension) paths


-- | is this main a Cli.program (overlay/Cli.fic: `type alias Program = Platform.Program () () Msg`, so its message type is Cli.Msg)?
isCliMain :: Opt.Main -> Bool
isCliMain main =
  case main of
    Opt.Dynamic msg _ -> isCliMsg msg
    Opt.Static -> False
  where
    isCliMsg t =
      case t of
        Can.TType (ModuleName.Canonical _ home) name _ -> Module.toChars home == "Cli" && TypeName.nameToChars name == "Msg"
        Can.TAlias _ _ _ (Can.Filled inner) -> isCliMsg inner
        Can.TAlias _ _ _ (Can.Holey inner) -> isCliMsg inner
        _ -> False


-- | the executable of a Cli.program built without --output, in the current directory: src/Main.fic gives Main (Main.exe on
-- Windows, Main.wasm with --target=wasm); Left: the report when a directory has that name
cliExe :: FilePath -> Bool -> IO (Either String FilePath)
cliExe entry wasm =
  do  let name = FP.takeBaseName entry ++ (if wasm then ".wasm" else if System.Info.os == "mingw32" then ".exe" else "")
      isDir <- Dir.doesDirectoryExist name
      return $
        if not isDir then Right name else
          Left ( "@@ OUTPUT IS A DIRECTORY\n"
                 ++ "This is a command line program (Cli.program), so without --output I would build the executable " ++ name ++ "\n"
                 ++ "in the current directory, but there is a directory of that name. Give the executable another name:\n"
                 ++ "\n"
                 ++ "    ficus make " ++ entry ++ " --output=" ++ FP.takeBaseName entry ++ "-cli" )


severalCliProblem :: [String] -> String
severalCliProblem names =
  "@@ SEVERAL EXECUTABLES\n"
  ++ "Without --output each command line program (Cli.program) would become an executable of its own, and that is not done\n"
  ++ "for several entries at once (" ++ unwords names ++ "). Build each with its own --output, for example\n"
  ++ "\n"
  ++ "    ficus make src/Main.fic --output=main"


cliPageProblem :: FilePath -> String
cliPageProblem html =
  "@@ COMMAND LINE PROGRAM AS A PAGE\n"
  ++ "main is a Cli.program, which runs from a command line, not in a page (" ++ html ++ "). Build an executable instead:\n"
  ++ "\n"
  ++ "    ficus make src/Main.fic --output=main          (or --output=main.wasm)"


-- | a Cli.program found after a JavaScript build (the default without a wasi-sdk, --debug, --target=native): Make builds again
-- with --output=NAME (the C overlays differ from the JavaScript ones, so the first build cannot be reused)
{-# NOINLINE rerun #-}
rerun :: IORef (Maybe FilePath)
rerun = unsafePerformIO (newIORef Nothing)


setRerun :: FilePath -> IO ()
setRerun exe = writeIORef rerun (Just exe)


takeRerun :: IO (Maybe FilePath)
takeRerun = do { r <- readIORef rerun; writeIORef rerun Nothing; return r }


-- | the reactor (NAME.mjs, with NAME.wasm beside it) of the page `html`: beside it for the separate form; for the embedded form in
-- `stuffDir` (elm-stuff/ficus-web of the project)
reactorFor :: FilePath -> Bool -> FilePath -> FilePath
reactorFor html embedded stuffDir =
  if embedded
    then stuffDir FP.</> (FP.takeBaseName html FP.<.> "mjs")
    else FP.replaceExtension html "mjs"


-- | write the page `html` of the main module `moduleName`, whose reactor `mjs` (and its .wasm) is built: embedded = the shim and
-- the .wasm inside the page, the .wasm gzipped (WEB-size2) and unpacked by runtime/fic_wasm_unpack.js before init
writePage :: FilePath -> String -> FilePath -> Bool -> IO ()
writePage html moduleName mjs embedded =
  do  Dir.createDirectoryIfMissing True (FP.takeDirectory html)
      body <-
        if embedded then
          do  shim <- BS.readFile mjs
              wasm <- BS.readFile (WasmReactor.wasmPathFor mjs)
              return $
                B.byteString (compactShim shim)
                <> B.byteString (compactShim (BS8.pack WasmReactor.unpackJs))
                <> "\nconst ficWasmText = \"" <> base64 (gzip wasm) <> "\";\n"
                <> "try {\n"
                <> "  const ficWasmChars = atob(ficWasmText), ficWasmPacked = new Uint8Array(ficWasmChars.length);\n"
                <> "  for (let i = 0; i < ficWasmChars.length; i++) ficWasmPacked[i] = ficWasmChars.charCodeAt(i);\n"
                <> "  const ficWasmBytes = await ficUnpack(ficWasmPacked);\n"
                <> "  globalThis.app = await init({ node: document.getElementById(\"elm\"), wasm: ficWasmBytes });\n"
                <> "}\n"
          else
            return $
              "import { init } from \"./" <> B.stringUtf8 (FP.takeFileName mjs) <> "\";\n"
              <> "try {\n"
              <> "  globalThis.app = await init({ node: document.getElementById(\"elm\") });\n"
              <> "}\n"
      B.writeFile html (sandwich moduleName body)


-- | GUI-R5 (gui-host docs/GUI-D-DESIGN.md section 3): the GUI host's native page (B5) `html` of the main module `moduleName`, whose
-- program's C is `program`: Elm's page with the shim on the IPC transport (runtime/fic_transport_ipc.js) inside; no .wasm, the
-- program is native C linked into the host (R4b packs this page). The program's kind comes from the host (ficusChannel.kind).
-- GUI-R5d: init gets onTrace = window.__ficusTrace (the host's event trace hook; undefined when the host sets none).
writeNativePage :: FilePath -> String -> BS.ByteString -> IO ()
writeNativePage html moduleName program =
  do  Dir.createDirectoryIfMissing True (FP.takeDirectory html)
      B.writeFile html $ sandwich moduleName $
        B.byteString (compactShim (BS8.pack (WasmReactor.nativeShimText program moduleName)))
        <> "try {\n"
        <> "  globalThis.app = await init({ node: document.getElementById(\"elm\"), onTrace: window.__ficusTrace });\n"     -- GUI-R5d
        <> "}\n"


-- | WEB-size2: one gzip member without optional header fields (what ficGunzip of runtime/fic_wasm_unpack.js reads)
gzip :: BS.ByteString -> BS.ByteString
gzip =
  BL.toStrict . GZip.compressWith GZip.defaultCompressParams { GZip.compressLevel = GZip.bestCompression } . BL.fromStrict


-- | WEB-size: the shim as the embedded page carries it, without comment lines, blank lines and indentation. The code lines and
-- their breaks stay, so JavaScript's semicolon insertion is unchanged. The text is left as it is when a code line could open
-- something that spans lines: an odd number of backticks, an unclosed block comment, or a final backslash. NAME.mjs keeps all.
compactShim :: BS.ByteString -> BS.ByteString
compactShim text
  | any mayContinue code = text
  | otherwise = BS8.unlines code
  where
    code = filter isCode (map (BS8.dropWhile (\c -> c == ' ' || c == '\t')) (BS8.lines text))
    isCode line = not (BS.null line || "//" `BS.isPrefixOf` line)
    mayContinue line =
      odd (BS8.count '`' line)
      || ("/*" `BS.isInfixOf` line && not ("*/" `BS.isInfixOf` line))
      || "\\" `BS.isSuffixOf` line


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
