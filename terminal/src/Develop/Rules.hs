{-# LANGUAGE OverloadedStrings, QuasiQuotes #-}
module Develop.Rules
  ( answer
  , safePath
  , redirect
  , hostAllowed
  , isLoopback
  , validAddress
  , mimeType
  , isSource
  , httpDate
  , parseHttpDate
  , byteRange
  , Range(..)
  , crashPage
  , sourcePage
  )
  where

-- WIN-D4b3 (docs/notes/WIN-D4B.md): what `reactor` answers to a request, without a server: which path gives which answer, the MIME types,
-- the index, not found, the code page, Last-Modified and 304, one range. Both compilers use it: the Haskell one below Snap
-- (Develop.Serve), the self-hosted one below Kernel.Serve (firmiana-tools/t5/kernel/Terminal/Develop/Serve.fmn). It is Elm's Develop.hs and
-- what it used of Snap's FileServe (serveDirectoryWith, serveFileAs, getSafePath), with the differences that the note lists. Translated
-- by t5: plain Haskell, no Snap, no time library (the dates are computed here).

import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.Char8 as BC
import qualified Data.ByteString.Lazy as LBS
import qualified Data.ByteString.UTF8 as BU
import qualified Data.Char as Char
import qualified Data.List as List
import qualified System.Directory as Dir
import System.FilePath ((</>))
import qualified System.FilePath as FP

import qualified AST.Prim.Module as Module
import qualified Develop.Generate.Help as Help
import qualified Develop.Generate.Index as Index
import qualified Develop.LoopbackHost as LoopbackHost
import qualified Develop.Serve as Serve
import qualified Develop.StaticFiles as StaticFiles
import qualified String as S



-- ANSWER


-- | `onWindows`: refuse what names another file there (Windows' own path rules); `checkHost`: the server listens on loopback only, and a
-- request must name it (DNS rebinding); `compile`: the answer for a source file (sourcePage, or crashPage).
answer :: Bool -> Bool -> (FilePath -> IO Serve.Response) -> Serve.Request -> IO Serve.Response
answer onWindows checkHost compile (Serve.Request path host ifModifiedSince range) =
  if checkHost && not (hostAllowed host) then
    return (text 421 ("Misdirected Request: this server answers to the names localhost, 127.0.0.1 and [::1] only.\n"
                      ++ "The request named: " ++ maybe "(no Host)" LoopbackHost.shown host ++ "\n"))
  else
    case safePath onWindows path of
      Nothing ->
        return notFound

      Just safe ->
        do  isFile <- Dir.doesFileExist safe
            if isFile
              then serveFile compile ifModifiedSince range safe
              else
                do  let rel = "." </> safe
                    isDir <- Dir.doesDirectoryExist rel
                    if isDir
                      then
                        if List.isSuffixOf "/" path
                          then index rel
                          else return (redirect safe)
                      else
                        return (asset safe)


notFound :: Serve.Response
notFound =
  Serve.Response 404 [("Content-Type", "text/html;charset=utf-8")] (page (Help.makePageHtml (Module.fromString [S.ascii|NotFound|]) Nothing))


text :: Int -> String -> Serve.Response
text status message =
  Serve.Response status [("Content-Type", "text/plain;charset=utf-8")] (Serve.Bytes (BU.fromString message))


page :: B.Builder -> Serve.Body
page builder =
  Serve.Bytes (LBS.toStrict (B.toLazyByteString builder))



-- SAFE PATH


-- | Snap's getSafePath on the decoded path (its leading `/` dropped): relative only, no `..` part, the parts joined again (so `a//b` is
-- `a/b`, and a trailing `/` goes). On Windows also no part that Windows reads otherwise than as a plain name in this folder.
safePath :: Bool -> String -> Maybe FilePath
safePath onWindows path =
  let
    rest = drop 1 path
    parts = FP.splitDirectories rest
  in
  if not (FP.isRelative rest) || elem ".." parts || elem '\NUL' rest then
    Nothing
  else if onWindows && not (all windowsName parts && not (elem '\\' rest)) then
    Nothing
  else
    Just (FP.joinPath parts)


-- | A part of a path that Windows takes for what it says: no drive or stream (`:`), no character that it forbids or reads as a pattern, no
-- control character, no dot or space at the end (Windows drops them: `A.elm.` would be A.elm, served as code), no device name (CON, NUL,
-- COM1, ... also with an extension: `nul.txt` is the device). `.` itself is a part that stays here.
windowsName :: String -> Bool
windowsName part =
  part == "."
  || ( not (any (\c -> elem c ("<>:\"|?*\\/" :: String) || Char.ord c < 32) part)
       && not (List.isSuffixOf "." part)
       && not (List.isSuffixOf " " part)
       && not (elem (map Char.toUpper (stem part)) devices)
     )


stem :: String -> String
stem part =
  List.dropWhileEnd (== ' ') (takeWhile (/= '.') part)


devices :: [String]
devices =
  ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$", "CLOCK$"]
  ++ map (\d -> "COM" ++ [d]) "123456789\185\178\179"
  ++ map (\d -> "LPT" ++ [d]) "123456789\185\178\179"



-- HOST


-- | The Host of a request to a server on loopback: localhost, 127.0.0.1 or [::1] (any form of ::1: Develop.LoopbackHost), with or
-- without a port. None at all is allowed (HTTP/1.0;
-- the server refuses HTTP/1.1 without one).
hostAllowed :: Maybe String -> Bool
hostAllowed maybeHost =
  case maybeHost of
    Nothing ->
      True

    Just host ->
      let
        lower = map Char.toLower host
      in
      case lower of
        '[' : rest ->
          -- WIN-FIX1: ::1 in every form (Develop.LoopbackHost), then nothing or a port
          case break (== ']') rest of
            (literal, ']' : after) ->
              LoopbackHost.isLoopbackLiteral literal && (null after || withPort "" after)

            _ ->
              False

        _ ->
          any (\name -> lower == name || withPort name lower) ["localhost", "127.0.0.1"]


withPort :: String -> String -> Bool
withPort name host =
  List.isPrefixOf (name ++ ":") host
  && let rest = drop (length name + 1) host in not (null rest) && all Char.isDigit rest


-- | Is the address of --host one that only this computer reaches? Then requests must name it (hostAllowed).
isLoopback :: String -> Bool
isLoopback address =
  address == "localhost" || address == "::1" || List.isPrefixOf "127." address


-- | What both servers take: localhost (127.0.0.1 and ::1) or an IP address, never a name to look up.
validAddress :: String -> Bool
validAddress address =
  address == "localhost"
  || ( not (null address)
       && all (\c -> elem c ("0123456789abcdefABCDEF.:" :: String)) address
       && (elem ':' address || length (filter (== '.') address) == 3)
     )



-- REDIRECT


-- | 302 to the folder with a `/`, as Snap does, but the Location is made of the safe path, each byte that is not plain percent encoded: it
-- begins with one `/` and a name, so it never leaves the site. (Snap repeats the raw target and keeps the query; Kernel.Serve gives neither.)
redirect :: FilePath -> Serve.Response
redirect safe =
  let
    location = "/" ++ concatMap encodePart (FP.splitDirectories safe)
  in
  Serve.Response 302 [("Location", location)] (Serve.Bytes BS.empty)


encodePart :: String -> String
encodePart part =
  concatMap encodeByte (BC.unpack (BU.fromString part)) ++ "/"


encodeByte :: Char -> String
encodeByte c =
  if Char.isAsciiUpper c || Char.isAsciiLower c || Char.isDigit c || elem c ("-._~!$&'()*+,;=:@" :: String) then
    [c]
  else
    let n = Char.ord c in ['%', hexDigit (div n 16), hexDigit (mod n 16)]


hexDigit :: Int -> Char
hexDigit n =
  "0123456789ABCDEF" !! n



-- INDEX


index :: FilePath -> IO Serve.Response
index rel =
  do  builder <- Index.generate rel
      return (Serve.Response 200 [("Content-Type", "text/html;charset=utf-8")] (page builder))



-- ASSETS


asset :: FilePath -> Serve.Response
asset safe =
  case StaticFiles.lookup safe of
    Nothing ->
      notFound

    Just (content, mime) ->
      Serve.Response 200 [("Content-Type", BC.unpack mime ++ ";charset=utf-8")] (Serve.Bytes content)



-- FILES


-- | A source file (.elm, and .fmn since WIN-D4b3) is compiled, a file of a known type is served as it is, anything else is shown as code.
serveFile :: (FilePath -> IO Serve.Response) -> Maybe String -> Maybe String -> FilePath -> IO Serve.Response
serveFile compile ifModifiedSince range path =
  if isSource path then
    compile path
  else
    case mimeType path of
      Nothing ->
        do  code <- BS.readFile path
            return (Serve.Response 200 [("Content-Type", "text/html")] (page (Help.makeCodeHtml ('~' : '/' : path) (B.byteString code))))

      Just mime ->
        serveAs mime ifModifiedSince range path


-- | The page of a source file: the program, or the page of its errors.
sourcePage :: B.Builder -> Serve.Response
sourcePage builder =
  Serve.Response 200 [("Content-Type", "text/html")] (page builder)


isSource :: FilePath -> Bool
isSource path =
  let ext = FP.takeExtension path in ext == ".elm" || ext == ".fmn"


-- | Snap's serveFileAs: 304 when the file is not newer than If-Modified-Since (no headers then), Last-Modified, one range (206, or 416 with
-- no Content-Type). Ranges as RFC 9110 has them (Snap: an end past the file is 416, here it is cut; If-Range is not given to us).
serveAs :: String -> Maybe String -> Maybe String -> FilePath -> IO Serve.Response
serveAs mime ifModifiedSince range path =
  do  modified <- Serve.modifiedSeconds path
      let since = maybe Nothing parseHttpDate ifModifiedSince
      if maybe False (modified <=) since
        then return (Serve.Response 304 [] (Serve.Bytes BS.empty))
        else
          do  size <- Serve.fileSize path
              let common = [("Last-Modified", httpDate modified), ("Accept-Ranges", "bytes")]
              case maybe Whole (byteRange size) range of
                Whole ->
                  return (Serve.Response 200 (common ++ [("Content-Type", mime)]) (Serve.Whole path))

                Only start count ->
                  return $ Serve.Response 206
                    (common ++ [("Content-Type", mime), ("Content-Range", "bytes " ++ show start ++ "-" ++ show (start + count - 1) ++ "/" ++ show size)])
                    (Serve.Part path start count)

                Outside ->
                  return (Serve.Response 416 (common ++ [("Content-Range", "bytes */" ++ show size)]) (Serve.Bytes BS.empty))


