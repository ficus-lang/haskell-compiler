{-# LANGUAGE OverloadedStrings #-}
module Playground.Rules
  ( Route(..)
  , Api(..)
  , route
  , Target(..)
  , target
  , isModulePath
  , entryOf
  , Save(..)
  , decodePath
  , decodeSave
  , decodeDelete
  , decodeCompile
  , json
  , jsonError
  , conflict
  , notFound
  , redirect
  , jsonBytes
  , jsonString
  , object
  , list
  , asset
  , mimeOf
  , manifest
  , historyStep
  , historyName
  , snapshotName
  , snapshotTime
  , historyLimit
  , starterElmJson
  , hex
  , timeLimitMs
  , memoryMb
  , toInt
  , sameSecret
  , decodeWith
  , text_
  , splitOn
  )
  where

-- PG-3 (docs/notes/PG-3.md): what `fmn playground` answers, without input or output, in both compilers (translated by t5). The
-- server (Playground.Host) carries requests, Playground does the files and the compiles.
--
-- Every request must name the server's own address in Host (127.0.0.1:PORT or localhost:PORT; else 421: DNS rebinding) and begin
-- with /TOKEN/ (else 403). POST goes to /TOKEN/api/NAME only and must also carry Origin http://127.0.0.1:PORT or
-- http://localhost:PORT and `Authorization: Bearer TOKEN` (else 403): a page of another site can neither read the token nor set them.
-- Every answer has no-store, nosniff, no-referrer (the token is in the URL) and DENY for frames.

import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.UTF8 as BU
import qualified Data.Char as Char
import qualified Data.List as List
import Data.Word (Word8)

import qualified Develop.Serve as Serve
import qualified Json.Decode as D
import qualified Json.String as Json
import qualified Playground.Host as Host



-- ROUTES


data Route
  = Answer Serve.Response
  | Asset String          -- a file of the page, below the token
  | Page                  -- index.html, with the stored theme (PG-5)
  | Manifest
  | DiskElmJson           -- bundle/elm.json: the project's elm.json, for Download
  | Health
  | Call Api BS.ByteString


data Api
  = ApiProject
  | ApiList
  | ApiRead
  | ApiSave
  | ApiDelete
  | ApiCompile
  | ApiPackages           -- PG-5
  | ApiPackageAdd
  | ApiPackageRemove
  | ApiTheme


route :: String -> Int -> Host.Request -> Route
route token port (Host.Request method path host origin authorization body) =
  let
    here = [ "127.0.0.1:" ++ show port, "localhost:" ++ show port ]
    origins = map ("http://" ++) here
    prefix = "/" ++ token ++ "/"
    rest = drop (length prefix) path
  in
  if not (maybe False (\h -> elem (map Char.toLower h) here) host) then
    Answer (refusal 421 "421 Misdirected Request: this server answers http://127.0.0.1:PORT only\n")
  else if sameSecret path ("/" ++ token) then
    Answer (redirect prefix)
  else if not (sameSecret (take (length prefix) path) prefix) || null token then
    Answer (refusal 403 "403 Forbidden: the address must have the playground's token; fmn playground prints it\n")
  else if method == "POST" then
    if not (maybe False (\o -> elem o origins) origin) then
      Answer (refusal 403 "403 Forbidden: Origin\n")
    else if not (maybe False (sameSecret ("Bearer " ++ token)) authorization) then
      Answer (refusal 403 "403 Forbidden: Authorization\n")
    else
      case rest of
        "api/project" -> Call ApiProject body
        "api/list" -> Call ApiList body
        "api/read" -> Call ApiRead body
        "api/save" -> Call ApiSave body
        "api/delete" -> Call ApiDelete body
        "api/compile" -> Call ApiCompile body
        "api/packages" -> Call ApiPackages body
        "api/package-add" -> Call ApiPackageAdd body
        "api/package-remove" -> Call ApiPackageRemove body
        "api/theme" -> Call ApiTheme body
        _ -> Answer (refusal (if List.isPrefixOf "api/" rest then 404 else 405) "POST goes to api/ only\n")
  else
    case rest of
      "" -> Page
      "index.html" -> Page
      "manifest.json" -> Manifest
      "bundle/elm.json" -> DiskElmJson
      "api/health" -> Health
      _ | List.isPrefixOf "api/" rest -> Answer (refusal 405 "405 Method Not Allowed: api/ takes POST\n")
        | otherwise -> Asset rest


-- | PG-3b: equal strings, in a time that depends on their lengths only (the token's length is no secret): every character is
-- compared, and the first difference does not end the comparison.
sameSecret :: String -> String -> Bool
sameSecret a b =
  length a == length b && List.foldl' (\n (x, y) -> if x == y then n else n + 1) (0 :: Int) (zip a b) == 0


headers :: String -> [(String, String)]
headers mime =
  [ ("Content-Type", mime)
  , ("Cache-Control", "no-store")
  , ("X-Content-Type-Options", "nosniff")
  , ("Referrer-Policy", "no-referrer")
  , ("X-Frame-Options", "DENY")
  ]


refusal :: Int -> String -> Serve.Response
refusal status text =
  Serve.Response status (headers "text/plain;charset=utf-8") (Serve.Bytes (BU.fromString text))


notFound :: Serve.Response
notFound =
  refusal 404 "404 Not Found\n"


redirect :: String -> Serve.Response
redirect location =
  Serve.Response 302 (("Location", location) : headers "text/plain;charset=utf-8") (Serve.Bytes "")


asset :: String -> BS.ByteString -> Serve.Response
asset name bytes =
  Serve.Response 200 (headers (mimeOf name)) (Serve.Bytes bytes)


mimeOf :: String -> String
mimeOf name
  | List.isSuffixOf ".html" name = "text/html;charset=utf-8"
  | List.isSuffixOf ".css" name = "text/css;charset=utf-8"
  | List.isSuffixOf ".js" name || List.isSuffixOf ".mjs" name = "text/javascript;charset=utf-8"
  | List.isSuffixOf ".json" name = "application/json"
  | List.isSuffixOf ".png" name = "image/png"
  | otherwise = "text/plain;charset=utf-8"


json :: Int -> B.Builder -> Serve.Response
json status builder =
  Serve.Response status (headers "application/json") (Serve.Bytes (LBS.toStrict (B.toLazyByteString builder)))


jsonError :: Int -> String -> Serve.Response
jsonError status why =
  json status (object [ ("ok", "false"), ("error", jsonString why) ])


conflict :: String -> Serve.Response
conflict why =
  json 409 (object [ ("ok", "false"), ("conflict", "true"), ("error", jsonString why) ])


manifest :: FilePath -> String -> B.Builder
manifest dir name =
  object [ ("local", "true"), ("dir", jsonString dir), ("name", jsonString name) ]



-- JSON OUT


object :: [(String, B.Builder)] -> B.Builder
object fields =
  B.char7 '{' <> commas (map (\(k, v) -> jsonString k <> B.char7 ':' <> v) fields) <> B.char7 '}'


list :: [B.Builder] -> B.Builder
list items =
  B.char7 '[' <> commas items <> B.char7 ']'


commas :: [B.Builder] -> B.Builder
commas items =
  case items of
    [] -> mempty
    first : others -> first <> mconcat (map (B.char7 ',' <>) others)


jsonString :: String -> B.Builder
jsonString text =
  jsonBytes (BU.fromString text)


-- | A JSON string of UTF-8 bytes: `"` and `\` escaped, control characters as \u00XX.
jsonBytes :: BS.ByteString -> B.Builder
jsonBytes bytes =
  B.char7 '"' <> escapeFrom mempty bytes <> B.char7 '"'


escapeFrom :: B.Builder -> BS.ByteString -> B.Builder
escapeFrom done bytes =
  let (plain, rest) = BS.span (\b -> b >= 0x20 && b /= 0x22 && b /= 0x5C) bytes in
  if BS.null rest
    then done <> B.byteString plain
    else escapeFrom (done <> B.byteString plain <> escapeByte (BS.index rest 0)) (BS.drop 1 rest)


escapeByte :: Word8 -> B.Builder
escapeByte b =
  case b of
    0x22 -> B.string7 "\\\""
    0x5C -> B.string7 "\\\\"
    0x0A -> B.string7 "\\n"
    0x0D -> B.string7 "\\r"
    0x09 -> B.string7 "\\t"
    _ -> B.string7 ("\\u00" ++ [ digit (div (fromIntegral b) 16), digit (mod (fromIntegral b) 16) ])


hex :: BS.ByteString -> String
hex bytes =
  concatMap (\b -> [ digit (div (fromIntegral b) 16), digit (mod (fromIntegral b) 16) ]) (BS.foldr (:) [] bytes)


digit :: Int -> Char
digit n =
  if n < 10 then Char.chr (48 + n) else Char.chr (87 + n)



-- JSON IN


data Save =
  Save String BS.ByteString (Maybe BS.ByteString)     -- path, source, base (the text the page last had from disk; Nothing: a new file)


bytes_ :: D.Decoder () BS.ByteString
bytes_ =
  fmap unescape D.jsonString


text_ :: D.Decoder () String
text_ =
  fmap BU.toString bytes_


-- | The bytes of a JSON string (Json.String keeps the escapes); as Lsp.Rules.unescape, from backslash to backslash.
unescape :: Json.String -> BS.ByteString
unescape string =
  strictBytes (unescapeFrom mempty (strictBytes (Json.toBuilder string)))


strictBytes :: B.Builder -> BS.ByteString
strictBytes builder =
  LBS.toStrict (B.toLazyByteString builder)


unescapeFrom :: B.Builder -> BS.ByteString -> B.Builder
unescapeFrom done bytes =
  let (plain, rest) = BS.breakSubstring "\\" bytes in
  if BS.length rest < 2
    then done <> B.byteString bytes
    else
      let
        before = done <> B.byteString plain
        letter = BS.index rest 1
        after = BS.drop 2 rest
      in
      if letter == 0x75       -- u
        then unescapeCode before after
        else unescapeFrom (before <> B.word8 (escaped letter)) after


escaped :: Word8 -> Word8
escaped letter =
  case letter of
    0x6E -> 10
    0x74 -> 9
    0x72 -> 13
    0x62 -> 8
    0x66 -> 12
    _ -> letter


-- | after `\u`: four hex digits, and a second `\uXXXX` for the low half of a surrogate pair
unescapeCode :: B.Builder -> BS.ByteString -> B.Builder
unescapeCode done bytes =
  let
    code = hexAt bytes 0
    rest = BS.drop 4 bytes
    low = if BS.length rest >= 6 && BS.index rest 0 == 0x5C && BS.index rest 1 == 0x75 then hexAt rest 2 else 0
  in
  if code >= 0xD800 && code < 0xDC00 && low >= 0xDC00 && low < 0xE000
    then unescapeFrom (done <> B.charUtf8 (Char.chr (0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)))) (BS.drop 6 rest)
    else
      if code >= 0xD800 && code < 0xE000
        then unescapeFrom (done <> B.charUtf8 '\xFFFD') rest
        else unescapeFrom (done <> B.charUtf8 (Char.chr code)) rest


hexAt :: BS.ByteString -> Int -> Int
hexAt bytes from =
  if BS.length bytes < from + 4 then 0xFFFD else
  List.foldl' (\n i -> 16 * n + hexValue (BS.index bytes i)) 0 [ from, from + 1, from + 2, from + 3 ]


hexValue :: Word8 -> Int
hexValue b
  | b >= 48 && b <= 57 = fromIntegral b - 48
  | b >= 65 && b <= 70 = fromIntegral b - 55
  | b >= 97 && b <= 102 = fromIntegral b - 87
  | otherwise = 0


decodeWith :: D.Decoder () a -> BS.ByteString -> IO (Maybe a)
decodeWith decoder body =
  do  result <- D.fromByteString decoder body
      return (either (const Nothing) Just result)


decodePath :: BS.ByteString -> IO (Maybe String)
decodePath =
  decodeWith (D.field "path" text_)


decodeSave :: BS.ByteString -> IO (Maybe Save)
decodeSave =
  decodeWith (Save <$> D.field "path" text_ <*> D.field "source" bytes_ <*> D.maybeField "base" bytes_)


decodeDelete :: BS.ByteString -> IO (Maybe (String, BS.ByteString))
decodeDelete =
  decodeWith ((,) <$> D.field "path" text_ <*> D.field "base" bytes_)


-- | main (`src/Main.elm`), and the modules (paths below src/)
decodeCompile :: BS.ByteString -> IO (Maybe (String, [(String, BS.ByteString)]))
decodeCompile =
  decodeWith ((,) <$> D.field "main" text_ <*> D.field "modules" (D.list ((,) <$> D.field "path" text_ <*> D.field "source" bytes_)))



-- WHAT CAN BE WRITTEN


-- | A module below DIR/src, or the project file DIR/elm.json or DIR/firmiana.json. Nothing else of the project is ever written.
data Target
  = Module String
  | ProjectFile String


target :: String -> Maybe Target
target path =
  if path == "elm.json" || path == "firmiana.json" then Just (ProjectFile path)
  else if isModulePath path then Just (Module path)
  else Nothing


-- | `Name.elm`, `Name.fmn`, `A/B/Name.elm`: every part a capital ASCII letter and then letters, digits or `_`; no `.`, `..`, `\`,
-- drive or absolute path can pass.
isModulePath :: String -> Bool
isModulePath path =
  let parts = splitOn '/' path in
  length path <= 240 && not (null parts) &&
  all isName (init parts) &&
  (case reverse (last parts) of
     'm' : 'l' : 'e' : '.' : name -> isName (reverse name)
     'n' : 'm' : 'f' : '.' : name -> isName (reverse name)
     _ -> False)


isName :: String -> Bool
isName name =
  case name of
    c : cs -> Char.isAsciiUpper c && all (\x -> Char.isAsciiUpper x || Char.isAsciiLower x || Char.isDigit x || x == '_') cs
    [] -> False


splitOn :: Char -> String -> [String]
splitOn c text =
  case break (== c) text of
    (before, []) -> [before]
    (before, _ : after) -> before : splitOn c after


-- | `src/Main.elm` -> `Main.elm`
entryOf :: String -> Maybe String
entryOf main =
  if List.isPrefixOf "src/" main && isModulePath (drop 4 main) then Just (drop 4 main) else Nothing



-- HISTORY


historyLimit :: Int
historyLimit =
  20


-- | The folder of a module's snapshots below .playground-history: `Data/Stack.elm` -> `Data.Stack.elm`.
historyName :: Target -> String
historyName t =
  case t of
    Module path -> map (\c -> if c == '/' then '.' else c) path
    ProjectFile name -> name


snapshotName :: Int -> String
snapshotName at =
  show at ++ ".snap"


snapshotTime :: String -> Maybe Int
snapshotTime name =
  let digits = take (length name - 5) name in
  if List.isSuffixOf ".snap" name && not (null digits) && length digits < 18 && all Char.isDigit digits then Just (toInt digits) else Nothing


-- | Of ASCII digits only (the callers check)
toInt :: String -> Int
toInt =
  List.foldl' (\n c -> 10 * n + Char.ord c - 48) 0


-- | A new snapshot at `now` among those at `times` (any order): its time, and the times to delete. As PG-2b's History.add: the newest is
-- provisional (replaced while the one before it is under 30 s older); past 20, the interior one whose removal leaves the smallest gap
-- for its age goes.
historyStep :: Int -> [Int] -> (Int, [Int])
historyStep now times =
  let
    sorted = List.sort times
    at = case reverse sorted of { newest : _ -> max now (newest + 1); [] -> now }
    (base, replaced) =
      case reverse sorted of
        newest : prev : older | at - prev < 30000 -> (reverse (prev : older), [newest])
        _ -> (sorted, [])
  in
  (at, replaced ++ thin at (base ++ [at]))


thin :: Int -> [Int] -> [Int]
thin now times =
  if length times <= historyLimit then []
  else
    let gone = cheapest now times in
    gone : thin now (List.delete gone times)


cheapest :: Int -> [Int] -> Int
cheapest now times =
  let
    -- the cost (next - previous) / (now - it), as a fraction of whole seconds: compared by cross-multiplying (below 10^17 for
    -- ten years), so that both compilers compare integers
    costs = zipWith3 (\p c n -> ((div (n - p) 1000 + 1, div (max 0 (now - c)) 1000 + 1), c)) times (drop 1 times) (drop 2 times)
    cheaper (a, b) (x, y) = a * y < x * b
  in
  case costs of
    [] -> case times of { _ : second : _ -> second; first : _ -> first; [] -> 0 }
    first : others -> snd (List.foldl' (\best x -> if cheaper (fst x) (fst best) then x else best) first others)



-- STARTING A PROJECT


-- | The elm.json of a new playground folder: `fmn init`'s for an application.
starterElmJson :: BS.ByteString
starterElmJson =
  BU.fromString $ unlines
    [ "{"
    , "    \"type\": \"application\","
    , "    \"source-directories\": ["
    , "        \"src\""
    , "    ],"
    , "    \"elm-version\": \"0.19.3\","
    , "    \"dependencies\": {"
    , "        \"direct\": {"
    , "            \"elm/browser\": \"1.0.2\","
    , "            \"elm/core\": \"1.0.5\","
    , "            \"elm/html\": \"1.0.0\""
    , "        },"
    , "        \"indirect\": {"
    , "            \"elm/json\": \"1.1.3\","
    , "            \"elm/time\": \"1.0.0\","
    , "            \"elm/url\": \"1.0.0\","
    , "            \"elm/virtual-dom\": \"1.0.3\""
    , "        }"
    , "    },"
    , "    \"test-dependencies\": {"
    , "        \"direct\": {},"
    , "        \"indirect\": {}"
    , "    }"
    , "}"
    ]



-- LIMITS


-- | A compile is killed after 60 s (FIRMIANA_PLAYGROUND_TIMEOUT_MS for the tests).
timeLimitMs :: Maybe String -> Int
timeLimitMs override =
  case override of
    Just digits | not (null digits) && length digits < 9 && all Char.isDigit digits -> toInt digits
    _ -> 60000


-- | ... and has at most 4 GB of data (FIRMIANA_PLAYGROUND_MEMORY_MB).
memoryMb :: Maybe String -> Int
memoryMb override =
  case override of
    Just digits | not (null digits) && length digits < 7 && all Char.isDigit digits -> toInt digits
    _ -> 4096
