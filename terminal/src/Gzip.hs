module Gzip
  ( gzip
  )
  where

-- T5-E1: the gzip of WebHtml, alone, so that the port writes it by hand (ficus-tools/t5/kernel/Terminal/Gzip.fic and
-- t5_zlib.c: the system's zlib with the same parameters, so the same bytes).

import qualified Codec.Compression.GZip as GZip
import qualified Data.ByteString as BS
import qualified Data.ByteString.Lazy as BL


-- | WEB-size2: one gzip member without optional header fields (what ficGunzip of runtime/fic_wasm_unpack.js reads)
gzip :: BS.ByteString -> BS.ByteString
gzip =
  BL.toStrict . GZip.compressWith GZip.defaultCompressParams { GZip.compressLevel = GZip.bestCompression } . BL.fromStrict
