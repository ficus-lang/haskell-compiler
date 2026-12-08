{-# LANGUAGE ForeignFunctionInterface, OverloadedStrings #-}
module GuiApp
  ( Plan(..)
  , prepare
  , readGuiJson
  , pack
  , appId
  , idParser
  , idWithoutGuiProblem
  , cliProblem
  )
  where


-- GUI-R1: `make --output=NAME.gui`, a packed desktop app: a copy of the generic host (gui-host), then the embedded WASM
-- page (the index.html of `make` without --output), the app's gui.json and its id, then a 64 byte trailer. The contract is
-- gui-host/docs/PAYLOAD.md (payload version 2); a change there needs a new version number here.
--
-- The host is <bin>/../share/ficus/gui-host, found as Ficus.Dist finds the wasi-sdk. gui.json is the raw bytes of the "gui"
-- value of the manifest's "ficus" object (FFI-D8), empty when there is none.

import qualified Control.Exception as Exception
import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BS8
import Data.Bits (shiftL, (.|.))
import Data.Char (isAsciiLower, isAsciiUpper, isDigit, toLower)
import Foreign.C.Error (throwErrnoPathIfMinus1_)
import Foreign.C.String (CString)
import Foreign.C.Types (CInt(..))
import qualified GHC.Foreign
import GHC.IO.Encoding (getFileSystemEncoding)
import qualified System.Directory as Dir
import qualified System.Environment as Env
import qualified System.FilePath as FP
import System.IO (hClose, openBinaryTempFile)
import System.Posix.Types (CMode(..))

import qualified Ficus.Manifest as Manifest
import qualified File
import qualified Json.Decode as JD
import qualified Root as R
import Terminal (Parser(..))
import qualified Wasm


-- | what the checks before the build settle: where to write, which host to copy, the app id
data Plan =
  Plan
    { _out :: FilePath
    , _host :: FilePath
    , _id :: String
    }



-- BEFORE THE BUILD


-- | the checks that need no build; `out` ends in .gui, `idFlag` is --id
prepare :: FilePath -> Maybe String -> [FilePath] -> Bool -> Maybe Wasm.Target -> IO (Either String Plan)
prepare out idFlag paths debug target =
  do  exe <- Env.getExecutablePath
      let host = FP.takeDirectory (FP.takeDirectory exe) FP.</> "share" FP.</> "ficus" FP.</> "gui-host"
      let name = maybe (FP.takeBaseName out) id idFlag
      hasHost <- Dir.doesFileExist host
      isDir <- Dir.doesDirectoryExist out
      return $
        case () of
          _ | length paths /= 1 -> Left (entryProblem out)
            | debug -> Left (debugProblem out)
            | maybe False (/= Wasm.TargetWasm) target -> Left (nativeProblem out)
            | isDir -> Left (directoryProblem out)
            | null (appId name) -> Left (noIdProblem name (idFlag /= Nothing))
            | not hasHost -> Left (noHostProblem host)
            | otherwise -> Right (Plan out host (appId name))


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


-- | the bytes of "ficus"."gui" in elm.json or ficus.json, empty when absent; the shape is checked as the host reads it, so
-- that a bad one fails here and not at the app's start (the service names are the host's business)
readGuiJson :: R.Root -> IO (Either String BS.ByteString)
readGuiJson root =
  do  manifest <- File.readUtf8 (R.elm_json root)
      case Manifest.rawField "ficus" manifest >>= Manifest.rawField "gui" of
        Nothing -> return (Right BS.empty)
        Just raw ->
          do  result <- JD.fromByteString guiDecoder raw
              return $
                case result of
                  Right () -> Right raw
                  Left _ -> Left (badGuiJsonProblem (R.manifestName root))