data Range
  = Whole
  | Only Int Int
  | Outside


-- | What a Range header asks of a file of this size (RFC 9110, section 14): `Only start count`. Several ranges, another unit and nonsense
-- are Whole; Outside is 416. As Kernel.Serve.byteRange.
byteRange :: Int -> String -> Range
byteRange size header =
  if map Char.toLower (take 6 header) /= "bytes=" then
    Whole
  else
    case splitOn '-' (drop 6 header) of
      [from, to] ->
        case (digits from, digits to) of
          (Just first, Just final) ->
            if first > final then Whole else only size first (min final (size - 1))

          (Just first, Nothing) ->
            if null to then only size first (size - 1) else Whole

          (Nothing, Just count) ->
            if not (null from) then Whole
            else if count == 0 then Outside
            else only size (max 0 (size - count)) (size - 1)

          (Nothing, Nothing) ->
            Whole

      _ ->
        Whole


only :: Int -> Int -> Int -> Range
only size first final =
  if first >= size then Outside else Only first (final - first + 1)


digits :: String -> Maybe Int
digits string =
  if null string || not (all Char.isDigit string) then
    Nothing
  else if length string > 18 then
    Just 999999999999999999
  else
    Just (foldl (\n c -> n * 10 + Char.ord c - 48) 0 string)


