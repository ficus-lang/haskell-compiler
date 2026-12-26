module WasmSize
  ( pageFlags
  , optimize
  , compactShim
  , compactShimFile
  )
  where

-- WASM-SIZE-1 (docs/notes/WASM-SIZE.md): what makes the WebAssembly of a page (a release reactor: NAME.mjs, NAME.html, the page
-- in a .gui) smaller. WASI commands, --debug builds and native builds take none of it.
--
-- * The flags of clang: FMN_PAGE (runtime/fmn_rt.h: an empty free list is a call, the pool pop stays inline); with --small -Oz
--   and FMN_SMALL (the whole allocator is a function).
-- * binaryen's wasm-opt, when there is one: FIRMIANA_WASM_OPT, else wasm-opt on PATH. It is run here and named in the output; the
--   link switches clang's own run of it off (Wasm: --no-wasm-opt), so the module never depends silently on the machine.
-- * The shim without comment lines, blank lines and indentation.

import qualified Control.Exception as E
import qualified Data.ByteString as BS
import qualified Data.ByteString.Char8 as BS8
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.Process as Proc


-- | the flags of a page, after those of every WASM build (the last -O wins); `debug`: --debug; `small`: --small
pageFlags :: Bool -> Bool -> [String]
pageFlags debug small
  | debug = []
  | small = [ "-Oz", "-DFMN_PAGE", "-DFMN_SMALL" ]
  | otherwise = [ "-DFMN_PAGE" ]


-- | -Oz without the memory packing pass (it splits the data at runs of zeros: fewer raw bytes, but the module compresses worse),
-- and the features clang's output uses (--strip-all drops the section that would name them)
wasmOptFlags :: [String]
wasmOptFlags =
  [ "-Oz", "--skip-pass=memory-packing"
  , "--enable-bulk-memory", "--enable-sign-ext", "--enable-mutable-globals", "--enable-nontrapping-float-to-int"
  , "--enable-multivalue", "--enable-reference-types"
  ]


-- | run wasm-opt over the module `wasm` in place, when there is one, and `say` which; without one nothing happens. A wasm-opt
-- that FIRMIANA_WASM_OPT names and that fails is an error (Left = the report); one found on PATH that fails leaves the module as
-- clang made it, and says so.
optimize :: (String -> IO ()) -> FilePath -> IO (Either String ())
optimize say wasm =
  do  chosen <- Env.lookupEnv "FIRMIANA_WASM_OPT"
      case chosen of
        Just prog | not (null prog) -> runOpt say True prog wasm
        _ ->
          do  found <- Dir.findExecutable "wasm-opt"
              case found of
                Just prog -> runOpt say False prog wasm
                Nothing -> return (Right ())


runOpt :: (String -> IO ()) -> Bool -> FilePath -> FilePath -> IO (Either String ())
runOpt say explicit prog wasm =
  do  version <- output prog [ "--version" ]
      case version of
        Left why -> failed why
        Right text ->
          do  result <- output prog ([ wasm ] ++ wasmOptFlags ++ [ "-o", wasm ])
              case result of
                Left why -> failed why
                Right _ ->
                  do  say ("Optimized " ++ wasm ++ " with " ++ prog ++ " (" ++ takeWhile (\c -> c /= '\n' && c /= '\r') text ++ ")")
                      return (Right ())
  where
    failed why =
      if explicit then
        return $ Left $
          "@@ WASM OPT FAILED\n"
          ++ "I could not optimize " ++ wasm ++ " with the wasm-opt that FIRMIANA_WASM_OPT names:\n"
          ++ "\n"
          ++ "    " ++ prog ++ "\n"
          ++ "    " ++ why ++ "\n"
          ++ "\n"
          ++ "Set FIRMIANA_WASM_OPT to a wasm-opt of binaryen, or unset it: wasm-opt is optional."
      else
        do  say ("Note: " ++ prog ++ " failed (" ++ why ++ "), so " ++ wasm ++ " is as clang made it.")
            return (Right ())


-- | the standard output of a run that succeeded, else why it did not
output :: FilePath -> [String] -> IO (Either String String)
output prog args =
  do  result <- E.try (Proc.readProcessWithExitCode prog args "")
      return $
        case result of
          Left e -> Left (show (e :: E.IOException))
          Right (Exit.ExitSuccess, out, _) -> Right out
          Right (Exit.ExitFailure n, _, err) -> Left ("exit code " ++ show n ++ ": " ++ takeWhile (/= '\n') err)


-- | WEB-size: the shim without comment lines, blank lines and indentation, as a page carries it. The code lines and their breaks
-- stay, so JavaScript's semicolon insertion is unchanged. The text is left as it is when a code line could open something that
-- spans lines: an odd number of backticks, an unclosed block comment, or a final backslash.
compactShim :: BS.ByteString -> BS.ByteString
compactShim text
  | any mayContinue code = text
  | otherwise = BS8.unlines code
  where
    code = filter isCode (map (BS8.dropWhile (\c -> c == ' ' || c == '\t')) (BS8.lines text))
    isCode line = not (BS.null line || BS8.pack "//" `BS.isPrefixOf` line)
    mayContinue line =
      odd (BS8.count '`' line)
      || (BS8.pack "/*" `BS.isInfixOf` line && not (BS8.pack "*/" `BS.isInfixOf` line))
      || BS8.pack "\\" `BS.isSuffixOf` line


-- | NAME.mjs itself, compacted
compactShimFile :: FilePath -> IO ()
compactShimFile path =
  do  text <- BS.readFile path
      BS.writeFile path (compactShim text)
