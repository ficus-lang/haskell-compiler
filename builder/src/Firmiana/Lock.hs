{-# OPTIONS_GHC -Wall #-}
{-# LANGUAGE OverloadedStrings #-}
-- | REG-R1 (docs/notes/REGISTRY.md §2): `firmiana.lock`, beside the manifest of a Firmiana application. R1 records the git packages only:
--
--   { "lock-version": 1,
--     "packages": { "alice/matrix": { "version": "2.1.0", "source": "git+https://github.com/alice/matrix",
--                                     "commit": "<40 hex>", "tree": "sha256:<64 hex>" } } }
--
-- It is written whole (CacheStamp.writeWhole: a temporary file, then a rename), keys in a fixed order, packages by name.
module Firmiana.Lock
  ( Lock
  , Entry(..)
  , path
  , read
  , write
  , gitSource
  )
  where


import Prelude hiding (read)
import qualified Data.Map as Map
import qualified System.Directory as Dir
import System.FilePath ((</>))

import qualified Elm.Package as Pkg
import qualified Elm.Version as V
import qualified File
import qualified Firmiana.CacheStamp as CacheStamp
import qualified Json.Decode as D
import qualified Json.Encode as E
import qualified Json.String as Json


type Lock = Map.Map Pkg.Name Entry


data Entry =
  Entry
    { _version :: V.Version
    , _source :: String      -- `git+` and the URL
    , _commit :: String
    , _tree :: String
    }
    deriving (Eq)


path :: FilePath -> FilePath
path root =
  root </> "firmiana.lock"


gitSource :: String -> String
gitSource url =
  "git+" ++ url


-- | an empty lock when there is no file; Left for a file that is not a lock
read :: FilePath -> IO (Either () Lock)
read root =
  do  there <- Dir.doesFileExist (path root)
      if not there then return (Right Map.empty) else
        do  bytes <- File.readUtf8 (path root)
            result <- D.fromByteString decoder bytes
            return (either (const (Left ())) Right result)


decoder :: D.Decoder () Lock
decoder =
  do  version <- D.field "lock-version" D.int
      if version /= 1 then D.failure () else
        D.field "packages" (D.dict (Pkg.keyDecoder (\_ -> ())) entryDecoder)


-- | A lock comes with a project (a clone, a pull request), and its values go to git: a source must be `git+https://` and a URL
-- without spaces or control characters (never an option of git), a commit 40 or 64 hex digits, a tree `sha256:` and 64.
entryDecoder :: D.Decoder () Entry
entryDecoder =
  do  entry <-
        Entry
          <$> D.field "version" (D.mapError (const ()) V.decoder)
          <*> D.field "source" string
          <*> D.field "commit" string
          <*> D.field "tree" string
      if goodSource (_source entry) && goodHex [40, 64] (_commit entry) && goodTree (_tree entry)
        then return entry
        else D.failure ()


goodSource :: String -> Bool
goodSource source =
  case source of
    'g':'i':'t':'+':'h':'t':'t':'p':'s':':':'/':'/':rest -> not (null rest) && all (\c -> c > ' ' && c /= '\DEL') rest
    _ -> False


goodHex :: [Int] -> String -> Bool
goodHex sizes text =
  length text `elem` sizes && all (`elem` hexDigits) text


hexDigits :: String
hexDigits =
  "0123456789abcdef"


goodTree :: String -> Bool
goodTree tree =
  case tree of
    's':'h':'a':'2':'5':'6':':':hex -> goodHex [64] hex
    _ -> False


string :: D.Decoder () String
string =
  fmap Json.toChars D.jsonString


write :: File.Writer t -> FilePath -> Lock -> IO ()
write writer root lock =
  CacheStamp.writeWhole writer (path root) id (E.encode (encode lock) <> "\n")


encode :: Lock -> E.Value
encode lock =
  E.object
    [ "lock-version" E.==> E.int 1
    , "packages" E.==> E.dict Pkg.toJsonString encodeEntry lock
    ]


encodeEntry :: Entry -> E.Value
encodeEntry (Entry vsn source commit tree) =
  E.object
    [ "version" E.==> E.chars (V.toChars vsn)
    , "source" E.==> E.chars source
    , "commit" E.==> E.chars commit
    , "tree" E.==> E.chars tree
    ]