splitOn :: Char -> String -> [String]
splitOn sep string =
  case break (== sep) string of
    (before, []) ->
      [before]

    (before, _ : after) ->
      before : splitOn sep after



-- MIME TYPES


-- | Elm's: every extension of the name (.tar.gz, then .gz) that the table has, their types one after the other (an Elm quirk:
-- application/x-tgzapplication/x-gzip); Nothing: shown as code. RELEASE-1: .mjs and .wasm are ours, for the pages of
-- `make --target=wasm`, which a browser loads only with these types.
mimeType :: FilePath -> Maybe String
mimeType path =
  case concatMap (\ext -> maybe [] (\t -> [t]) (lookup ext mimeTypes)) (subExtensions (FP.takeExtensions path)) of
    [] ->
      Nothing

    found ->
      Just (concat found)


subExtensions :: String -> [String]
subExtensions full =
  if null full then [] else full : subExtensions (FP.takeExtensions (drop 1 full))


mimeTypes :: [(String, String)]
mimeTypes =
    [ (".asc"     , "text/plain")
    , (".asf"     , "video/x-ms-asf")
    , (".asx"     , "video/x-ms-asf")
    , (".avi"     , "video/x-msvideo")
    , (".bz2"     , "application/x-bzip")
    , (".css"     , "text/css")
    , (".dtd"     , "text/xml")
    , (".dvi"     , "application/x-dvi")
    , (".gif"     , "image/gif")
    , (".gz"      , "application/x-gzip")
    , (".htm"     , "text/html")
    , (".html"    , "text/html")
    , (".ico"     , "image/x-icon")
    , (".jpeg"    , "image/jpeg")
    , (".jpg"     , "image/jpeg")
    , (".js"      , "text/javascript")
    , (".json"    , "application/json")
    , (".m3u"     , "audio/x-mpegurl")
    , (".mjs"     , "text/javascript")
    , (".mov"     , "video/quicktime")
    , (".mp3"     , "audio/mpeg")
    , (".mp4"     , "video/mp4")
    , (".mpeg"    , "video/mpeg")
    , (".mpg"     , "video/mpeg")
    , (".ogg"     , "application/ogg")
    , (".otf"     , "font/otf")
    , (".pac"     , "application/x-ns-proxy-autoconfig")
    , (".pdf"     , "application/pdf")
    , (".png"     , "image/png")
    , (".qt"      , "video/quicktime")
    , (".sfnt"    , "font/sfnt")
    , (".sig"     , "application/pgp-signature")
    , (".spl"     , "application/futuresplash")
    , (".svg"     , "image/svg+xml")
    , (".swf"     , "application/x-shockwave-flash")
    , (".tar"     , "application/x-tar")
    , (".tar.bz2" , "application/x-bzip-compressed-tar")
    , (".tar.gz"  , "application/x-tgz")
    , (".tbz"     , "application/x-bzip-compressed-tar")
    , (".text"    , "text/plain")
    , (".tgz"     , "application/x-tgz")
    , (".ttf"     , "font/ttf")
    , (".txt"     , "text/plain")
    , (".wasm"    , "application/wasm")
    , (".wav"     , "audio/x-wav")
    , (".wax"     , "audio/x-ms-wax")
    , (".webm"    , "video/webm")
    , (".webp"    , "image/webp")
    , (".wma"     , "audio/x-ms-wma")
    , (".wmv"     , "video/x-ms-wmv")
    , (".woff"    , "font/woff")
    , (".woff2"   , "font/woff2")
    , (".xbm"     , "image/x-xbitmap")
    , (".xml"     , "text/xml")
    , (".xpm"     , "image/x-xpixmap")
    , (".xwd"     , "image/x-xwindowdump")
    , (".zip"     , "application/zip")
    ]



