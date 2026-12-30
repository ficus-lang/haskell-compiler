module Wasm
  ( Target(..)
  , targetParser
  , checkOutput
  , impliedTarget
  , precheck
  , compile
  , compileUnit
  , sdkVersionMajor
  , stackSize
  , wasmFlags
  )
  where

-- W0 (docs/WASM-DESIGN.md sections 6 and 7): `fmn make --target=wasm --output=NAME.wasm` builds a WASI command (a program
-- with `main`). The C is generated as for the native target (Native, DX0: elm-stuff/firmiana-native/NAME.wasm.c), then compiled
-- and linked by the clang of one pinned wasi-sdk release, found through WASI_SDK_PATH. That release brings clang, wasm-ld,
-- compiler-rt and the wasi-libc sysroot together, so no -nodefaultlibs workaround (WASM-SPIKE) is needed.
-- FMN_NO_BIG_STACK is implied (WASI preview1 has no threads: the stack is set at link time, 8 MB), and --stack-first makes a
-- stack overflow trap instead of overwriting static data.

import qualified Control.Exception as E
import qualified Data.ByteString.Char8 as BS
import qualified Data.Char as Char
import qualified Data.List as List
import qualified System.Directory as Dir
import qualified Firmiana.Dist as Dist
import qualified System.Exit as Exit
import qualified System.FilePath as FP

import qualified CcFlags
import qualified CcMessages

import Terminal (Parser(..))
import qualified WasmReactor
import qualified WasmSize
import qualified WasmYield
import qualified WasmYieldO9


data Target
  = TargetNative
  | TargetWasm
  | TargetWin64        -- WIN-A (Win64)
  | TargetWin64Wasm    -- WIN-A: the WebAssembly page in a Windows .gui (GuiApp)
  deriving (Eq)


targetParser :: Parser Target
targetParser =
  Parser
    { _singular = "target"
    , _plural = "targets"
    , _parser = \s -> case s of { "wasm" -> Just TargetWasm; "native" -> Just TargetNative; _ -> Nothing }
    , _suggest = \_ -> return ["wasm", "native"]
    , _examples = \_ -> return ["wasm", "native"]
    }


-- | the pinned wasi-sdk release (its VERSION file starts with this major number)
sdkVersionMajor :: String
sdkVersionMajor = "34"


-- | the linked shadow stack (bytes): 8 MB (WASM-DESIGN section 6)
stackSize :: Int
stackSize = 8388608


-- | the target of the build: --output=NAME.wasm and --output=NAME.mjs imply --target=wasm (WASM-DESIGN section 9)
impliedTarget :: Maybe Target -> Maybe FilePath -> Maybe Target
impliedTarget target exe =
  case (target, exe) of
    (Nothing, Just out) | isWasmOutput out -> Just TargetWasm
    _ -> target


isWasmOutput :: FilePath -> Bool
isWasmOutput out =
  FP.takeExtension out == ".wasm" || WasmReactor.isReactorOutput out


-- | Nothing when the combination of --target and --output is valid, else the report. `isExe`/`exe`: an executable output.
-- W2: NAME.mjs is a reactor (NAME.wasm and the shim NAME.mjs)
checkOutput :: Maybe Target -> Maybe (FilePath, Bool) -> Maybe String
checkOutput target exeOut =
  let isWasmName = maybe False (isWasmOutput . fst) exeOut in
  case (target, exeOut) of
    (Just TargetWasm, Just (_, True)) | isWasmName -> Nothing
    (Just TargetWasm, _) ->
      Just ( "@@ WASM OUTPUT\n"
             ++ "--target=wasm builds WebAssembly, so it needs an output file NAME.wasm (a WASI command) or NAME.mjs (a reactor\n"
             ++ "with its JavaScript module), for example\n"
             ++ "\n"
             ++ "    fmn make src/Main.fmn --output=main.wasm" )
    (_, Just _) | isWasmName ->
      Just ( "@@ WASM OUTPUT\n"
             ++ "The output file ends in " ++ maybe ".wasm" (FP.takeExtension . fst) exeOut ++ ", which is WebAssembly, but the target is native.\n"
             ++ "Leave out --target=native, or give an output name without an extension for a native executable." )
    _ -> Nothing


-- | the wasi-sdk pieces: clang and the sysroot, or the report that names what is missing (in the "@@ TITLE" form)
data Sdk = Sdk { _clang :: FilePath, _sysroot :: FilePath }


findSdk :: IO (Either String Sdk)
findSdk =
  do  candidates <- Dist.wasiSdkCandidates
      results <- mapM (\(name, dir) -> checkSdk name dir) candidates
      -- the first directory that is a good SDK wins; a directory that exists but is bad is reported before "not found"
      case [ sdk | Right sdk <- results ] of
        sdk : _ -> return (Right sdk)
        [] ->
          do  explicit <- Dist.explicitWasiSdk
              let bad = [ why | Left (True, why) <- results ]
              return $ Left $
                case (explicit, results) of
                  -- DIST-3: an explicit WASI_SDK_PATH is the only candidate: name it, list nothing else
                  (Just _, Left (_, why) : _) -> noSdkAt why
                  _ -> noSdk (case bad of { why : _ -> why; [] -> "No wasi-sdk was found." })


