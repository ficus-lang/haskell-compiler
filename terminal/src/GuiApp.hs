{-# LANGUAGE OverloadedStrings, PatternGuards #-}
module GuiApp
  ( Plan(..)
  , prepare
  , allowOf
  , readGuiJson
  , pack
  , nativeDir
  , packNative
  , nativeUnsupportedProblem
  , noCompilerProblem
  , nativeBuild
  , appId
  , idParser
  , idWithoutGuiProblem
  , cliProblem
  , shareDir
  , outputId
  , noHostProblem
  , noWindowsHostProblem
  , windowsNameNote
  )
  where


-- GUI-R1: `make --output=NAME.gui`, a packed desktop app: a copy of the generic host (gui-host), then the embedded WASM
-- page (the index.html of `make` without --output), the app's gui.json and its id, then a 64 byte trailer. The contract is
-- gui-host/docs/PAYLOAD.md (payload version 2); a change there needs a new version number here.
--
-- R4b: natively (the default since GUI-R4f; --target=wasm gives the WASM app above) the app is the program itself, compiled natively and linked with the host library of
-- <bin>/../share/firmiana/gui-native (HostReactor.compile); that executable's own `pack` writes the same payload around the native
-- page (PAYLOAD.md, "Native link").
--
-- The host is <bin>/../share/firmiana/gui-host, found as Firmiana.Dist finds the wasi-sdk. gui.json is the raw bytes of the "gui"
-- value of the manifest's "firmiana" object (FFI-D8), empty when there is none.

import qualified Control.Exception as Exception
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BS8
import Data.Bits (shiftL, (.|.))
import Data.Char (isAsciiLower, isAsciiUpper, isDigit, toLower)
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.Exit as Exit
import qualified System.FilePath as FP
import System.IO (hClose, hFlush, hPutStrLn, openBinaryTempFile, stderr, stdout)
import qualified System.Process as Proc

import Chmod (chmod)
import qualified Firmiana.Manifest as Manifest
import qualified Firmiana.Mono.HostServices as HostServices
import qualified File
import qualified Json.Decode as JD
import qualified Json.String as Json
import qualified Root as R
import Terminal (Parser(..))
import qualified Wasm
import qualified Win64


-- | what the checks before the build settle: where to write, what the app is made of, the app id
data Plan =
  Plan
    { _out :: FilePath
    , _kind :: Kind
    , _id :: String
    , _win :: Bool             -- WIN-A: --target=win64 or win64-wasm: _out is NAME.exe and the host is Windows's
    }


data Kind
  = WasmApp FilePath      -- the generic host to copy
  | NativeApp FilePath    -- R4b: share/firmiana/gui-native, to link the program with


-- | the gui-native directory of a native app, Nothing for a WASM one
nativeDir :: Plan -> Maybe FilePath
nativeDir plan =
  case _kind plan of
    NativeApp dir -> Just dir
    WasmApp _ -> Nothing


-- | <bin>/../share/firmiana
shareDir :: IO FilePath
shareDir =
  do  exe <- Env.getExecutablePath
      return (FP.takeDirectory (FP.takeDirectory exe) FP.</> "share" FP.</> "firmiana")



-- BEFORE THE BUILD


-- | the checks that need no build; `out` ends in .gui, `idFlag` is --id
prepare :: FilePath -> Maybe String -> [FilePath] -> Bool -> Maybe Wasm.Target -> IO (Either String Plan)
prepare out idFlag paths debug target =
  do  share <- shareDir
      -- WIN-A (rev 804): a Windows app takes its host files from beside the Linux ones, whatever the build host is
      let win = Win64.isWindows target
      let host = share FP.</> (if win then "gui-host.exe" else "gui-host")
      let native = share FP.</> (if win then "gui-native-win64" else "gui-native")
      let written = if win then Win64.exeName out else out
      let name = maybe (FP.takeBaseName out) id idFlag     -- for the report; the id itself is outputId's
      hasHost <- Dir.doesFileExist host
      missing <- filterMissing [ native FP.</> file | file <- [ "libfmngui.a", "fmn_host.h", "link.txt" ] ]
      isDir <- Dir.doesDirectoryExist written
      -- GUI-R4f (rev 575): native is the default; --target=wasm (on Windows: win64-wasm) the WASM app
      let isNative = target /= Just Wasm.TargetWasm && target /= Just Wasm.TargetWin64Wasm
      return $
        case () of
          _ | length paths /= 1 -> Left (entryProblem out)
            | debug -> Left (debugProblem out)
            | isDir -> Left (directoryProblem written)
            | null (outputId out idFlag) -> Left (noIdProblem name (idFlag /= Nothing))
            | isNative, file : _ <- missing -> Left (if win then noWindowsNativeProblem file else noNativeProblem file)
            | isNative -> Right (Plan written (NativeApp native) (outputId out idFlag) win)
            | not hasHost -> Left (if win then noWindowsHostProblem host else noHostProblem host)
            | otherwise -> Right (Plan written (WasmApp host) (outputId out idFlag) win)
  where
    filterMissing [] = return []
    filterMissing (file : files) =
      do  there <- Dir.doesFileExist file
          rest <- filterMissing files
          return (if there then rest else file : rest)


-- | the id of the app written to `out`: from --id, else from the file name without its extension (also `gui pack`)
outputId :: FilePath -> Maybe String -> String
outputId out idFlag = appId (maybe (FP.takeBaseName out) id idFlag)


-- | PAYLOAD.md, "App id": ASCII letters (lower case) and digits; every run of other characters becomes one '-'; no '-' at
-- the start; at most 63 characters; no '-' at the end. Empty: no usable name.
appId :: String -> String
appId = dropEnd . take 63 . dropWhile (== '-') . collapse
  where
    keep c = isAsciiLower c || isAsciiUpper c || isDigit c
    collapse [] = []
    collapse text@(c : rest)
      | keep c = toLower c : collapse rest
      | otherwise = '-' : collapse (dropWhile (not . keep) text)
    dropEnd = reverse . dropWhile (== '-') . reverse


idParser :: Parser String
idParser =
  Parser
    { _singular = "app id"
    , _plural = "app ids"
    , _parser = Just
    , _suggest = \_ -> return []
    , _examples = \_ -> return [ "myapp" ]
    }



-- GUI.JSON


-- | the bytes of "firmiana"."gui" in elm.json or firmiana.json, empty when absent; the shape is checked as the host reads it, so
-- that a bad one fails here and not at the app's start. The service names are checked against the list the host installs
-- (share/firmiana/gui-host-services.txt, one name per line), when there is one.
readGuiJson :: R.Root -> IO (Either String BS.ByteString)
readGuiJson root =
  do  manifest <- File.readUtf8 (R.elm_json root)
      case Manifest.rawField "firmiana" manifest >>= Manifest.rawField "gui" of
        Nothing -> return (Right BS.empty)
        Just raw ->
          do  result <- JD.fromByteString guiDecoder raw
              case result of
                Left _ -> return (Left (badGuiJsonProblem (R.manifestName root)))
                Right (used, allow) ->
                  do  list <- (FP.</> "gui-host-services.txt") <$> shareDir
                      there <- Dir.doesFileExist list
                      known <- if there then Just . serviceNames <$> BS.readFile list else return Nothing
                      return $
                        case [ (port, service) | Just names <- [known], (port, service) <- used, notElem (BS8.pack service) names ] of
                          [] ->
                            -- GUI-R3c: "allow" names only services of the GUI host (Firmiana.Mono.HostServices keeps the list)
                            case [ s | s <- allow, s `notElem` HostServices.knownServices ] of
                              [] -> Right raw
                              s : _ -> Left (unknownAllowProblem (R.manifestName root) s)
                          (port, service) : _ ->
                            Left (unknownServiceProblem (R.manifestName root) port service list (maybe [] id known))
  where
    serviceNames = filter (not . BS.null) . map (BS8.filter (`notElem` (" \t\r" :: String))) . BS8.lines


-- | {"ports": {OUT: {"service": STRING, "reply": STRING}, ...}, "allow": [STRING, ...], ...}; "ports" and "allow" are optional, other
-- keys are left alone. The result: each port with its service, and the allowed services
guiDecoder :: JD.Decoder () ([(String, String)], [String])
guiDecoder =
  do  _ <- JD.keys
      ports' <- maybe [] id <$> JD.maybeField "ports" ports
      allow <- maybe [] id <$> JD.maybeField "allow" (map Json.toChars <$> JD.list JD.jsonString)
      return (ports', allow)
  where
    ports = JD.keys >>= mapM (\name -> JD.field name (port (BS8.unpack name)))
    port name =
      do  service <- JD.field "service" JD.jsonString
          _ <- JD.field "reply" JD.jsonString
          return (name, Json.toChars service)


-- | GUI-R3c: the services in "allow" of the gui.json bytes that readGuiJson accepted (none when there are no gui settings)
allowOf :: BS.ByteString -> IO [String]
allowOf raw =
  if BS.null raw then return [] else either (const []) snd <$> JD.fromByteString guiDecoder raw



-- THE PAYLOAD


magic :: BS.ByteString
magic = "FIRMIGUI"


payloadVersion :: Int
payloadVersion = 2


-- | write the app: the generic part of the host, the page, gui.json, the id and the trailer; mode 0755
pack :: Plan -> FilePath -> BS.ByteString -> IO ()
pack (Plan out kind name win) pagePath json =
  do  hostPath <- case kind of
                    WasmApp host -> return host
                    NativeApp _ -> ioError (userError "GuiApp.pack: a native app is packed by its own executable")
      bytes <- BS.readFile hostPath
      -- WIN-A (PAYLOAD.md, PE files): the payload of a signed host would be after the certificate table: drop the signature
      let (unsigned, wasSigned) = if win then dropSignature bytes else (bytes, False)
      if wasSigned then hFlush stdout >> hPutStrLn stderr ("Note: the signature of " ++ hostPath ++ " is dropped: sign " ++ out ++ " after this build.") else return ()
      let host = genericPart unsigned
      page <- BS.readFile pagePath
      let ident = BS8.pack name
      let pageOff = BS.length host
      let jsonOff = pageOff + BS.length page
      let idOff = jsonOff + BS.length json
      let u64 = B.word64LE . fromIntegral
      let u32 = B.word32LE . fromIntegral
      writeExecutable out $
        B.byteString host <> B.byteString page <> B.byteString json <> B.byteString ident
        <> u64 pageOff <> u64 (BS.length page)
        <> u64 jsonOff <> u64 (BS.length json)
        <> u64 idOff <> u64 (BS.length ident)
        <> u32 payloadVersion <> u32 (0 :: Int)
        <> B.byteString magic


-- | R4b: `APP pack page -o X.gui --id NAME`, where APP is the linked program and gui.json goes in from beside the page. Packed
-- into a temporary file beside the output (as writeExecutable), and APP is removed. Left = the report
packNative :: Plan -> FilePath -> FilePath -> BS.ByteString -> IO (Either String ())
packNative plan@(Plan out _ name win) app page json
  -- WIN-A: a Windows program cannot run here, so the compiler packs it itself
  | win =
      do  outcome <- Exception.try (pack plan { _kind = WasmApp app } page json)
          Dir.removeFile app
          return $
            case outcome of
              Right () -> Right ()
              Left e -> Left (packProblem out (show (e :: Exception.IOException)))
  | otherwise =
  do  let beside = FP.replaceFileName page "gui.json"
      stale <- Dir.doesFileExist beside
      if stale then Dir.removeFile beside else return ()
      if BS.null json then return () else BS.writeFile beside json
      let dir = case FP.takeDirectory out of { "" -> "."; d -> d }
      Dir.createDirectoryIfMissing True dir
      (tmp, handle) <- openBinaryTempFile dir (FP.takeFileName out ++ ".tmp")
      hClose handle
      let args = [ "pack", page, "-o", tmp, "--id", name ]
      result <- Exception.try (Proc.readProcessWithExitCode app args "")
      outcome <-
        case result of
          Right (Exit.ExitSuccess, _, _) ->
            do  Dir.renameFile tmp out
                return (Right ())
          Right (Exit.ExitFailure n, _, err) ->
            failed tmp ("exit code " ++ show n ++ ":\n\n" ++ err)
          Left e ->
            failed tmp (show (e :: Exception.IOException))
      Dir.removeFile app
      return outcome
  where
    failed tmp why =
      do  there <- Dir.doesFileExist tmp
          if there then Dir.removeFile tmp else return ()
          return (Left (packProblem out why))


-- | PAYLOAD.md, "PE files": a signed PE file without its certificate table and with an empty security directory, and whether it
-- was signed. Any other file as it is. The up to 7 zero bytes a signer puts before the table go too, when a payload ends there
dropSignature :: BS.ByteString -> (BS.ByteString, Bool)
dropSignature file =
  if signed then (trimmed (BS.take entry file <> BS.replicate 8 0 <> BS.take (tableOff - entry - 8) (BS.drop (entry + 8) file)), True)
  else (file, False)
  where
    size = BS.length file
    pe = le 60 4
    magicNumber = le (pe + 24) 2
    entry = pe + 24 + (if magicNumber == 0x20b then 144 else 128)     -- data directory 4
    tableOff = le entry 4
    tableLen = le (entry + 4) 4
    signed =
      size >= 64 && BS.take 2 file == "MZ" && pe + 26 <= size && BS.take 4 (BS.drop pe file) == "PE\0\0"
      && (magicNumber == 0x10b || magicNumber == 0x20b) && entry + 8 <= size
      && tableOff >= entry + 8 && tableLen > 0 && tableOff + tableLen <= size
    le :: Int -> Int -> Int
    le at count =
      BS.foldr (\byte acc -> (acc `shiftL` 8) .|. fromIntegral byte) 0 (BS.take count (BS.drop at file))
    trimmed cut =
      case [ start | k <- [0 .. 7], let start = BS.take (BS.length cut - k) cut, magic `BS.isSuffixOf` start
           , BS.null (snd (BS.span (== 0) (BS.drop (BS.length cut - k) cut))) ] of
        exact : _ -> exact
        [] -> cut


-- | PAYLOAD.md, "Writing" 1: a host that already ends in a payload is copied up to its page_off only
genericPart :: BS.ByteString -> BS.ByteString
genericPart host
  | size >= 64 && BS.drop 56 trailer == magic && le 48 4 == payloadVersion && le 0 8 <= size - 64 = BS.take (le 0 8) host
  | otherwise = host
  where
    size = BS.length host
    trailer = BS.drop (size - 64) host
    le :: Int -> Int -> Int
    le at count =
      BS.foldr (\byte acc -> (acc `shiftL` 8) .|. fromIntegral byte) 0 (BS.take count (BS.drop at trailer))


-- | through a temporary file beside `out`, so that a running app can be built again and a failure leaves no half app
writeExecutable :: FilePath -> B.Builder -> IO ()
writeExecutable out bytes =
  do  let dir = case FP.takeDirectory out of { "" -> "."; d -> d }
      Dir.createDirectoryIfMissing True dir
      Exception.bracketOnError
        (openBinaryTempFile dir (FP.takeFileName out ++ ".tmp"))
        (\(tmp, handle) -> hClose handle >> Dir.removeFile tmp)
        (\(tmp, handle) ->
          do  B.hPutBuilder handle bytes
              hClose handle
              chmod tmp 0o755
              Dir.renameFile tmp out)




-- PROBLEMS


entryProblem :: FilePath -> String
entryProblem out =
  "@@ GUI APP ENTRY\n"
  ++ "A .gui app has one page, so it needs exactly one entry file:\n"
  ++ "\n"
  ++ "    fmn make src/Main.fmn --output=" ++ out


debugProblem :: FilePath -> String
debugProblem out =
  "@@ DEBUG WITH A GUI APP\n"
  ++ "--debug adds the Elm Debugger, which a .gui app (" ++ out ++ ") does not have. Remove --debug, or debug the program\n"
  ++ "as a page in a browser:\n"
  ++ "\n"
  ++ "    fmn make src/Main.fmn --debug --output=debug.html"


noNativeProblem :: FilePath -> String
noNativeProblem file =
  "@@ NO NATIVE GUI LIBRARY\n"
  ++ "A native .gui app is your program linked with the Firmiana GUI host's library, but this file is missing:\n"
  ++ "\n"
  ++ "    " ++ file ++ "\n"
  ++ "\n"
  ++ "It is part of the Linux x86-64 distribution, in share/firmiana/gui-native beside the directory of the fmn executable.\n"
  ++ "From the gui-host sources: make install PREFIX=<prefix>, with fmn in <prefix>/bin. Or build the app with\n"
  ++ "--target=wasm: it runs your program as WebAssembly in the generic host."


noWindowsNativeProblem :: FilePath -> String
noWindowsNativeProblem file =
  "@@ NO NATIVE GUI LIBRARY FOR WINDOWS\n"
  ++ "A native Windows .gui app is your program linked with the Firmiana GUI host's library for Windows, but this file is missing:\n"
  ++ "\n"
  ++ "    " ++ file ++ "\n"
  ++ "\n"
  ++ "It comes with the Windows GUI host, which this release may not have yet. --target=win64-wasm instead runs your\n"
  ++ "program as WebAssembly in the generic Windows host."


noWindowsHostProblem :: FilePath -> String
noWindowsHostProblem host =
  "@@ NO GUI HOST FOR WINDOWS\n"
  ++ "A Windows .gui app is a copy of the Firmiana GUI host for Windows with your page appended, but there is no host at\n"
  ++ "\n"
  ++ "    " ++ host ++ "\n"
  ++ "\n"
  ++ "It comes with the Windows GUI host, which this release may not have yet."


-- | WIN-A (rev 654): `--output=NAME.gui` writes NAME.exe for Windows, and says so
windowsNameNote :: Plan -> String
windowsNameNote plan =
  "Note: a Windows app is a .exe file, so --output=" ++ FP.takeFileName (FP.replaceExtension (_out plan) "gui")
  ++ " wrote " ++ _out plan ++ "."


-- | GUI-R4f: a native .gui (the default) without a C compiler
noCompilerProblem :: FilePath -> String -> String
noCompilerProblem out problem =
  "@@ NO C COMPILER FOR A NATIVE GUI APP\n"
  ++ "A .gui app (" ++ out ++ ") is native by default: your program compiled with a C compiler and linked with the GUI host's\n"
  ++ "library. " ++ unlines (drop 1 (lines problem))
  ++ "\n"
  ++ "Or build the WebAssembly app, which needs no C compiler:\n"
  ++ "\n"
  ++ "    fmn make src/Main.fmn --output="
  ++ (if FP.takeExtension out == ".exe" then FP.replaceExtension out "gui" ++ " --target=win64-wasm" else out ++ " --target=wasm")


nativeUnsupportedProblem :: FilePath -> String
nativeUnsupportedProblem out =
  "@@ NOT IN A NATIVE GUI APP\n"
  ++ "The program reads from the console (Console.readLine, readChunk, readAll or readAllBytes), and a .gui app\n"
  ++ "(" ++ out ++ ") has no console to read."


-- | GUI-R4e: the build is a native .gui (the default since GUI-R4f), whose reactor takes asynchronous extern tasks (Make's refusals)
nativeBuild :: Maybe (Plan, a) -> Bool
nativeBuild guiApp =
  case guiApp of
    Just (plan, _) | Just _ <- nativeDir plan -> True
    _ -> False


packProblem :: FilePath -> String -> String
packProblem out why =
  "@@ PACKING THE APP FAILED\n"
  ++ "The program was compiled and linked, but its `pack` did not write " ++ out ++ " (" ++ why ++ ")"


unknownServiceProblem :: String -> String -> String -> FilePath -> [BS.ByteString] -> String
unknownServiceProblem manifest port service list names =
  "@@ UNKNOWN GUI SERVICE\n"
  ++ "In the \"gui\" settings of " ++ manifest ++ ", the port " ++ show port ++ " asks for the service " ++ show service ++ ",\n"
  ++ "which the GUI host does not have. Its services, from " ++ list ++ ":\n"
  ++ "\n"
  ++ concatMap (\n -> "    " ++ BS8.unpack n ++ "\n") names


directoryProblem :: FilePath -> String
directoryProblem out =
  "@@ OUTPUT IS A DIRECTORY\n"
  ++ "I cannot write the app " ++ out ++ ": there is a directory of that name."


noIdProblem :: String -> Bool -> String
noIdProblem name fromFlag =
  "@@ NO APP ID\n"
  ++ "The app id names the app's stored data. It is made of the ASCII letters and digits of "
  ++ (if fromFlag then "--id" else "the output name") ++ ",\n"
  ++ "and " ++ show name ++ " has none. Give one:\n"
  ++ "\n"
  ++ "    fmn make src/Main.fmn --output=app.gui --id=myapp"


noHostProblem :: FilePath -> String
noHostProblem host =
  "@@ NO GUI HOST\n"
  ++ "A .gui app is a copy of the Firmiana GUI host with your page appended, but there is no host at\n"
  ++ "\n"
  ++ "    " ++ host ++ "\n"
  ++ "\n"
  ++ "It is part of the Linux x86-64 distribution, in share/firmiana beside the directory of the fmn executable. From the\n"
  ++ "gui-host sources: make install PREFIX=<prefix>, with fmn in <prefix>/bin."


idWithoutGuiProblem :: String
idWithoutGuiProblem =
  "@@ ID WITHOUT A GUI APP\n"
  ++ "--id names a packed desktop app, so it needs --output=NAME.gui."


cliProblem :: FilePath -> String
cliProblem out =
  "@@ COMMAND LINE PROGRAM AS A GUI APP\n"
  ++ "main is a Cli.program, which runs from a command line, not in a window (" ++ out ++ "). Build an executable instead:\n"
  ++ "\n"
  ++ "    fmn make src/Main.fmn --output=main"


unknownAllowProblem :: String -> String -> String
unknownAllowProblem manifest service =
  "@@ UNKNOWN GUI SERVICE\n"
  ++ "In the \"gui\" settings of " ++ manifest ++ ", \"allow\" lists the service " ++ show service ++ ", which the GUI host does not have.\n"
  ++ "Its services:\n"
  ++ "\n"
  ++ concatMap (\n -> "    " ++ n ++ "\n") HostServices.knownServices


badGuiJsonProblem :: String -> String
badGuiJsonProblem manifest =
  "@@ BAD GUI SETTINGS\n"
  ++ "The \"gui\" value of the \"firmiana\" object in " ++ manifest ++ " goes into the app as its gui.json, and it must be an\n"
  ++ "object like this (\"allow\" and \"ports\" are optional):\n"
  ++ "\n"
  ++ "    \"gui\": { \"allow\": [\"dialog.open\", \"file.read\"],\n"
  ++ "             \"ports\": { \"askOpen\": { \"service\": \"dialog.open\", \"reply\": \"opened\" } } }"