-- DATES


-- | Snap's formatHttpTime (C strftime "%a, %d %b %Y %X GMT"): seconds since 1970 as `Thu, 01 Jan 1970 00:00:00 GMT`.
httpDate :: Int -> String
httpDate seconds =
  let
    days = div seconds 86400
    rest = mod seconds 86400
    (year, month, day) = civil days
  in
  dayNames !! mod (days + 4) 7 ++ ", " ++ two day ++ " " ++ monthNames !! (month - 1) ++ " " ++ show year ++ " "
  ++ two (div rest 3600) ++ ":" ++ two (div (mod rest 3600) 60) ++ ":" ++ two (mod rest 60) ++ " GMT"


two :: Int -> String
two n =
  if n < 10 then '0' : show n else show n


dayNames :: [String]
dayNames =
  ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]


monthNames :: [String]
monthNames =
  ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]


-- | Days since 1970-01-01 to (year, month, day) (Howard Hinnant's civil_from_days).
civil :: Int -> (Int, Int, Int)
civil days =
  let
    z = days + 719468
    era = div z 146097
    doe = z - era * 146097
    yoe = div (doe - div doe 1460 + div doe 36524 - div doe 146096) 365
    doy = doe - (365 * yoe + div yoe 4 - div yoe 100)
    mp = div (5 * doy + 2) 153
    d = doy - div (153 * mp + 2) 5 + 1
    m = if mp < 10 then mp + 3 else mp - 9
  in
  (yoe + era * 400 + (if m <= 2 then 1 else 0), m, d)


-- | (year, month, day) to days since 1970-01-01 (days_from_civil).
fromCivil :: Int -> Int -> Int -> Int
fromCivil year month day =
  let
    y = if month <= 2 then year - 1 else year
    era = div y 400
    yoe = y - era * 400
    mp = if month > 2 then month - 3 else month + 9
    doy = div (153 * mp + 2) 5 + day - 1
    doe = yoe * 365 + div yoe 4 - div yoe 100 + doy
  in
  era * 146097 + doe - 719468


-- | Snap's parseHttpTime (glibc's strptime "%a, %d %b %Y %H:%M:%S GMT": names in any case, full or short, GMT as it is): Nothing where
-- Snap has 0, which no file is older than.
parseHttpDate :: String -> Maybe Int
parseHttpDate string =
  case words (map (\c -> if c == ',' then ' ' else c) string) of
    [weekday, day, month, year, time, zone] ->
      case (dayNumber day, lookup (map Char.toLower (take 3 month)) (zip (map (map Char.toLower) monthNames) [1 ..]), digits year, splitOn ':' time) of
        (Just d, Just m, Just y, [hh, mm, ss]) ->
          case (digits hh, digits mm, digits ss) of
            (Just h, Just mi, Just s) ->
              if knownName weekday dayNames && knownName month monthNames && zone == "GMT" && h < 24 && mi < 60 && s < 62 && y < 100000 then
                Just (fromCivil y m d * 86400 + h * 3600 + mi * 60 + s)
              else
                Nothing

            _ ->
              Nothing

        _ ->
          Nothing

    _ ->
      Nothing