-- | (whether the directory exists, the reason it is not usable)
checkSdk :: String -> FilePath -> IO (Either (Bool, String) Sdk)
checkSdk name dir0 =
  do  dir <- Dir.makeAbsolute dir0
      isDir <- Dir.doesDirectoryExist dir
      let versionFile = dir FP.</> "VERSION"
          clang = dir FP.</> "bin" FP.</> "clang"
          sysroot = dir FP.</> "share" FP.</> "wasi-sysroot"
          from = name ++ " (" ++ dir ++ ")"
      hasVersion <- Dir.doesFileExist versionFile
      version <- if hasVersion then readFirstLine versionFile else return ""
      hasClang <- Dir.doesFileExist clang
      hasSysroot <- Dir.doesDirectoryExist (sysroot FP.</> "lib" FP.</> "wasm32-wasip1")
      return $
        if not isDir then Left (False, from ++ " is not a directory.")
        else if not hasVersion then Left (True, "There is no VERSION file in " ++ from ++ ", so I cannot check the release.")
        else if not (versionOk version) then
          Left (True, "The wasi-sdk in " ++ from ++ " is version " ++ show version ++ "; Firmiana needs " ++ sdkVersionMajor ++ ".x.")
        else if not hasClang then Left (True, "There is no clang at " ++ clang ++ ".")
        else if not hasSysroot then Left (True, "There is no wasm32-wasip1 sysroot at " ++ sysroot ++ ".")
        else Right (Sdk clang sysroot)


versionOk :: String -> Bool
versionOk v =
  let (major, rest) = span Char.isDigit v in
  major == sdkVersionMajor && (null rest || "." `List.isPrefixOf` rest)


readFirstLine :: FilePath -> IO String
readFirstLine path =
  do  text <- readFile path
      let line = takeWhile (/= '\n') text
      length line `seq` return (List.dropWhileEnd Char.isSpace (dropWhile Char.isSpace line))


noSdk :: String -> String
noSdk what =
  "@@ NO WASI SDK\n"
    ++ what ++ "\n"
    ++ "\n"
    ++ "--target=wasm needs wasi-sdk " ++ sdkVersionMajor ++ ".x (clang, wasm-ld, compiler-rt and the wasi-libc sysroot in one\n"
    ++ "release). I looked, in this order, in:\n"
    ++ "  1. $WASI_SDK_PATH\n"
    ++ "  2. <the directory of fmn>/../share/firmiana/wasi-sdk\n"
    ++ "  3. /opt/wasi-sdk\n"
    ++ "Install wasi-sdk there, or set WASI_SDK_PATH to its directory, the one that holds VERSION, bin/clang and\n"
    ++ "share/wasi-sysroot."


noSdkAt :: String -> String
noSdkAt why =
  "@@ NO WASI SDK\n"
    ++ why ++ "\n"
    ++ "\n"
    ++ "WebAssembly needs wasi-sdk " ++ sdkVersionMajor ++ ".x. WASI_SDK_PATH is set, so I looked nowhere else.\n"
    ++ "Set it to the directory that holds VERSION, bin/clang and share/wasi-sysroot, or unset it to use the\n"
    ++ "default places."


-- | Nothing when the wasi-sdk is usable, else the report (checked before anything is built)
precheck :: IO (Maybe String)
precheck =
  either Just (const Nothing) <$> findSdk


-- | the flags of section 6 for the command model, before the C file (also the reactor and the shim builds).
-- W4b: -fno-jump-tables, because Cranelift (wasmtime) lowers a br_table to a clamped jump table and an indirect jump, where
-- a compare chain is predicted better (WASM-DESIGN section 5, "Measured (W4)": BinaryTrees -27%, SieveStream -10%).
wasmFlags :: FilePath -> Bool -> [String]
wasmFlags sysroot debug =
  [ "--target=wasm32-wasip1", "--sysroot=" ++ sysroot
  , "-std=c99", "-ffp-contract=off", "-fno-math-errno" ] ++ (if debug then ["-O0", "-g"] else CcFlags.optimized ++ ["-fno-jump-tables"]) ++
  [ "-DFMN_NO_BIG_STACK" ]


linkFlags :: [String]
linkFlags =
  [ "--no-wasm-opt"     -- WASM-SIZE-1: clang would run a wasm-opt it finds on PATH by itself; a page's run is ours (WasmSize)
  , "-Wl,--stack-first", "-Wl,-z,stack-size=" ++ show stackSize, "-Wl,--max-memory=4294967296" ]


