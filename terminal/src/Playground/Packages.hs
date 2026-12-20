{-# LANGUAGE OverloadedStrings #-}
module Playground.Packages
  ( isName
  , decodeName
  , decodeRefresh
  , decodeTheme
  , themeName
  , settingsBytes
  , themed
  , isCatalog
  , catalog
  )
  where

-- PG-5 (docs/notes/PG-5.md): what the package picker and the theme setting of `ficus playground` decide without input or output,
-- in both compilers (translated by t5).

import qualified Data.ByteString as BS
import qualified Data.ByteString.Builder as B
import qualified Data.ByteString.UTF8 as BU
import qualified Data.Char as Char
import qualified Data.Maybe as Maybe

import qualified Json.Decode as D
import qualified Playground.Rules as Rules


-- | `author/project`: two parts of letters, digits, `-`, `_` and `.`, neither beginning with `-` or `.`. The package name goes to
-- a child of this program as an argument.
isName :: String -> Bool
isName name =
  length name <= 120 &&
  case Rules.splitOn '/' name of
    [ author, project ] -> isPart author && isPart project
    _ -> False


isPart :: String -> Bool
isPart part =
  case part of
    c : _ -> c /= '-' && c /= '.' && all isNameChar part
    [] -> False


isNameChar :: Char -> Bool
isNameChar c =
  Char.isAsciiUpper c || Char.isAsciiLower c || Char.isDigit c || c == '-' || c == '_' || c == '.'


-- | {name}
decodeName :: BS.ByteString -> IO (Maybe String)
decodeName =
  Rules.decodeWith (D.field "name" Rules.text_)


-- | {refresh}; a body without it asks for the cache
decodeRefresh :: BS.ByteString -> IO Bool
decodeRefresh body =
  fmap (Maybe.fromMaybe False) (Rules.decodeWith (D.field "refresh" D.bool) body)


-- | {theme}: the request of the page, and the settings file
decodeTheme :: BS.ByteString -> IO (Maybe String)
decodeTheme =
  Rules.decodeWith (D.field "theme" Rules.text_)


-- | "light" and "dark" are kept; anything else is "system"
themeName :: String -> String
themeName theme =
  if theme == "light" || theme == "dark" then theme else "system"


settingsBytes :: String -> BS.ByteString
settingsBytes theme =
  BU.fromString ("{\"theme\": \"" ++ themeName theme ++ "\"}\n")


-- | The page's index.html with the stored choice on its root element, where the script in its head reads it before the first paint.
themed :: String -> BS.ByteString -> BS.ByteString
themed theme html =
  let (before, after) = BS.breakSubstring "<html" html in
  if BS.null after
    then html
    else BS.concat [ before, "<html data-server-theme=\"", BU.fromString (themeName theme), "\"", BS.drop 5 after ]


-- | Is this a package list as package.elm-lang.org's search.json: [{name, summary, version}]?
isCatalog :: BS.ByteString -> IO Bool
isCatalog bytes =
  fmap Maybe.isJust (Rules.decodeWith (D.list entryDecoder) bytes)


entryDecoder :: D.Decoder () (String, String, String)
entryDecoder =
  (,,) <$> D.field "name" Rules.text_ <*> D.field "summary" Rules.text_ <*> D.field "version" Rules.text_


-- | The answer of api/packages: when the list was fetched (milliseconds), the time now, why a fetch failed, and the list as it is
-- (checked by isCatalog before it was stored).
catalog :: Maybe Int -> Int -> Maybe String -> Maybe BS.ByteString -> B.Builder
catalog fetchedAt now problem packages =
  Rules.object
    [ ("ok", if Maybe.isJust packages then "true" else "false")
    , ("fetchedAt", maybe "null" B.intDec fetchedAt)
    , ("now", B.intDec now)
    , ("error", maybe "null" Rules.jsonString problem)
    , ("packages", maybe "[]" B.byteString packages)
    ]