dayNumber :: String -> Maybe Int
dayNumber string =
  case digits string of
    Just d | d >= 1 && d <= 31 && length string <= 2 -> Just d
    _ -> Nothing


-- | The short name, or a full one that begins with it (Thu, Thursday; Dec, December), in any case.
knownName :: String -> [String] -> Bool
knownName name names =
  let lower = map Char.toLower name in
  any (\short -> let s = map Char.toLower short in lower == s || (List.isPrefixOf s lower && elem lower fullNames)) names


fullNames :: [String]
fullNames =
  [ "sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "january", "february", "march", "april", "june", "july"
  , "august", "september", "october", "november", "december" ]



-- CRASH


-- | The page when the compiler process of a page did not finish (the self-hosted compiler compiles each page in a child of its own).
crashPage :: FilePath -> Int -> Serve.Response
crashPage path code =
  Serve.Response 500 [("Content-Type", "text/html;charset=utf-8")] $ page $
    Help.makeCodeHtml ('~' : '/' : path)
      (B.stringUtf8 ("The compiler stopped while it compiled " ++ escape path ++ " (exit code " ++ show code ++ "). See the terminal of `reactor`."))


escape :: String -> String
escape =
  concatMap (\c -> case c of { '<' -> "&lt;"; '>' -> "&gt;"; '&' -> "&amp;"; '"' -> "&quot;"; _ -> [c] })