-- | WEB-size: what the link drops from a release module. wasi-libc and compiler-rt are shipped with DWARF, which wasm-ld copies
-- into the output (more than half of a small page). A reactor (a page's module, or a host's) loses the function names too; a
-- WASI command keeps them, for wasmtime's backtraces and for profiles. --debug keeps everything. The code is the same either way.
stripFlags :: Bool -> Bool -> [String]
stripFlags debug reactor
  | debug = []
  | reactor = ["-Wl,--strip-all"]
  | otherwise = ["-Wl,--strip-debug"]


-- | compile and link `cFile` into the WASI command `out`; `objects` and `extra` as in Native.compile. Left = the report
-- W2: an `out` NAME.mjs is a reactor: the unit of WasmReactor.glueText beside the C, linked to NAME.wasm with -mexec-model=reactor,
-- and the shim written to NAME.mjs (`moduleName`: the main module, for `Elm.<Module>.init`)
-- WASM-SIZE-1: a release reactor is built for size (WasmSize; `small`: --small; `say`: a line beside a successful build)
compile :: Maybe Bool -> Bool -> Bool -> (String -> IO ()) -> String -> FilePath -> FilePath -> [FilePath] -> [String] -> IO (Either String ())
compile domRecover debug small say moduleName cFile out objects extra =
  do  found <- findSdk
      case found of
        Left problem -> return (Left problem)
        Right (Sdk clang sysroot)
          | WasmReactor.isReactorOutput out ->
              do  let glue = FP.replaceExtension cFile "reactor.c"
                      wasmOut = WasmReactor.wasmPathFor out
                      args = wasmFlags sysroot debug ++ WasmSize.pageFlags debug small ++ ["-mexec-model=reactor"] ++ linkFlags ++ stripFlags debug True ++ [glue] ++ objects ++ ["-o", wasmOut] ++ extra ++ ["-lm"]
                  loop <- WasmReactor.hasLoop cFile
                  writeFile glue (WasmReactor.glueText cFile loop)
                  -- WASM-yield: the drain of the program's scheduler stops on a budget (WasmYield; the C file is the reactor's own)
                  program <- BS.readFile cFile
                  patched <- either (return . Left) (\t -> Right <$> BS.writeFile cFile (BS.pack t)) (WasmYield.patchProgram (BS.unpack program) >>= WasmYieldO9.patchConc)
                  Dir.createDirectoryIfMissing True (FP.takeDirectory out)
                  built <- either (return . Left) (const (runClang clang args "@@ WASM COMPILE FAILED" ("so there is no " ++ wasmOut ++ "."))) patched
                  optimized <- case built of
                                 Right () | not debug -> WasmSize.optimize say wasmOut
                                 _ -> return built
                  case optimized of
                    Left problem -> return (Left problem)
                    Right () ->
                      do  writeFile out (WasmReactor.shimText domRecover program wasmOut moduleName)
                          if debug then return () else WasmSize.compactShimFile out
                          return (Right ())
          | otherwise ->
              do  let args = wasmFlags sysroot debug ++ linkFlags ++ stripFlags debug False ++ [cFile] ++ objects ++ ["-o", out] ++ extra ++ ["-lm"]
                  Dir.createDirectoryIfMissing True (FP.takeDirectory out)
                  runClang clang args "@@ WASM COMPILE FAILED" ("so there is no " ++ out ++ ".")


-- | FFI-a2 shims for the wasm target: `args0` (flags, -c, source, -o, object) after the target flags
compileUnit :: Bool -> FilePath -> Maybe FilePath -> [String] -> IO (Either String ())
compileUnit debug out messages args0 =
  do  found <- findSdk
      case found of
        Left problem -> return (Left problem)
        Right (Sdk clang sysroot) ->
          runClangTo messages clang (wasmFlags sysroot debug ++ args0) "@@ WASM SHIM FAILED" ("so there is no " ++ out ++ ".")


runClang :: FilePath -> [String] -> String -> String -> IO (Either String ())
runClang =
  runClangTo Nothing


-- | FFI-CHECK: `messages`: the file for those of clang, else they go to the terminal
runClangTo :: Maybe FilePath -> FilePath -> [String] -> String -> String -> IO (Either String ())
runClangTo messages clang args title consequence =
  do  result <- E.try (CcMessages.run messages clang args)
      return $
        case result of
          Left e ->
            Left (noSdk ("I could not run " ++ clang ++ ": " ++ show (e :: E.IOException)))
          Right Exit.ExitSuccess ->
            Right ()
          Right (Exit.ExitFailure n) ->
            Left ( title ++ "\n"
                   ++ "The wasi-sdk clang failed (exit code " ++ show n ++ "), " ++ consequence ++ "\n"
                   ++ "\n"
                   ++ "The command was:\n"
                   ++ "\n"
                   ++ "    " ++ List.unwords (clang : args) ++ "\n"
                   ++ "\n"
                   ++ "The C that Firmiana generates should always compile, so this is probably a bug in Firmiana."
                 )