-- | {"ports": {OUT: {"service": STRING, "reply": STRING}, ...}, ...}; "ports" is optional, other keys are left alone
guiDecoder :: JD.Decoder () ()
guiDecoder =
  do  _ <- JD.keys
      _ <- JD.maybeField "ports" ports
      return ()
  where
    ports = JD.keys >>= mapM_ (\name -> JD.field name port)
    port =
      do  _ <- JD.field "service" JD.jsonString
          _ <- JD.field "reply" JD.jsonString
          return ()



-- THE PAYLOAD


magic :: BS.ByteString
magic = "FICUSGUI"


payloadVersion :: Int
payloadVersion = 2


-- | write the app: the generic part of the host, the page, gui.json, the id and the trailer; mode 0755
pack :: Plan -> FilePath -> BS.ByteString -> IO ()
pack (Plan out hostPath name) pagePath json =
  do  host <- genericPart <$> BS.readFile hostPath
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


-- the mode is exactly 0755 whatever the umask (System.Directory sets the owner's bits only)
foreign import ccall unsafe "chmod" c_chmod :: CString -> CMode -> IO CInt


chmod :: FilePath -> CMode -> IO ()
chmod path mode =
  do  encoding <- getFileSystemEncoding
      GHC.Foreign.withCString encoding path $ \cpath ->
        throwErrnoPathIfMinus1_ "chmod" path (c_chmod cpath mode)



-- PROBLEMS


entryProblem :: FilePath -> String
entryProblem out =
  "@@ GUI APP ENTRY\n"
  ++ "A .gui app has one page, so it needs exactly one entry file:\n"
  ++ "\n"
  ++ "    ficus make src/Main.fic --output=" ++ out


debugProblem :: FilePath -> String
debugProblem out =
  "@@ DEBUG WITH A GUI APP\n"
  ++ "--debug adds the Elm Debugger, which a .gui app (" ++ out ++ ") does not have. Remove --debug, or debug the program\n"
  ++ "as a page in a browser:\n"
  ++ "\n"
  ++ "    ficus make src/Main.fic --debug --output=debug.html"


nativeProblem :: FilePath -> String
nativeProblem out =
  "@@ NATIVE GUI APP\n"
  ++ "A .gui app (" ++ out ++ ") runs your program as WebAssembly in the host's window; a native one is not built yet.\n"
  ++ "Remove --target=native."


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
  ++ "    ficus make src/Main.fic --output=app.gui --id=myapp"


noHostProblem :: FilePath -> String
noHostProblem host =
  "@@ NO GUI HOST\n"
  ++ "A .gui app is a copy of the Ficus GUI host with your page appended, but there is no host at\n"
  ++ "\n"
  ++ "    " ++ host ++ "\n"
  ++ "\n"
  ++ "It is part of the Linux x86-64 distribution, in share/ficus beside the directory of the ficus executable. From the\n"
  ++ "gui-host sources: make install PREFIX=<prefix>, with ficus in <prefix>/bin."


idWithoutGuiProblem :: String
idWithoutGuiProblem =
  "@@ ID WITHOUT A GUI APP\n"
  ++ "--id names a packed desktop app, so it needs --output=NAME.gui."


cliProblem :: FilePath -> String
cliProblem out =
  "@@ COMMAND LINE PROGRAM AS A GUI APP\n"
  ++ "main is a Cli.program, which runs from a command line, not in a window (" ++ out ++ "). Build an executable instead:\n"
  ++ "\n"
  ++ "    ficus make src/Main.fic --output=main"


badGuiJsonProblem :: String -> String
badGuiJsonProblem manifest =
  "@@ BAD GUI SETTINGS\n"
  ++ "The \"gui\" value of the \"ficus\" object in " ++ manifest ++ " goes into the app as its gui.json, and it must be an\n"
  ++ "object like this (\"ports\" is optional):\n"
  ++ "\n"
  ++ "    \"gui\": { \"ports\": { \"askOpen\": { \"service\": \"dialog.open\", \"reply\": \"opened\" } } }"
