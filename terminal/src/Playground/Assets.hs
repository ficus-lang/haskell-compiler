{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TemplateHaskell #-}
module Playground.Assets
  ( lookup
  , names
  )
  where

-- PG-3 (docs/notes/PG-3.md): the files of the playground's page, in the program. They are the committed build in firmiana-tools/pg/local
-- (firmiana-tools/pg/page/build_local.sh: the page of PG-2 and PG-2b without the WASM compiler). The self-hosted compiler has them as C
-- arrays (firmiana-tools/t5/assets.py; twin firmiana-tools/t5/kernel/Terminal/Playground/Assets.fmn, which must list them in this order).

import Prelude hiding (lookup)
import qualified Data.ByteString as BS
import System.FilePath ((</>))

import qualified Literals



lookup :: String -> Maybe BS.ByteString
lookup name =
  case filter (\(n, _) -> n == name) table of
    (_, bytes) : _ -> Just bytes
    [] -> Nothing


names :: [String]
names =
  map fst table


table :: [(String, BS.ByteString)]
table =
  [ ("index.html", a0)
  , ("style.css", a1)
  , ("page.js", a2)
  , ("vendor/codemirror.js", a3)
  , ("js/glue.mjs", a4)
  , ("js/backend.mjs", a5)
  , ("js/run.mjs", a6)
  , ("js/share.mjs", a7)
  , ("js/store.mjs", a8)
  , ("js/files.mjs", a9)
  , ("js/zip.mjs", a10)
  , ("js/disk.mjs", a11)
  , ("examples/index.json", a12)
  , ("examples/counter.elm", a13)
  , ("examples/vector.fmn", a14)
  , ("examples/type-error.elm", a15)
  , ("js/guard.mjs", a16)
  , ("firmiana-icon-32.png", a17)
  , ("firmiana-icon-180.png", a18)
  ]


a0 :: BS.ByteString; a0 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "index.html"))
a1 :: BS.ByteString; a1 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "style.css"))
a2 :: BS.ByteString; a2 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "page.js"))
a3 :: BS.ByteString; a3 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "vendor" </> "codemirror.js"))
a4 :: BS.ByteString; a4 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "js" </> "glue.mjs"))
a5 :: BS.ByteString; a5 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "js" </> "backend.mjs"))
a6 :: BS.ByteString; a6 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "js" </> "run.mjs"))
a7 :: BS.ByteString; a7 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "js" </> "share.mjs"))
a8 :: BS.ByteString; a8 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "js" </> "store.mjs"))
a9 :: BS.ByteString; a9 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "js" </> "files.mjs"))
a10 :: BS.ByteString; a10 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "js" </> "zip.mjs"))
a11 :: BS.ByteString; a11 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "js" </> "disk.mjs"))
a12 :: BS.ByteString; a12 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "examples" </> "index.json"))
a13 :: BS.ByteString; a13 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "examples" </> "counter.elm"))
a14 :: BS.ByteString; a14 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "examples" </> "vector.fmn"))
a15 :: BS.ByteString; a15 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "examples" </> "type-error.elm"))
a16 :: BS.ByteString; a16 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "js" </> "guard.mjs"))
a17 :: BS.ByteString; a17 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "firmiana-icon-32.png"))
a18 :: BS.ByteString; a18 = $(Literals.file ("firmiana-tools" </> "pg" </> "local" </> "firmiana-icon-180.png"))
